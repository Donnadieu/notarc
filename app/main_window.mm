#import <QuartzCore/QuartzCore.h>
#import "app/main_window.h"
#import "app/plus_menu.h"
#include "app/app_strings.h"
#import "app/space_manager.h"
#import "app/arc_alert.h"
#import "app/theme_picker.h"
#import "app/floating_video.h"
#import "app/welcome.h"
#import "app/autofill.h"
#import "app/password_store.h"
#import "app/sidebar_store.h"
#import "app/archive_store.h"
#import "app/archive_window.h"
#import "app/library_panel.h"
#import "app/arc_history.h"
#import "app/chrome_page.h"
#import "app/status_bubble.h"
#import "app/arc_extensions.h"
#import "app/extensions.h"
#import "app/extension_popup.h"
#import "app/updater.h"
#import "app/downloads.h"
#import "app/link_routing.h"
#import "app/link_routing_editor.h"
#import "app/bookmark_import.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "app/history_store.h"
#import "app/arc_cookies.h"
#import "app/little_window.h"
#import "app/settings.h"
#import <objc/runtime.h>
#import "app/boost_store.h"
#import "app/boost_color_wheel.h"
#import "app/easel.h"
#import "app/note_editor.h"
#import "app/easel_clip.h"
#import "app/live_folder.h"
#import "app/favicons.h"
#import "app/favicon_colors.h"
#import "app/tidy_title.h"
#import "app/space_fetch.h"
#import "app/email_peek.h"
#import "app/web_notifications.h"
#import "app/calendar_preview.h"
#import "app/tab_thumbnails.h"
#import "app/arc_max.h"
#import "app/main_window_max.h"
#import "app/ad_blockers_window.h"
#include "app/content_blocker.h"
#include "include/cef_id_mappers.h"
#include "include/cef_devtools_message_observer.h"

#include <cstdio>
#include <atomic>
#include <functional>
#include <map>
#include <memory>
#include <set>
#include <string>
#include <vector>

#include "app/browser_client.h"
#include "include/cef_browser.h"
#include "include/cef_app.h"
#include "include/cef_request_context.h"
#include "include/cef_request_context_handler.h"
#include "include/cef_cookie.h"
#include "include/cef_urlrequest.h"

// Arc 1.177: a new window's sidebar is 228 pt; its edge drags between 164 and 500 pt (arcvm/sec3.json).
const CGFloat kSidebarDefaultWidth = 228, kSidebarMinWidth = 164, kSidebarMaxWidth = 500;
static const CGFloat kNavCompactBelow = 220;  // the toggle (77-109) and back (W - 106) would come within 4 pt

// The width the sidebar opens at: the main window's last one (kept in the settings), else Arc's default.
static CGFloat SavedSidebarWidth() {
  double w = SettingDouble(@"sidebarWidth");
  return w > 0 ? MIN(kSidebarMaxWidth, MAX(kSidebarMinWidth, w)) : kSidebarDefaultWidth;
}

static NSPasteboardType const kSidebarItemPasteboardType = @"io.github.donnadieu.notarc.sidebar-item";

namespace {
// The page sits in a rounded card on the Space colour, as in Arc: 10 pt in on the top, right and bottom (Arc 1.177, test
// Mac Dec 17, shots/arc/2/window-frame-dark.png; 1.169 had 9 on the right and bottom).
constexpr CGFloat kCardInsetTop = 10, kCardInsetSide = 10, kCardInsetBottom = 10, kCardRadius = 8;

// Chrome-style request contexts initialise asynchronously; browsers created before that fail.
class SpaceContextHandler : public CefRequestContextHandler {
 public:
  explicit SpaceContextHandler(std::function<void()> on_ready) : on_ready_(std::move(on_ready)) {}
  void OnRequestContextInitialized(CefRefPtr<CefRequestContext> context) override {
    if (on_ready_) on_ready_();
  }

 private:
  std::function<void()> on_ready_;
  IMPLEMENT_REFCOUNTING(SpaceContextHandler);
};
// Counts down outstanding SetCookie calls and runs `done` on the UI thread after the last one.
class CookieImportCallback : public CefSetCookieCallback {
 public:
  CookieImportCallback(int pending, std::function<void(int ok)> done) : pending_(pending), done_(std::move(done)) {}
  void OnComplete(bool success) override {
    if (success) ok_.fetch_add(1);
    if (pending_.fetch_sub(1) == 1 && done_) done_(ok_.load());
  }

 private:
  std::atomic<int> pending_;
  std::atomic<int> ok_{0};
  std::function<void(int)> done_;
  IMPLEMENT_REFCOUNTING(CookieImportCallback);
};

// Arc imports read SQLite copies and the Keychain off the main thread, one at a time.
dispatch_queue_t ArcImportQueue() {
  static dispatch_queue_t queue = dispatch_queue_create("notarc.arc-import", DISPATCH_QUEUE_SERIAL);
  return queue;
}

// Arc's "Arc Safe Storage" key, read once per launch when it works (macOS may ask the first time). A failure isn't
// kept, so the next import can ask again. Only call it on ArcImportQueue() (serial, so no lock is needed).
NSData* ArcImportKey(NSError** error) {
  static NSData* key = nil;
  if (key) return key;
  NSString* pw = ArcSafeStoragePassword(error);
  if (pw.length) key = ArcCookieKey(pw);
  else if (error && !*error)
    *error = [NSError errorWithDomain:@"ArcCookies" code:2 userInfo:@{NSLocalizedDescriptionKey : @"Arc's key is empty"}];
  return key;
}

cef_cookie_same_site_t SameSiteFromChromiumDB(int v) {
  switch (v) {
    case 0: return CEF_COOKIE_SAME_SITE_NO_RESTRICTION;
    case 1: return CEF_COOKIE_SAME_SITE_LAX_MODE;
    case 2: return CEF_COOKIE_SAME_SITE_STRICT_MODE;
    default: return CEF_COOKIE_SAME_SITE_UNSPECIFIED;
  }
}
}  // namespace

NSString* ResolveCommandBarInput(NSString* input) {
  NSString* text = [input stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  if (!text.length) return nil;
  // Arc's own pages are arc://<page> (arc://history, arc://extensions...): Chromium's chrome://<page> underneath.
  if ([text.lowercaseString hasPrefix:@"arc://"]) return [@"chrome://" stringByAppendingString:[text substringFromIndex:6]];
  BOOL hasScheme = [text rangeOfString:@"://"].location != NSNotFound || [text hasPrefix:@"about:"];
  BOOL looksLikeHost = [text rangeOfString:@" "].location == NSNotFound &&
                       ([text containsString:@"."] || [text hasPrefix:@"localhost"]);
  if (hasScheme) return text;
  if (looksLikeHost) return [@"https://" stringByAppendingString:text];
  NSString* q = [text stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet];
  q = [q stringByReplacingOccurrencesOfString:@"&" withString:@"%26"];
  q = [q stringByReplacingOccurrencesOfString:@"+" withString:@"%2B"];
  return SearchURLForQuery(q);
}

static BOOL Contains(ArcItem* root, ArcItem* target);

static NSColor* ColorFromHex(NSString* hex) {
  NSString* h = [hex stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"# "]];
  if (h.length != 6) return nil;
  unsigned v = 0;
  if (![[NSScanner scannerWithString:h] scanHexInt:&v]) return nil;
  return [NSColor colorWithSRGBRed:((v >> 16) & 0xFF) / 255.0 green:((v >> 8) & 0xFF) / 255.0 blue:(v & 0xFF) / 255.0 alpha:1];
}

static const CGFloat kToolbarHeight = 32;  // Arc 1.177
static const CGFloat kSidebarTopStrip = 47;
static const NSSize kWindowMinSize = {470, 382};  // Arc 1.177's smallest main window (shots/arc/2/window-minimum-size)  // the sidebar's top line (window buttons, toggle, back/forward/reload)
// How much of the frame's blur the Space colour covers: Arc lets the desktop show through its frame. 0.30.13 covered
// 84% (themes 90%) of the Sidebar material, whose own tint already hides 80% of the blur: ~3% of the desktop reached
// the screen and Omar saw none (Dec 8). Now half the FullScreenUI blur (it hides ~50%) shows under the default dark
// Space colour (~25% of the desktop), and at least 38% under a full-strength theme (SELFTEST-SEETHROUGH).
static const float kDefaultThemeCover = 0.5f, kMaxThemeCover = 0.62f;
// Arc 1.177: 18 pt medium input (measured from shots/arc/7/bar-*: "Search or Enter URL..." is 177 px wide at 1x).
static const CGFloat kCommandFieldSize = 18;
// Arc's (i) footer under the list: "We talk to your search engine..." with Search Settings… and Dismiss.
static const CGFloat kCommandInfoFooterHeight = 60;
static const CGFloat kSuggestionRow = 50;  // Arc: 50 pt rows (46 pt pill) under a 64 pt input row
static const NSUInteger kMaxSuggestions = 8;
static const NSUInteger kCompactSuggestions = 5;  // Arc's dropdown under the pill (V67)
// Arc 1.177's big bar lists five rows too (shots/arc/7/bar-*: empty, typed, search and action bars all stop at 5).
static const NSUInteger kBarRows = 5;
static const CGFloat kCompactExtraWidth = 92;     // it reaches 92 pt past the pill: 348 pt with Arc's 256 pt pill
static const CGFloat kCompactInputRow = 50;

// Data source for the command bar's suggestion list (kept separate from the sidebar's outline delegate).
// Arc: HoveredAndKeyboardSelectedBackground (0.161, 0.18, 0.757), a rounded pill.
// Arc 1.177's selected row with no Space theme (shots/arc/7/bar-typed-*): #8f94ff light, #4148d7 dark.
static NSColor* CommandSelectedColor() {
  static NSColor* c = [NSColor colorWithName:@"NotArcCommandSelected"
                             dynamicProvider:^NSColor*(NSAppearance* a) {
                               BOOL dark = [a bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] ==
                                           NSAppearanceNameDarkAqua;
                               return dark ? [NSColor colorWithSRGBRed:0x41 / 255.0 green:0x48 / 255.0 blue:0xd7 / 255.0 alpha:1]
                                           : [NSColor colorWithSRGBRed:0x8f / 255.0 green:0x94 / 255.0 blue:0xff / 255.0 alpha:1];
                             }];
  return c;
}
// Arc fills the selected row with the Space's own colour, a shade deeper; the default theme uses Arc blue.
static NSColor* gCommandPillColor;
@interface CommandRowView : NSTableRowView
@end
@implementation CommandRowView
- (void)drawSelectionInRect:(NSRect)r {
  [(gCommandPillColor ?: CommandSelectedColor()) setFill];
  [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 0, 2) xRadius:8 yRadius:8] fill];
}
- (BOOL)isEmphasized { return YES; }
@end

// Arc's command bar card: an opaque rounded panel (not see-through glass), hairline edge, deep shadow from the window.
@interface CommandCardView : NSView
@end
@implementation CommandCardView
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {
  BOOL dark = [self.effectiveAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] ==
              NSAppearanceNameDarkAqua;
  self.layer.cornerRadius = 14;
  self.layer.masksToBounds = YES;
  self.layer.backgroundColor = (dark ? [NSColor colorWithSRGBRed:0.137 green:0.137 blue:0.149 alpha:1]
                                     : [NSColor colorWithSRGBRed:0.988 green:0.988 blue:0.992 alpha:1]).CGColor;
  self.layer.borderWidth = 1;
  self.layer.borderColor = (dark ? [NSColor colorWithWhite:1 alpha:0.10] : [NSColor colorWithWhite:0 alpha:0.08]).CGColor;
}
@end

// Omar, Nov 11 (V71): Arc's command bar card itself (the big new-tab bar and the pill's dropdown) is see-through: a
// blur of what's behind under a neutral tint (dark ~#1A181B at 80%, light near-white at 92%), measured from Omar's
// Arc 1.169 screenshot and Arc's own new-tab video, so the Space's colour shows through; 10 pt corners, a brighter
// hairline in dark mode. Other cards (find bar, capture card) keep the opaque look.
// Arc 1.177 (shots/arc/7/bar-*, at 1x): 12 pt corners; the card reads #f8f9f9-ish / #191a1a-ish over the page; a dark
// hairline round it (dark mode: black, with a faint light hairline just inside).
static const CGFloat kCommandCardRadius = 12;
static char kSiteExtensionKey;  // site control center: the extension behind a row's pin button or click
@interface CommandBarCardView : NSView
@property(nonatomic, readonly) NSVisualEffectView* blur;
@property(nonatomic, readonly) NSView* tint;
@property(nonatomic, readonly) NSView* innerEdge;  // dark mode's light hairline just inside the black one
@end
@implementation CommandBarCardView
- (instancetype)initWithFrame:(NSRect)f {
  if ((self = [super initWithFrame:f])) {
    self.wantsLayer = YES;
    _blur = [[NSVisualEffectView alloc] initWithFrame:self.bounds];
    _blur.material = NSVisualEffectMaterialPopover;
    _blur.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    _blur.state = NSVisualEffectStateActive;
    _blur.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self addSubview:_blur];
    _tint = [[NSView alloc] initWithFrame:self.bounds];
    _tint.wantsLayer = YES;
    _tint.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self addSubview:_tint];
    _innerEdge = [[NSView alloc] initWithFrame:NSInsetRect(self.bounds, 1, 1)];
    _innerEdge.wantsLayer = YES;
    _innerEdge.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self addSubview:_innerEdge];
  }
  return self;
}
- (BOOL)wantsUpdateLayer { return YES; }
- (BOOL)isDark {
  return [self.effectiveAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] ==
         NSAppearanceNameDarkAqua;
}
- (NSColor*)tintColor {
  // Over Arc's page (#eee / #222) these read 248-249 / 23-24, as Arc 1.177's card does.
  return self.isDark ? [NSColor colorWithSRGBRed:0.082 green:0.086 blue:0.086 alpha:0.86]
                     : [NSColor colorWithSRGBRed:0.980 green:0.984 blue:0.984 alpha:0.94];
}
- (void)updateLayer {
  BOOL dark = self.isDark;
  self.layer.cornerRadius = kCommandCardRadius;
  self.layer.masksToBounds = YES;
  self.layer.backgroundColor = NSColor.clearColor.CGColor;
  self.layer.borderWidth = 1;
  self.layer.borderColor = (dark ? [NSColor colorWithWhite:0 alpha:0.85] : [NSColor colorWithWhite:0 alpha:0.22]).CGColor;
  _tint.layer.backgroundColor = self.tintColor.CGColor;
  _innerEdge.frame = NSInsetRect(self.bounds, 1, 1);
  _innerEdge.hidden = !dark;
  _innerEdge.layer.cornerRadius = kCommandCardRadius - 1;
  _innerEdge.layer.borderWidth = 1;
  _innerEdge.layer.borderColor = [NSColor colorWithWhite:1 alpha:0.18].CGColor;
}
- (void)viewDidChangeEffectiveAppearance {
  [super viewDidChangeEffectiveAppearance];
  self.needsDisplay = YES;
}
@end

// A menu command's shortcut the way Arc's command bar chip writes it: ⌃⌥⇧⌘ then the key.
static NSString* ShortcutGlyphs(NSMenuItem* mi) {
  NSString* k = mi.keyEquivalent;
  if (!k.length) return @"";
  NSEventModifierFlags m = mi.keyEquivalentModifierMask;
  unichar c = [k characterAtIndex:0];
  if ([NSCharacterSet.uppercaseLetterCharacterSet characterIsMember:c]) m |= NSEventModifierFlagShift;
  NSDictionary* named = @{@"\r" : @"↩", @"\x7f" : @"⌫", @"\t" : @"⇥", @"\x1b" : @"⎋", @" " : @"Space"};
  NSString* key = named[k];
  if (!key) {
    switch (c) {
      case NSUpArrowFunctionKey: key = @"↑"; break;
      case NSDownArrowFunctionKey: key = @"↓"; break;
      case NSLeftArrowFunctionKey: key = @"←"; break;
      case NSRightArrowFunctionKey: key = @"→"; break;
      default: key = k.uppercaseString;
    }
  }
  NSMutableString* out = [NSMutableString string];
  if (m & NSEventModifierFlagControl) [out appendString:@"⌃"];
  if (m & NSEventModifierFlagOption) [out appendString:@"⌥"];
  if (m & NSEventModifierFlagShift) [out appendString:@"⇧"];
  if (m & NSEventModifierFlagCommand) [out appendString:@"⌘"];
  [out appendString:key];
  return out;
}

// Arc 1.177's rows, in the row's own coordinates (its pill is 9 pt in from the card): icon centred at the card's x
// 30.5, title from x 51.
static const CGFloat kCommandRowIconX = 13.5, kCommandRowTitleX = 41;

@interface CommandSuggestionList : NSObject <NSTableViewDataSource, NSTableViewDelegate>
@property(nonatomic, copy) NSArray<NSDictionary*>* items;
@property(nonatomic) BOOL compact;  // the pill's dropdown: title only, 13 pt semibold (Omar's Arc screenshot)
@property(nonatomic, copy) NSImage* (^iconForSuggestion)(NSDictionary* s);  // site icon for tabs, history, top sites
@end
@implementation CommandSuggestionList
- (NSInteger)numberOfRowsInTableView:(NSTableView*)t { return (NSInteger)self.items.count; }
// Arc's command bar rows (colour catalogue): primary text 80%, secondary 33%, selected row in Arc blue with white
// text, an icon per kind. View-based so the selected row can be drawn as a rounded pill.
- (NSView*)tableView:(NSTableView*)t viewForTableColumn:(NSTableColumn*)c row:(NSInteger)row {
  NSDictionary* s = self.items[row];
  NSTableCellView* cell = [t makeViewWithIdentifier:@"cmd" owner:nil];
  if (!cell) {
    cell = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, c.width, kSuggestionRow)];
    cell.identifier = @"cmd";
    NSImageView* icon = [[NSImageView alloc] initWithFrame:NSMakeRect(14, 17, 16, 16)];
    icon.imageScaling = NSImageScaleProportionallyUpOrDown;
    icon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightRegular];
    [cell addSubview:icon];
    cell.imageView = icon;
    NSTextField* title = [NSTextField labelWithString:@""];
    title.lineBreakMode = NSLineBreakByTruncatingTail;
    title.frame = NSMakeRect(42, 16, c.width - 54, 18);
    title.autoresizingMask = NSViewWidthSizable;
    [cell addSubview:title];
    cell.textField = title;
    NSTextField* hint = [NSTextField labelWithString:@""];  // Arc: what Return does, on the selected row
    hint.tag = 3;
    hint.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    hint.alignment = NSTextAlignmentRight;
    hint.autoresizingMask = NSViewMinXMargin;
    [cell addSubview:hint];
    // Arc: a small rounded square with an arrow after "Switch to Tab".
    NSImageView* arrow = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"arrow.right" accessibilityDescription:nil]];
    arrow.tag = 4;
    arrow.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:10 weight:NSFontWeightBold];
    arrow.wantsLayer = YES;
    arrow.layer.cornerRadius = 5;
    arrow.autoresizingMask = NSViewMinXMargin;
    [cell addSubview:arrow];
    // Arc: an action's shortcut in a small rounded chip at the right (Add Split View: ⌃⇧=).
    NSTextField* chip = [NSTextField labelWithString:@""];
    chip.tag = 5;
    chip.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    chip.alignment = NSTextAlignmentCenter;
    chip.wantsLayer = YES;
    chip.layer.cornerRadius = 5;
    chip.autoresizingMask = NSViewMinXMargin;
    [cell addSubview:chip];
  }
  static NSDictionary* kinds = @{ @"go" : @"Open", @"tab" : @"Switch to Tab", @"space" : @"Switch Space", @"history" : @"Open",
                                  @"action" : @"Run", @"site" : @"Open", @"search" : @"Search",
                                  @"chatgpt" : @"Ask ChatGPT" };
  static NSDictionary* icons = @{ @"go" : @"magnifyingglass", @"tab" : @"square.on.square", @"space" : @"square.stack",
                                  @"history" : @"clock", @"action" : @"command", @"site" : @"globe",
                                  @"search" : @"magnifyingglass", @"chatgpt" : @"bubble.left.and.text.bubble.right" };
  BOOL sel = [t.selectedRowIndexes containsIndex:(NSUInteger)row];
  NSColor* primary = sel ? NSColor.whiteColor : [NSColor.labelColor colorWithAlphaComponent:0.80];
  if (self.compact) {
    // Arc's dropdown under the pill (measured, 1x): 16 pt icon 15 pt in from the pill, title at 43, no second part,
    // no “Switch to Tab” hint.
    cell.textField.attributedStringValue = [[NSAttributedString alloc]
        initWithString:s[@"title"] ?: @""
            attributes:@{NSFontAttributeName : [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold], NSForegroundColorAttributeName : primary}];
    [cell viewWithTag:3].hidden = YES;
    [cell viewWithTag:4].hidden = YES;
    cell.imageView.frame = NSMakeRect(15, 16, 16, 16);
    cell.textField.frame = NSMakeRect(43, 15, MAX(40, cell.bounds.size.width - 43 - 12), 18);
    NSImage* site = self.iconForSuggestion ? self.iconForSuggestion(s) : nil;
    static NSDictionary* cicons = @{ @"go" : @"magnifyingglass", @"tab" : @"square.on.square", @"space" : @"square.stack",
                                     @"history" : @"clock", @"action" : @"command", @"site" : @"globe", @"search" : @"magnifyingglass",
                                     @"chatgpt" : @"bubble.left.and.text.bubble.right" };
    cell.imageView.image = site ?: [NSImage imageWithSystemSymbolName:cicons[s[@"kind"]] ?: @"globe" accessibilityDescription:nil];
    cell.imageView.contentTintColor = sel ? NSColor.whiteColor : [NSColor.labelColor colorWithAlphaComponent:0.55];
    return cell;
  }
  [cell viewWithTag:3].hidden = NO;
  cell.imageView.frame = NSMakeRect(kCommandRowIconX, 15, 16, 16);
  NSColor* secondary = sel ? [NSColor colorWithWhite:1 alpha:0.70] : [NSColor.labelColor colorWithAlphaComponent:0.33];
  // Arc 1.177 (shots/arc/7/bar-typed-*): 13 pt semibold titles; only history adds " — address" (no https:// or www.);
  // open tabs, actions, the typed text and search suggestions are their title alone.
  NSMutableAttributedString* a = [[NSMutableAttributedString alloc]
      initWithString:s[@"title"] ?: @""
          attributes:@{NSFontAttributeName : [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold], NSForegroundColorAttributeName : primary}];
  NSString* rowKind = s[@"kind"];
  BOOL searchRow = [rowKind isEqual:@"search"] || ([rowKind isEqual:@"go"] && [s[@"subtitle"] isEqual:@"Search"]);
  NSString* subText = s[@"subtitle"];
  if ([rowKind isEqual:@"history"]) {
    NSString* u = s[@"url"] ?: @"";
    for (NSString* scheme in @[ @"https://", @"http://" ])
      if ([u hasPrefix:scheme]) u = [u substringFromIndex:scheme.length];
    if ([u hasPrefix:@"www."]) u = [u substringFromIndex:4];
    subText = u;
  } else if ([rowKind isEqual:@"tab"] || [rowKind isEqual:@"action"] || searchRow) {
    subText = nil;
  }
  NSString* sub = subText.length ? [@" — " stringByAppendingString:subText] : @"";
  [a appendAttributedString:[[NSAttributedString alloc] initWithString:sub
                                                            attributes:@{NSFontAttributeName : [NSFont systemFontOfSize:13],
                                                                         NSForegroundColorAttributeName : secondary}]];
  cell.textField.attributedStringValue = a;
  NSTextField* hint = [cell viewWithTag:3];
  NSImageView* arrow = [cell viewWithTag:4];
  NSString* kind = s[@"kind"];
  if ([kind isEqual:@"go"] && [s[@"subtitle"] isEqual:@"Search"]) kind = @"search";
  BOOL tabRow = [kind isEqual:@"tab"];
  // Arc keeps "Switch to Tab" on every open-tab row (a tab in another Space shows that Space's name); search rows and
  // actions have nothing there, actions show their shortcut chip instead.
  hint.stringValue = tabRow ? ([s[@"spaceName"] length] ? s[@"spaceName"] : @"Switch to Tab")
                   : (sel && !searchRow && ![kind isEqual:@"action"]) ? (kinds[kind] ?: @"") : @"";
  NSTextField* chip = [cell viewWithTag:5];
  NSMenuItem* mi = [kind isEqual:@"action"] && [s[@"item"] isKindOfClass:NSMenuItem.class] ? s[@"item"] : nil;
  NSString* keys = mi ? ShortcutGlyphs(mi) : @"";
  chip.hidden = !keys.length;
  chip.stringValue = keys;
  chip.textColor = sel ? [NSColor colorWithWhite:0 alpha:0.55] : [NSColor.labelColor colorWithAlphaComponent:0.55];
  chip.layer.backgroundColor = (sel ? NSColor.whiteColor : [NSColor.labelColor colorWithAlphaComponent:0.08]).CGColor;
  CGFloat cw = keys.length ? ceil(chip.attributedStringValue.size.width) + 14 : 0;
  chip.frame = NSMakeRect(cell.bounds.size.width - 10 - cw, 14, cw, 20);
  hint.textColor = sel ? [NSColor colorWithWhite:1 alpha:0.85] : secondary;
  arrow.hidden = !tabRow;
  // Arc 1.177: on the selected row the arrow's square is solid white and the arrow takes the pill's colour.
  arrow.contentTintColor = sel ? (gCommandPillColor ?: CommandSelectedColor()) : [NSColor.labelColor colorWithAlphaComponent:0.55];
  arrow.layer.backgroundColor = (sel ? NSColor.whiteColor : [NSColor.labelColor colorWithAlphaComponent:0.08]).CGColor;
  CGFloat W = cell.bounds.size.width, aw = arrow.hidden ? 0 : 24;
  arrow.frame = NSMakeRect(W - 10 - 24, 13, 24, 24);
  CGFloat hw = hint.stringValue.length ? ceil(hint.attributedStringValue.size.width) + 4 : 0;
  hint.frame = NSMakeRect(W - 14 - aw - (aw ? 4 : 0) - hw, 17, hw, 16);
  CGFloat right = hw ? NSMinX(hint.frame) - 12 : (cw ? NSMinX(chip.frame) - 12 : W - 12);
  cell.textField.frame = NSMakeRect(kCommandRowTitleX, 15, MAX(40, right - kCommandRowTitleX), 18);
  NSImage* site = self.iconForSuggestion ? self.iconForSuggestion(s) : nil;
  // Arc 1.177: a tab with no icon of its own shows a globe; split actions show a split picture, not a generic one.
  NSString* symbol = icons[s[@"kind"]] ?: @"globe";
  if (tabRow) symbol = @"globe";
  if (mi) {
    static NSDictionary* splitIcons = @{
      @"addVerticalSplit:" : @"rectangle.split.2x1", @"addLeftSplit:" : @"rectangle.split.2x1",
      @"addRightSplit:" : @"rectangle.split.2x1", @"addHorizontalSplit:" : @"rectangle.split.1x2",
      @"addTopSplit:" : @"rectangle.split.1x2", @"addBottomSplit:" : @"rectangle.split.1x2"
    };
    symbol = splitIcons[NSStringFromSelector(mi.action)] ?: symbol;
  }
  cell.imageView.image = site ?: [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
  cell.imageView.identifier = site ? @"site" : symbol;  // tests read which picture a row shows
  cell.imageView.contentTintColor = sel ? NSColor.whiteColor : [NSColor.labelColor colorWithAlphaComponent:0.55];
  return cell;
}
- (NSTableRowView*)tableView:(NSTableView*)t rowViewForRow:(NSInteger)row { return [CommandRowView new]; }
- (void)tableViewSelectionDidChange:(NSNotification*)n {
  NSTableView* t = n.object;
  [t reloadDataForRowIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, (NSUInteger)t.numberOfRows)]
               columnIndexes:[NSIndexSet indexSetWithIndex:0]];
}
@end

// Watches the pointer over a control without taking its clicks (the Library button's downloads stack, Arc 1.177).
@interface PointerWatchView : NSView
@property(nonatomic, copy) void (^hovered)(BOOL inside);
@end
@implementation PointerWatchView
- (NSView*)hitTest:(NSPoint)p { return nil; }
- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  for (NSTrackingArea* t in self.trackingAreas) [self removeTrackingArea:t];
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                     options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow |
                                                             NSTrackingInVisibleRect
                                                       owner:self
                                                    userInfo:nil]];
}
- (void)mouseEntered:(NSEvent*)e { if (_hovered) _hovered(YES); }
- (void)mouseExited:(NSEvent*)e { if (_hovered) _hovered(NO); }
@end

@interface MainWindowController () <NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate,
                                    NSMenuDelegate, NoteEditorDelegate>
@end

// The gap between two split panes; dragging it resizes them.
// Arc's sidebar pill (address bar): translucent white over the Space colour in dark mode, dark tint in light mode
// (Arc colour catalogue: SidebarItemBackground / SidebarItemHoveredBackground). Click opens the command bar.
@interface SidebarPillView : NSView
@property(nonatomic, copy) void (^onClick)(void);
@property(nonatomic, copy) void (^hoverChanged)(void);
@property(nonatomic) BOOL hovered;
@end
@implementation SidebarPillView
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {
  BOOL dark = [self.effectiveAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] ==
              NSAppearanceNameDarkAqua;
  NSColor* c = dark ? [NSColor colorWithSRGBRed:0.98 green:0.984 blue:1 alpha:self.hovered ? 0.15 : 0.10]
                    : [NSColor colorWithSRGBRed:0.055 green:0.059 blue:0.063 alpha:self.hovered ? 0.10 : 0.05];
  self.layer.backgroundColor = c.CGColor;
  self.layer.cornerRadius = 10;
}
- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  for (NSTrackingArea* t in self.trackingAreas) [self removeTrackingArea:t];
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                     options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow |
                                                             NSTrackingInVisibleRect
                                                       owner:self userInfo:nil]];
}
- (void)mouseEntered:(NSEvent*)e {
  self.hovered = YES;
  self.needsDisplay = YES;
  if (self.hoverChanged) self.hoverChanged();
}
- (void)mouseExited:(NSEvent*)e {
  self.hovered = NO;
  self.needsDisplay = YES;
  if (self.hoverChanged) self.hoverChanged();
}
- (void)mouseUp:(NSEvent*)e { if (self.onClick) self.onClick(); }
@end

// Arc's Space style editor has a grain slider: a fine monochrome noise over the theme colours. NotArc draws its own
// noise tile once (seeded, so it looks the same every launch) and repeats it as a pattern colour.
static constexpr float kMaxGrainOpacity = 0.35;
static CGColorRef GrainPatternColor() {
  static NSColor* color;
  if (!color) {
    const int n = 128;
    NSBitmapImageRep* rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:nullptr pixelsWide:n pixelsHigh:n bitsPerSample:8
                                                               samplesPerPixel:2 hasAlpha:YES isPlanar:NO
                                                                colorSpaceName:NSCalibratedWhiteColorSpace bytesPerRow:n * 2
                                                                  bitsPerPixel:16];
    uint32_t seed = 0x9E3779B9u;
    unsigned char* px = rep.bitmapData;
    for (int i = 0; i < n * n; ++i) {
      seed = seed * 1664525u + 1013904223u;  // small LCG: deterministic, no allocation
      unsigned v = seed >> 24;
      px[i * 2] = v > 127 ? 255 : 0;          // white or black speck
      px[i * 2 + 1] = (unsigned char)((v * 37u) & 0x7F);  // varying strength
    }
    NSImage* img = [[NSImage alloc] initWithSize:NSMakeSize(n / 2, n / 2)];  // @2x tile
    [img addRepresentation:rep];
    color = [NSColor colorWithPatternImage:img];
  }
  return color.CGColor;
}

// Arc's page card edge (#122): a hairline border on the card (Arc's colour catalogue: TabListOverlapBorder, black 5%
// in light, white 5% in dark) and, in light mode only, a soft two-layer shadow under it (Arc's card views carry a
// shadowConfiguration and a secondaryShadowConfiguration), so a white page still stands off a pale Space colour.
// The view sits behind the card; the card itself clips the page, so its own layer can't cast the shadow.
@interface CardEdgeView : NSView
@property(nonatomic, weak) NSView* card;
@end
@implementation CardEdgeView
- (BOOL)wantsUpdateLayer { return YES; }
- (void)viewDidChangeEffectiveAppearance { self.needsDisplay = YES; }
- (void)setFrame:(NSRect)f { [super setFrame:f]; self.needsDisplay = YES; }
- (void)updateLayer {
  BOOL dark = [self.effectiveAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] ==
              NSAppearanceNameDarkAqua;
  CGFloat radius = self.card.layer.cornerRadius;
  CGPathRef path = CGPathCreateWithRoundedRect(self.bounds, radius, radius, nullptr);
  BOOL shadow = !dark && radius > 0;
  // Hidden under the card; a shadow needs something to cast it. Clear when there's no shadow (dark, or a square card):
  // then nothing white can ever show around a page.
  self.layer.backgroundColor = shadow ? NSColor.whiteColor.CGColor : NSColor.clearColor.CGColor;
  self.layer.cornerRadius = radius;
  self.layer.shadowPath = path;
  self.layer.shadowColor = NSColor.blackColor.CGColor;
  self.layer.shadowOffset = CGSizeMake(0, -1);
  self.layer.shadowRadius = 4;
  self.layer.shadowOpacity = dark || radius == 0 ? 0 : 0.10;
  CALayer* tight = self.layer.sublayers.firstObject;
  if (!tight) {
    tight = [CALayer layer];
    [self.layer addSublayer:tight];
  }
  tight.frame = self.bounds;
  tight.cornerRadius = radius;
  tight.backgroundColor = shadow ? NSColor.whiteColor.CGColor : NSColor.clearColor.CGColor;
  tight.shadowPath = path;
  tight.shadowColor = NSColor.blackColor.CGColor;
  tight.shadowOffset = CGSizeZero;
  tight.shadowRadius = 1;
  tight.shadowOpacity = dark || radius == 0 ? 0 : 0.06;
  CGPathRelease(path);
  self.card.layer.borderWidth = radius == 0 ? 0 : 1;
  self.card.layer.borderColor = (dark ? [NSColor colorWithWhite:1 alpha:0.05] : [NSColor colorWithWhite:0 alpha:0.05]).CGColor;
}
@end

// Arc's sidebar rows: 36 pt rounded pills with Arc's selected / hovered / multi-selected colours
// (Arc colour catalogue: TabCellBackgroundCurrent, ...PreviousHovered, ...Mutiselected; light mode adds a shadow).
constexpr CGFloat kRowHeight = 36, kRowRadius = 8;
// Arc measurements (1x screenshot of Arc 1.169's sidebar): rows repeat every 41 pt (36 pt pill + 5 pt gap); the
// Pinned section has no label; Today starts with a hairline 10 pt down, then the "+ New Tab" row.
constexpr CGFloat kRowPitch = 41, kPinnedHeaderHeight = 6,
                  kNewTabHeaderHeight = 60;  // Arc 1.177: the Pinned/Today line 29.5 pt above the New Tab text's middle
// Arc's default (unthemed) dark Space: deep indigo, slightly lighter at the bottom; text is lavender, not white.
static NSColor* ArcDefaultTabText() { return [NSColor colorWithSRGBRed:0xda / 255.0 green:0xd9 / 255.0 blue:0xfe / 255.0 alpha:1]; }
// Sidebar row ink: black in light, white in dark, at `alpha`, resolved when drawn, so a row made in one mode is right
// in the other ("+ New Tab" stayed white on a light sidebar after a switch from dark, test Mac Dec 17).
static NSColor* SidebarInk(CGFloat alpha) {
  static NSMutableDictionary<NSNumber*, NSColor*>* cache = [NSMutableDictionary dictionary];
  NSNumber* k = @(alpha);
  if (NSColor* c = cache[k]) return c;
  NSColor* c = [NSColor colorWithName:nil dynamicProvider:^NSColor*(NSAppearance* a) {
    BOOL dark = [a bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] == NSAppearanceNameDarkAqua;
    return [NSColor colorWithWhite:dark ? 1 : 0 alpha:alpha];
  }];
  cache[k] = c;
  return c;
}

// Arc's sidebar icons (traffic-light row, Library, "+"): white ~60% on a dark Space, black ~45% on a light one
// (measured from Omar's Arc screenshot: #9F9CAF over #120D39).
static NSColor* SidebarIconColor() {
  static NSColor* c = [NSColor colorWithName:@"NotArcSidebarIcon" dynamicProvider:^NSColor*(NSAppearance* a) {
    BOOL dark = [a bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] == NSAppearanceNameDarkAqua;
    // Arc 1.177: its sidebar icons (top row, bottom bar) are 57% black in light, 60% white in dark.
    return dark ? [NSColor colorWithWhite:1 alpha:0.60] : [NSColor colorWithWhite:0 alpha:0.57];
  }];
  return c;
}
static NSColor* SidebarIconDimColor() {  // disabled back / forward
  static NSColor* c = [NSColor colorWithName:@"NotArcSidebarIconDim" dynamicProvider:^NSColor*(NSAppearance* a) {
    BOOL dark = [a bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] == NSAppearanceNameDarkAqua;
    // Arc draws disabled ones at 22% black / 25% white; a disabled NSButton halves its image, hence twice that here.
    return dark ? [NSColor colorWithWhite:1 alpha:0.50] : [NSColor colorWithWhite:0 alpha:0.44];
  }];
  return c;
}
// Arc's Space dots: the current one white ~50%, the others ~17% (black on a light Space).
static NSColor* SpaceDotColor(BOOL current) {
  return [NSColor colorWithName:nil dynamicProvider:^NSColor*(NSAppearance* a) {
    BOOL dark = [a bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] == NSAppearanceNameDarkAqua;
    return [NSColor colorWithWhite:dark ? 1 : 0 alpha:current ? (dark ? 0.50 : 0.45) : (dark ? 0.17 : 0.15)];
  }];
}

static const CGFloat kLibraryWidth = 416;  // Arc 1.177: the sidebar's width while the Library is open
// Arc's default blue, the open Library tile's icon on the default theme (shots/arc/3/bottom-library-*).
static NSColor* LibraryDefaultAccent() { return [NSColor colorWithSRGBRed:36 / 255.0 green:47 / 255.0 blue:1 alpha:1]; }

// Where a symbol's ink sits inside its image, as fractions of the image (its padding differs between macOS builds).
static NSRect SymbolInkFraction(NSImage* img) {
  NSSize sz = img.size;
  NSInteger W = (NSInteger)ceil(sz.width * 8), H = (NSInteger)ceil(sz.height * 8);
  if (W < 1 || H < 1) return NSMakeRect(0, 0, 1, 1);
  NSBitmapImageRep* rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:W pixelsHigh:H
                                                                bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
                                                               colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
  [NSGraphicsContext saveGraphicsState];
  NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
  [img drawInRect:NSMakeRect(0, 0, W, H)];
  [NSGraphicsContext restoreGraphicsState];
  NSInteger x0 = W, x1 = -1, y0 = H, y1 = -1;
  for (NSInteger y = 0; y < H; ++y)
    for (NSInteger x = 0; x < W; ++x)
      if ([rep colorAtX:x y:y].alphaComponent > 0.5) x0 = MIN(x0, x), x1 = MAX(x1, x), y0 = MIN(y0, y), y1 = MAX(y1, y);
  if (x1 < 0) return NSMakeRect(0, 0, 1, 1);
  // the bitmap's rows run top down
  return NSMakeRect((CGFloat)x0 / W, (CGFloat)(H - 1 - y1) / H, (CGFloat)(x1 - x0 + 1) / W, (CGFloat)(y1 - y0 + 1) / H);
}
// The rect to draw an image in so its ink (at `frac`) lands exactly on `ink`.
static NSRect RectPlacingInk(NSRect ink, NSRect frac) {
  CGFloat w = NSWidth(ink) / NSWidth(frac), h = NSHeight(ink) / NSHeight(frac);
  return NSMakeRect(NSMinX(ink) - NSMinX(frac) * w, NSMinY(ink) - NSMinY(frac) * h, w, h);
}
// Arc's Library icon at the bottom left: a filled archive box with a small sparkle at its top right (Omar's Arc
// screenshot, Dec 8). Drawn from SF Symbols as a template, so it takes the sidebar icon colour.
static NSImage* ArcLibraryIcon() {
  // Drawn to Arc 1.177's ink: 15 x 16 pt, the box 12 pt wide at the bottom left, the sparkle over its top right.
  // Placed by each symbol's measured ink, not its image size: the symbols' padding changes between macOS builds
  // (BOTTOMBAR measured 14 x 14 on macOS 26.6.2 when the images were placed by their frames).
  static NSImage* icon;
  if (icon) return icon;
  NSImage* box = [[NSImage imageWithSystemSymbolName:@"archivebox.fill" accessibilityDescription:nil]
      imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightMedium]];
  NSImage* spark = [[NSImage imageWithSystemSymbolName:@"sparkle" accessibilityDescription:nil]
      imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:9 weight:NSFontWeightHeavy]];
  NSSize bs = box.size, ss = spark.size;
  NSRect bf = SymbolInkFraction(box), sf = SymbolInkFraction(spark);
  CGFloat bw = 12, bh = bw * (NSHeight(bf) * bs.height) / MAX(0.01, NSWidth(bf) * bs.width);
  CGFloat sw = 6, sh = sw * (NSHeight(sf) * ss.height) / MAX(0.01, NSWidth(sf) * ss.width);
  NSSize size = NSMakeSize(15, 16);
  NSRect boxRect = RectPlacingInk(NSMakeRect(0, 0, bw, bh), bf);
  NSRect sparkRect = RectPlacingInk(NSMakeRect(size.width - sw, size.height - sh, sw, sh), sf);
  icon = [NSImage imageWithSize:size flipped:NO drawingHandler:^BOOL(NSRect) {
    [box drawInRect:boxRect];
    [spark drawInRect:sparkRect];
    return YES;
  }];
  [icon setTemplate:YES];  // (.template is a C++ keyword)
  icon.accessibilityDescription = @"Library (archive box)";
  return icon;
}

// Arc's Space dots between the Library icon and "+": centred between the two, spread apart as the sidebar widens and
// closed up as it narrows (34 pt apart at Arc's default width), and smaller once they're closer than that. The view
// spans from the Library icon's centre to the "+" button's centre and lays its buttons out on every resize.
static const CGFloat kSpaceDotPitch = 34, kSpaceDotPoint = 7, kSpaceDotEdge = 22;
static const CGFloat kSpaceDotSpan = 273 - 17 - 31;  // the view's width at Arc's default sidebar width
// A round dot, drawn rather than an SF Symbol: a symbol in a wide borderless button lost its bottom row of pixels.
static NSImage* SpaceDotImage(CGFloat diameter) {
  static NSMutableDictionary<NSNumber*, NSImage*>* cache = [NSMutableDictionary dictionary];
  if (NSImage* hit = cache[@(diameter)]) return hit;
  NSImage* dot = [NSImage imageWithSize:NSMakeSize(diameter + 2, diameter + 2) flipped:NO drawingHandler:^BOOL(NSRect) {
    [NSColor.blackColor setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(1, 1, diameter, diameter)] fill];
    return YES;
  }];
  [dot setTemplate:YES];
  cache[@(diameter)] = dot;
  return dot;
}
// Arc (arc-parity 6, shots/arc/6/tab-onto-space-icon-*): a tab dragged over a Space's icon shows that Space's name
// and key ("Work ⌃2"); after a short hover the sidebar springs to that Space and the tab can be dropped at the line
// there. Dropped on the icon itself, it goes to the top of that Space's Today.
@protocol SpaceDotsDropOwner
- (BOOL)canDropOnSpaceIcon:(id<NSDraggingInfo>)info;
- (void)springLoadSpaceAtIndex:(NSUInteger)index;
- (BOOL)dropDraggedItems:(id<NSDraggingInfo>)info onSpaceAtIndex:(NSUInteger)index;
- (NSUInteger)currentSpaceIndex;
- (void)moveSpaceFromIndex:(NSUInteger)from toIndex:(NSUInteger)to;  // a Space icon dragged along the switcher
@end
static const NSTimeInterval kSpaceSpringDelay = 0.5;

@interface SpaceDotsView : NSView
@property(nonatomic, weak) id<SpaceDotsDropOwner> owner;
@property(nonatomic, strong) NSTextField* dragTip;  // the hovered Space's name and key, during a drag (not a subview)
@property(nonatomic) NSInteger hoverIndex;          // -1: none
@property(nonatomic, weak) NSButton* reorderDot;     // the Space icon being dragged along the switcher (Arc)
@property(nonatomic) CGFloat reorderX;               // where the pointer holds it
@property(nonatomic) NSInteger reorderTarget;        // the slot it would land in
- (void)layoutDots;
- (NSInteger)dotIndexAt:(NSPoint)windowPoint;
- (void)beginReorderOf:(NSButton*)dot;
- (void)reorderMovedTo:(CGFloat)x;
- (void)endReorder;
@end

// Arc: Space icons in the switcher can be dragged sideways to reorder the Spaces; the others slide to make room and
// the icon lands in the open slot. A press without a drag is a click (switch to that Space).
// Arc 1.177 (shots/arc/3/space-dots-hover*): hovering a Space's dot or icon shows a 32 pt rounded square behind it,
// black 10% in light, white 8% in dark, with the "Space 1 ⌃1" tip.
@interface SpaceDotButton : NSButton
@property(nonatomic) BOOL hovered;
- (NSDictionary*)hoverSquareForTest;
@end
@implementation SpaceDotButton {
  CALayer* _square;
}
- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  for (NSTrackingArea* t in self.trackingAreas) [self removeTrackingArea:t];
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                     options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways |
                                                             NSTrackingInVisibleRect
                                                       owner:self
                                                    userInfo:nil]];
}
- (void)mouseEntered:(NSEvent*)e { self.hovered = YES; }
- (void)mouseExited:(NSEvent*)e { self.hovered = NO; }
- (void)setHovered:(BOOL)hovered {
  _hovered = hovered;
  [self updateSquare];
}
- (void)viewDidChangeEffectiveAppearance {
  [super viewDidChangeEffectiveAppearance];
  [self updateSquare];
}
- (void)layout {
  [super layout];
  [self updateSquare];
}
- (void)updateSquare {
  self.wantsLayer = YES;
  self.layer.masksToBounds = NO;
  if (!_square) {
    _square = [CALayer layer];
    _square.name = @"hoverSquare";
    _square.cornerRadius = 6;
    [self.layer insertSublayer:_square atIndex:0];
  }
  BOOL dark = [self.effectiveAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] ==
              NSAppearanceNameDarkAqua;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  NSRect b = self.layer.bounds;
  _square.frame = NSMakeRect(NSMidX(b) - 16, NSMidY(b) - 16, 32, 32);
  _square.backgroundColor = (dark ? [NSColor colorWithWhite:1 alpha:0.08] : [NSColor colorWithWhite:0 alpha:0.10]).CGColor;
  _square.hidden = !_hovered;
  [CATransaction commit];
}
- (NSDictionary*)hoverSquareForTest {
  [self updateSquare];
  return @{ @"shown" : @(!_square.hidden), @"size" : @(NSWidth(_square.frame)), @"radius" : @(_square.cornerRadius),
            @"alpha" : @(CGColorGetAlpha(_square.backgroundColor)), @"white" : @(CGColorGetNumberOfComponents(_square.backgroundColor) >= 2 ?
                                                                                    CGColorGetComponents(_square.backgroundColor)[0] : -1) };
}
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (void)mouseDown:(NSEvent*)e {
  SpaceDotsView* bar = [self.superview isKindOfClass:SpaceDotsView.class] ? (SpaceDotsView*)self.superview : nil;
  CGFloat startX = e.locationInWindow.x;
  BOOL dragging = NO;
  for (;;) {
    NSEvent* n = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp
                                    untilDate:[NSDate dateWithTimeIntervalSinceNow:5]
                                       inMode:NSEventTrackingRunLoopMode
                                      dequeue:YES];
    if (!n) {
      if (NSEvent.pressedMouseButtons & 1) continue;  // held still
      break;
    }
    if (n.type == NSEventTypeLeftMouseUp) break;
    if (!dragging && bar && bar.subviews.count > 1 && fabs(n.locationInWindow.x - startX) > 3) {
      dragging = YES;
      [bar beginReorderOf:self];
    }
    if (dragging) [bar reorderMovedTo:[bar convertPoint:n.locationInWindow fromView:nil].x];
  }
  if (dragging)
    [bar endReorder];
  else
    [self sendAction:self.action to:self.target];
}
@end
@implementation SpaceDotsView
- (instancetype)initWithFrame:(NSRect)f {
  if ((self = [super initWithFrame:f])) {
    _hoverIndex = -1;
    [self registerForDraggedTypes:@[ @"io.github.donnadieu.notarc.sidebar-item" ]];
  }
  return self;
}
- (NSInteger)dotIndexAt:(NSPoint)windowPoint {
  NSPoint p = [self convertPoint:windowPoint fromView:nil];
  for (NSButton* b in self.subviews)
    if (NSPointInRect(p, NSInsetRect(b.frame, -2, -4))) return b.tag;
  return -1;
}
- (void)showDragTipFor:(NSInteger)index {
  NSButton* dot = nil;
  for (NSButton* b in self.subviews)
    if (b.tag == index) dot = b;
  if (!dot || !self.superview) {
    [self hideDragTip];
    return;
  }
  if (!self.dragTip) {
    NSTextField* t = [NSTextField labelWithString:@""];
    t.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    t.alignment = NSTextAlignmentCenter;
    t.textColor = NSColor.whiteColor;
    t.wantsLayer = YES;
    t.layer.backgroundColor = [NSColor colorWithWhite:0.12 alpha:0.92].CGColor;
    t.layer.cornerRadius = 6;
    self.dragTip = t;
  }
  self.dragTip.stringValue = dot.toolTip ?: @"";
  NSSize s = self.dragTip.intrinsicContentSize;
  NSRect d = [self.superview convertRect:dot.frame fromView:self];
  CGFloat w = s.width + 14;
  self.dragTip.frame = NSMakeRect(round(NSMidX(d) - w / 2), NSMaxY(d) + 4, w, s.height + 6);
  if (self.dragTip.superview != self.superview) [self.superview addSubview:self.dragTip positioned:NSWindowAbove relativeTo:nil];
}
- (void)hideDragTip { [self.dragTip removeFromSuperview]; }
- (void)springFired:(NSNumber*)index {
  if (index.integerValue != self.hoverIndex) return;
  [self.owner springLoadSpaceAtIndex:(NSUInteger)index.integerValue];
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info { return [self draggingUpdated:info]; }
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)info {
  if (![self.owner canDropOnSpaceIcon:info]) return NSDragOperationNone;
  NSInteger i = [self dotIndexAt:info.draggingLocation];
  if (i != self.hoverIndex) {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(springFired:) object:@(self.hoverIndex)];
    self.hoverIndex = i;
    if (i >= 0 && (NSUInteger)i != [self.owner currentSpaceIndex])
      [self performSelector:@selector(springFired:) withObject:@(i) afterDelay:kSpaceSpringDelay
                    inModes:@[ NSRunLoopCommonModes, NSEventTrackingRunLoopMode ]];
  }
  if (i < 0) {
    [self hideDragTip];
    return NSDragOperationNone;
  }
  [self showDragTipFor:i];
  return NSDragOperationMove;
}
- (void)endHover {
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(springFired:) object:@(self.hoverIndex)];
  self.hoverIndex = -1;
  [self hideDragTip];
}
- (void)draggingExited:(id<NSDraggingInfo>)info { [self endHover]; }
- (void)draggingEnded:(id<NSDraggingInfo>)info { [self endHover]; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info {
  NSInteger i = [self dotIndexAt:info.draggingLocation];
  [self endHover];
  return i >= 0 && [self.owner dropDraggedItems:info onSpaceAtIndex:(NSUInteger)i];
}
- (void)setFrameSize:(NSSize)s {
  [super setFrameSize:s];
  [self layoutDots];
}
- (NSView*)hitTest:(NSPoint)p {  // only the dots take clicks; the Library and "+" buttons under the ends stay clickable
  NSView* hit = [super hitTest:p];
  return hit == self ? nil : hit;
}
- (CGFloat)dotPitch {
  NSUInteger n = self.subviews.count;
  CGFloat W = NSWidth(self.bounds);
  CGFloat pitch = kSpaceDotPitch * W / kSpaceDotSpan;
  if (n > 1) pitch = MIN(pitch, MAX(0, W - 2 * kSpaceDotEdge) / (n - 1));
  return pitch;
}
- (CGFloat)dotCenterX:(NSUInteger)i {
  NSUInteger n = self.subviews.count;
  CGFloat pitch = [self dotPitch];
  return NSWidth(self.bounds) / 2 - pitch * (n - 1) / 2 + pitch * i;
}
- (void)beginReorderOf:(NSButton*)dot {
  self.reorderDot = dot;
  self.reorderTarget = dot.tag;
  self.reorderX = NSMidX(dot.frame);
  [self hideDragTip];
}
- (void)reorderMovedTo:(CGFloat)x {
  NSUInteger n = self.subviews.count;
  if (!self.reorderDot || !n) return;
  CGFloat pitch = MAX(1, [self dotPitch]);
  self.reorderX = MAX([self dotCenterX:0], MIN([self dotCenterX:n - 1], x));
  NSInteger t = (NSInteger)lround((self.reorderX - [self dotCenterX:0]) / pitch);
  self.reorderTarget = MAX(0, MIN((NSInteger)n - 1, t));
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    ctx.duration = 0.15;
    ctx.allowsImplicitAnimation = YES;
    [self layoutDots];
  }];
}
- (void)endReorder {
  NSButton* dot = self.reorderDot;
  NSInteger to = self.reorderTarget;
  self.reorderDot = nil;
  if (dot && to != dot.tag)
    [self.owner moveSpaceFromIndex:(NSUInteger)dot.tag toIndex:(NSUInteger)to];  // rebuilds the icons
  else
    [self layoutDots];
}
- (void)layoutDots {
  NSArray<NSButton*>* dots = self.subviews;
  NSUInteger n = dots.count;
  if (!n) return;
  CGFloat H = NSHeight(self.bounds);
  CGFloat pitch = [self dotPitch];
  CGFloat scale = MAX(0.55, MIN(1, pitch / kSpaceDotPitch));
  CGFloat slot = MAX(10, pitch);
  // Mid-reorder: the held icon follows the pointer; the rest fill the other slots in order.
  NSMutableArray<NSButton*>* order = [dots mutableCopy];
  if (self.reorderDot && [order containsObject:self.reorderDot]) {
    [order removeObject:self.reorderDot];
    [order insertObject:self.reorderDot atIndex:(NSUInteger)MIN(self.reorderTarget, (NSInteger)order.count)];
  }
  for (NSUInteger i = 0; i < n; ++i) {
    NSButton* b = order[i];
    BOOL current = [b.identifier isEqualToString:@"current"];
    NSString* symbol = [b.cell.representedObject isKindOfClass:NSString.class] ? b.cell.representedObject : nil;
    NSImage* symImage = symbol ? [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil] : nil;
    if (symImage)
      b.image = [symImage imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:round(12 * scale)
                                                                                                      weight:NSFontWeightMedium]];
    else if (b.image)
      b.image = SpaceDotImage(round(kSpaceDotPoint * scale * 2) / 2);
    else
      b.font = [NSFont systemFontOfSize:round((current ? 15 : 13) * scale)];
    CGFloat cx = b == self.reorderDot ? self.reorderX : [self dotCenterX:i];
    NSRect f = NSMakeRect(round(cx - slot / 2), 0, round(slot), H);
    if (b == self.reorderDot || !NSAnimationContext.currentContext.allowsImplicitAnimation)
      b.frame = f;
    else
      b.animator.frame = f;
  }
}
@end

// NotArc's crashed-page drawing: a page with a folded corner, torn across by a zig-zag.
static NSImage* SadPageGlyph() {
  static NSImage* glyph;
  if (glyph) return glyph;
  glyph = [NSImage imageWithSize:NSMakeSize(72, 80) flipped:NO drawingHandler:^BOOL(NSRect) {
    [NSColor.blackColor setStroke];
    NSBezierPath* page = [NSBezierPath bezierPath];
    page.lineWidth = 5;
    page.lineJoinStyle = NSLineJoinStyleRound;
    page.lineCapStyle = NSLineCapStyleRound;
    [page moveToPoint:NSMakePoint(8, 6)];
    [page lineToPoint:NSMakePoint(8, 74)];
    [page lineToPoint:NSMakePoint(46, 74)];
    [page lineToPoint:NSMakePoint(64, 56)];
    [page lineToPoint:NSMakePoint(64, 6)];
    [page closePath];
    [page moveToPoint:NSMakePoint(46, 74)];
    [page lineToPoint:NSMakePoint(46, 56)];
    [page lineToPoint:NSMakePoint(64, 56)];
    [page stroke];
    NSBezierPath* tear = [NSBezierPath bezierPath];
    tear.lineWidth = 4;
    tear.lineJoinStyle = NSLineJoinStyleRound;
    tear.lineCapStyle = NSLineCapStyleRound;
    [tear moveToPoint:NSMakePoint(8, 30)];
    for (int k = 1; k <= 6; ++k) [tear lineToPoint:NSMakePoint(8 + k * 56.0 / 6, (k % 2) ? 38 : 28)];
    [tear stroke];
    return YES;
  }];
  [glyph setTemplate:YES];
  return glyph;
}

// A card for the bottom of the sidebar: icon, one line (tag 1) and a capsule button (tag 2).
static NSBox* SidebarBannerCard(NSString* symbol, id target, SEL action, NSString* button) {
  const CGFloat W = kSidebarDefaultWidth - 16, H = 36;  // follows the sidebar's width from there
  NSBox* card = [[NSBox alloc] initWithFrame:NSMakeRect(8, 44, W, H)];
  card.boxType = NSBoxCustom;
  card.borderWidth = 0;
  card.cornerRadius = 8;
  card.contentViewMargins = NSZeroSize;
  card.fillColor = [NSColor colorWithName:nil dynamicProvider:^NSColor*(NSAppearance* ap) {
    BOOL dark = [ap bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] == NSAppearanceNameDarkAqua;
    return [NSColor colorWithWhite:dark ? 1 : 0 alpha:dark ? 0.10 : 0.06];
  }];
  NSImageView* icon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil]];
  icon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightMedium];
  icon.frame = NSMakeRect(10, 10, 16, 16);
  icon.contentTintColor = NSColor.secondaryLabelColor;
  NSTextField* title = [NSTextField labelWithString:@""];
  title.tag = 1;
  title.lineBreakMode = NSLineBreakByTruncatingTail;
  title.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
  title.textColor = NSColor.labelColor;
  NSButton* b = [NSButton buttonWithTitle:button target:target action:action];
  b.tag = 2;
  b.bordered = NO;
  b.wantsLayer = YES;
  b.font = [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold];
  b.attributedTitle = [[NSAttributedString alloc]
      initWithString:button
          attributes:@{NSFontAttributeName : b.font, NSForegroundColorAttributeName : NSColor.labelColor}];
  CGFloat bw = ceil([button sizeWithAttributes:@{NSFontAttributeName : b.font}].width) + 20;
  b.frame = NSMakeRect(W - 7 - bw, 7, bw, 22);
  NSBox* pill = [[NSBox alloc] initWithFrame:b.frame];  // the capsule behind the button, following light / dark
  pill.boxType = NSBoxCustom;
  pill.borderWidth = 0;
  pill.cornerRadius = 11;
  pill.fillColor = [NSColor colorWithName:nil dynamicProvider:^NSColor*(NSAppearance* ap) {
    BOOL dark = [ap bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] == NSAppearanceNameDarkAqua;
    return dark ? NSColor.blackColor : NSColor.whiteColor;
  }];
  pill.identifier = @"bannerPill";
  title.frame = NSMakeRect(32, 10, NSMinX(b.frame) - 6 - 32, 16);
  title.autoresizingMask = NSViewWidthSizable;
  pill.autoresizingMask = b.autoresizingMask = NSViewMinXMargin;  // the button stays at the right end
  card.autoresizingMask = NSViewWidthSizable;
  for (NSView* v in @[ icon, title, pill, b ]) [card.contentView addSubview:v];
  return card;
}

// Arc's folder glyphs (drawn here, 16 pt templates): a closed folder, and an open one whose front leans forward.
static NSImage* FolderGlyph(BOOL open) {
  static NSImage* glyphs[2];
  if (glyphs[open]) return glyphs[open];
  NSImage* img = [NSImage imageWithSize:NSMakeSize(16, 16) flipped:NO drawingHandler:^BOOL(NSRect) {
    [NSColor.blackColor setStroke];
    NSBezierPath* back = [NSBezierPath bezierPath];
    back.lineWidth = 1.4;
    back.lineJoinStyle = NSLineJoinStyleRound;
    // back panel with the tab
    [back moveToPoint:NSMakePoint(1.7, 3)];
    [back lineToPoint:NSMakePoint(1.7, 12.6)];
    [back lineToPoint:NSMakePoint(5.8, 12.6)];
    [back lineToPoint:NSMakePoint(7.3, 11)];
    [back lineToPoint:NSMakePoint(13.6, 11)];
    [back lineToPoint:NSMakePoint(13.6, open ? 8.4 : 3)];
    if (!open) [back lineToPoint:NSMakePoint(1.7, 3)];
    [back stroke];
    NSBezierPath* front = [NSBezierPath bezierPath];
    front.lineWidth = 1.4;
    front.lineJoinStyle = NSLineJoinStyleRound;
    if (open) {  // the front flap, tilted toward the viewer
      [front moveToPoint:NSMakePoint(1.7, 3)];
      [front lineToPoint:NSMakePoint(4.2, 8.4)];
      [front lineToPoint:NSMakePoint(15.2, 8.4)];
      [front lineToPoint:NSMakePoint(12.6, 3)];
      [front closePath];
      [front stroke];
    } else {
      [front moveToPoint:NSMakePoint(1.7, 9.2)];
      [front lineToPoint:NSMakePoint(13.6, 9.2)];
      [front stroke];
    }
    return YES;
  }];
  [img setTemplate:YES];
  glyphs[open] = img;
  return img;
}

// Arc 1.177 (shots/arc/3/folder-{open,closed}-*): the folder glyph is drawn in the Space's colour, open or closed: in
// light a deep outline over a pale wash of that colour, in dark the colour itself with a lighter outline.
static NSImage* FolderGlyphTinted(BOOL open, NSColor* stroke, NSColor* fill) {
  static NSMutableDictionary<NSString*, NSImage*>* cache;
  if (!cache) cache = [NSMutableDictionary dictionary];
  NSColor* s = [stroke colorUsingColorSpace:NSColorSpace.sRGBColorSpace], *f = [fill colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
  NSString* key = [NSString stringWithFormat:@"%d %.3f %.3f %.3f %.3f %.3f %.3f", open, s.redComponent, s.greenComponent,
                                             s.blueComponent, f.redComponent, f.greenComponent, f.blueComponent];
  if (cache[key]) return cache[key];
  NSImage* img = [NSImage imageWithSize:NSMakeSize(16, 16) flipped:NO drawingHandler:^BOOL(NSRect) {
    NSBezierPath* back = [NSBezierPath bezierPath];
    back.lineWidth = 1.4;
    back.lineJoinStyle = NSLineJoinStyleRound;
    [back moveToPoint:NSMakePoint(1.7, 3)];
    [back lineToPoint:NSMakePoint(1.7, 12.6)];
    [back lineToPoint:NSMakePoint(5.8, 12.6)];
    [back lineToPoint:NSMakePoint(7.3, 11)];
    [back lineToPoint:NSMakePoint(13.6, 11)];
    [back lineToPoint:NSMakePoint(13.6, open ? 8.4 : 3)];
    if (!open) [back closePath];
    NSBezierPath* front = [NSBezierPath bezierPath];
    front.lineWidth = 1.4;
    front.lineJoinStyle = NSLineJoinStyleRound;
    if (open) {
      [front moveToPoint:NSMakePoint(1.7, 3)];
      [front lineToPoint:NSMakePoint(4.2, 8.4)];
      [front lineToPoint:NSMakePoint(15.2, 8.4)];
      [front lineToPoint:NSMakePoint(12.6, 3)];
      [front closePath];
    } else {
      [front moveToPoint:NSMakePoint(1.7, 9.2)];
      [front lineToPoint:NSMakePoint(13.6, 9.2)];
    }
    [f setFill];
    if (!open) [back fill];
    else {
      NSBezierPath* backFill = [back copy];
      [backFill lineToPoint:NSMakePoint(1.7, 3)];
      [backFill closePath];
      [backFill fill];
      [front fill];
    }
    [s setStroke];
    [back stroke];
    [front stroke];
    return YES;
  }];
  img.accessibilityDescription = open ? @"folder-open" : @"folder-closed";
  cache[key] = img;
  return img;
}
static BOOL IsFolderGlyph(NSImage* img, BOOL open) {
  return img == FolderGlyph(open) || [img.accessibilityDescription isEqual:open ? @"folder-open" : @"folder-closed"];
}
// The Space's colour, made vivid (Arc draws folders in the saturated base of the theme); Arc's own blue without one.
static NSColor* FolderAccent(NSColor* space) {
  if (!space) return [NSColor colorWithSRGBRed:31 / 255.0 green:42 / 255.0 blue:1 alpha:1];
  CGFloat h, sat, b, a;
  [[space colorUsingColorSpace:NSColorSpace.sRGBColorSpace] getHue:&h saturation:&sat brightness:&b alpha:&a];
  if (sat < 0.12) return [NSColor colorWithWhite:0.45 alpha:1];  // a grey theme: grey folders
  return [NSColor colorWithHue:h saturation:MAX(sat, 0.85) brightness:1 alpha:1];
}

static BOOL IsDark(NSView* v) {
  return [v.effectiveAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] ==
         NSAppearanceNameDarkAqua;
}
// Arc's tab titles never end in "...": a long title fades out toward the row's right edge.
@interface FadingLabel : NSTextField
- (void)updateFade;
@end
@implementation FadingLabel
- (void)setFrameSize:(NSSize)size {
  [super setFrameSize:size];
  [self updateFade];
}
- (void)updateFade {
  self.wantsLayer = YES;
  CGFloat w = self.bounds.size.width;
  if (w <= 0 || self.attributedStringValue.size.width <= w) {
    self.layer.mask = nil;
    return;
  }
  CAGradientLayer* g = [self.layer.mask isKindOfClass:CAGradientLayer.class] ? (CAGradientLayer*)self.layer.mask : [CAGradientLayer layer];
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  g.frame = self.bounds;
  g.startPoint = CGPointMake(0, 0.5);
  g.endPoint = CGPointMake(1, 0.5);
  g.colors = @[ (id)NSColor.blackColor.CGColor, (id)NSColor.blackColor.CGColor, (id)NSColor.clearColor.CGColor ];
  g.locations = @[ @0, @(MAX(0.0, 1 - 24 / w)), @1 ];
  self.layer.mask = g;
  [CATransaction commit];
}
- (BOOL)fadesForTest { return self.layer.mask != nil; }
@end

// Arc's sidebar top-row button: hovering an enabled one shows a rounded square behind its icon (black ~7% in light,
// white ~8% in dark, radius 6; shots/arc/3/top-*-hover-*). A disabled one shows none.
@interface NavHoverButton : NSButton
@property(nonatomic) BOOL hovered;
- (void)setHoveredForTest:(BOOL)on;
@end
@implementation NavHoverButton {
  CALayer* _square;
}
- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  for (NSTrackingArea* t in self.trackingAreas) [self removeTrackingArea:t];
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                     options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways |
                                                             NSTrackingInVisibleRect
                                                       owner:self
                                                    userInfo:nil]];
}
- (void)mouseEntered:(NSEvent*)e { self.hovered = YES; }
- (void)mouseExited:(NSEvent*)e { self.hovered = NO; }
- (void)setHoveredForTest:(BOOL)on { self.hovered = on; }
- (void)setEnabled:(BOOL)enabled {
  [super setEnabled:enabled];
  [self updateSquare];
}
- (void)setHovered:(BOOL)hovered {
  _hovered = hovered;
  [self updateSquare];
}
- (void)viewDidChangeEffectiveAppearance {
  [super viewDidChangeEffectiveAppearance];
  [self updateSquare];
}
- (void)updateSquare {
  self.wantsLayer = YES;
  if (!_square) {
    _square = [CALayer layer];
    _square.name = @"hoverSquare";
    _square.cornerRadius = 6;
    [self.layer insertSublayer:_square atIndex:0];
  }
  BOOL dark = [self.effectiveAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] ==
              NSAppearanceNameDarkAqua;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _square.frame = self.layer.bounds;
  _square.backgroundColor = (dark ? [NSColor colorWithWhite:1 alpha:0.08] : [NSColor colorWithWhite:0 alpha:0.07]).CGColor;
  _square.hidden = !(_hovered && self.enabled);
  [CATransaction commit];
}
- (void)layout {
  [super layout];
  [self updateSquare];
}
@end

// The close button Arc shows at the right of a tab row while it's hovered.
// Tests: "<points> <weight>" of a font, the weight by name ("14 regular", "10 bold").
static NSString* FontLookForTest(NSFont* f) {
  NSNumber* w = [[f.fontDescriptor objectForKey:NSFontTraitsAttribute] objectForKey:NSFontWeightTrait];
  NSString* name = w.stringValue;
  for (NSArray* k in @[ @[ @(NSFontWeightRegular), @"regular" ], @[ @(NSFontWeightMedium), @"medium" ],
                         @[ @(NSFontWeightSemibold), @"semibold" ], @[ @(NSFontWeightBold), @"bold" ] ])
    if (fabs(w.doubleValue - [k[0] doubleValue]) < 0.01) name = k[1];
  return [NSString stringWithFormat:@"%g %@", f.pointSize, name];
}
// Arc 1.177: the row's cross is SF xmark 13 pt bold, black / white at 57% (rendered and diffed against tab-row-*).
static const CGFloat kRowCrossPoints = 13;
static const NSFontWeight kRowCrossWeight = NSFontWeightBold;
@interface RowCloseButton : NSButton
@property(nonatomic) BOOL applies;  // the row is a tab (folders, sections and "+ New Tab" have none)
@property(nonatomic) BOOL mouseInside;
- (NSRect)hoverSquareForTest;   // the rounded square drawn behind the cross under the pointer
- (NSString*)crossLookForTest;  // "<pt> <weight> <ink alpha>"
@end
@implementation RowCloseButton
- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  for (NSTrackingArea* t in self.trackingAreas) [self removeTrackingArea:t];
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                     options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow |
                                                             NSTrackingInVisibleRect
                                                       owner:self
                                                    userInfo:nil]];
}
- (void)mouseEntered:(NSEvent*)e { self.mouseInside = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent*)e { self.mouseInside = NO; self.needsDisplay = YES; }
- (NSRect)hoverSquareForTest { return NSInsetRect(self.bounds, 1, 1); }  // Arc: 22 x 22
- (NSString*)crossLookForTest {
  NSColor* c = [self.contentTintColor colorUsingColorSpace:NSColorSpace.genericGrayColorSpace];
  return [NSString stringWithFormat:@"%@ %.2f", FontLookForTest([NSFont systemFontOfSize:kRowCrossPoints weight:kRowCrossWeight]),
                                    c.alphaComponent];
}
- (void)drawRect:(NSRect)r {
  if (self.mouseInside) {  // Arc: SidebarItemHoveredBackground behind the cross
    BOOL dark = [self.effectiveAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] ==
                NSAppearanceNameDarkAqua;
    [(dark ? [NSColor colorWithSRGBRed:0.98 green:0.984 blue:1 alpha:0.15] : [NSColor colorWithSRGBRed:0.055 green:0.059 blue:0.063 alpha:0.10]) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:[self hoverSquareForTest] xRadius:5 yRadius:5] fill];
  }
  [super drawRect:r];
}
@end

// Arc's "Clear" over the Today divider: plain 11 pt semibold text (no icon) drawn flush right in its frame, grey,
// darker under the pointer (shots/arc/3/clear-hover-*).
@interface TodayTextButton : NSButton
@property(nonatomic) BOOL mouseInside;
@property(nonatomic) BOOL darkInk;  // white ink (dark sidebars)
- (CGFloat)textWidth;
- (CGFloat)inkAlpha;
@end
@implementation TodayTextButton
+ (NSFont*)textFont { return [NSFont systemFontOfSize:10 weight:NSFontWeightBold]; }  // diffed against Arc's pixels
- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  for (NSTrackingArea* t in self.trackingAreas) [self removeTrackingArea:t];
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                     options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow |
                                                             NSTrackingInVisibleRect
                                                       owner:self
                                                    userInfo:nil]];
}
- (void)setMouseInside:(BOOL)inside {
  _mouseInside = inside;
  self.needsDisplay = YES;
}
- (void)mouseEntered:(NSEvent*)e { self.mouseInside = YES; }
- (void)mouseExited:(NSEvent*)e { self.mouseInside = NO; }
- (CGFloat)inkAlpha { return self.mouseInside ? (self.darkInk ? 0.8 : 0.85) : 0.5; }
- (NSDictionary*)textAttributes {
  return @{
    NSFontAttributeName : [TodayTextButton textFont],
    NSForegroundColorAttributeName : [NSColor colorWithWhite:self.darkInk ? 1 : 0 alpha:[self inkAlpha]]
  };
}
- (CGFloat)textWidth { return ceil([self.title sizeWithAttributes:[self textAttributes]].width); }
- (void)drawRect:(NSRect)r {
  NSDictionary* at = [self textAttributes];
  NSSize sz = [self.title sizeWithAttributes:at];
  [self.title drawAtPoint:NSMakePoint(NSWidth(self.bounds) - ceil(sz.width), round((NSHeight(self.bounds) - sz.height) / 2))
           withAttributes:at];
}
@end

// Owner of a tracking area that only reports enter / exit (the left-edge strip and the floating sidebar).
@interface HoverTracker : NSResponder
@property(nonatomic, copy) void (^entered)(void);
@property(nonatomic, copy) void (^exited)(void);
@end
@implementation HoverTracker
- (void)mouseEntered:(NSEvent*)e { if (self.entered) self.entered(); }
- (void)mouseExited:(NSEvent*)e { if (self.exited) self.exited(); }
- (void)mouseMoved:(NSEvent*)e {}
@end

// The thin slanted line between the panes of a split row (Arc: TabCellSlash).
@interface SplitSlashView : NSView
@end
@implementation SplitSlashView
- (void)drawRect:(NSRect)r {
  BOOL dark = [self.effectiveAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] ==
              NSAppearanceNameDarkAqua;
  [[NSColor colorWithWhite:dark ? 1 : 0 alpha:0.30] setStroke];
  NSBezierPath* p = [NSBezierPath bezierPath];
  p.lineWidth = 1;
  p.lineCapStyle = NSLineCapStyleRound;
  [p moveToPoint:NSMakePoint(NSMinX(self.bounds) + 1.5, NSMinY(self.bounds) + 1)];
  [p lineToPoint:NSMakePoint(NSMaxX(self.bounds) - 1.5, NSMaxY(self.bounds) - 1)];
  [p stroke];
}
@end

// The mini player card: tells its owner when the pointer enters or leaves (mute shows only while it's inside).
static const CGFloat kMediaCardHeight = 32;  // Arc (Omar's screenshot): x 8-264, 32 pt, 46 pt above the window bottom
@interface MediaCardView : NSView
@property(nonatomic, copy) void (^hoverChanged)(BOOL inside);
@property(nonatomic) BOOL inside;
@end
@implementation MediaCardView
- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  for (NSTrackingArea* t in self.trackingAreas) [self removeTrackingArea:t];
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                     options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways |
                                                             NSTrackingInVisibleRect
                                                       owner:self
                                                    userInfo:nil]];
}
- (void)mouseEntered:(NSEvent*)e {
  self.inside = YES;
  if (self.hoverChanged) self.hoverChanged(YES);
}
- (void)mouseExited:(NSEvent*)e {
  self.inside = NO;
  if (self.hoverChanged) self.hoverChanged(NO);
}
@end

// The sidebar's right edge (Arc: drag it to resize the sidebar). A thin strip over the gap between the sidebar and
// the page card, with the left-right resize cursor; reports the drag in screen points from where it started.
@interface SidebarEdgeView : NSView
@property(nonatomic, copy) void (^began)(void);
@property(nonatomic, copy) void (^moved)(CGFloat dx);
@property(nonatomic, copy) void (^ended)(void);
@property(nonatomic, readonly) NSCursor* cursor;
@end
@implementation SidebarEdgeView {
  CGFloat _startX;
}
- (NSCursor*)cursor { return NSCursor.resizeLeftRightCursor; }
- (BOOL)acceptsFirstMouse:(NSEvent*)event { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:self.cursor]; }
static CGFloat ScreenX(NSEvent* e) {
  NSWindow* w = e.window;
  return w ? [w convertPointToScreen:e.locationInWindow].x : e.locationInWindow.x;
}
- (void)mouseDown:(NSEvent*)e {
  _startX = ScreenX(e);
  if (self.began) self.began();
}
- (void)mouseDragged:(NSEvent*)e {
  if (self.moved) self.moved(ScreenX(e) - _startX);
}
- (void)mouseUp:(NSEvent*)e {
  if (self.moved) self.moved(ScreenX(e) - _startX);
  if (self.ended) self.ended();
}
@end

// A page title as the mini player shows it when the page doesn't say what's playing: no running clock such as
// "brain.fm (2:52)" or "1:02 / 3:40", and no leading play triangle.
NSString* MediaBarTitle(NSString* pageTitle) {
  NSString* t = pageTitle ?: @"";
  static NSRegularExpression* clock, *lead;
  if (!clock) {
    clock = [NSRegularExpression regularExpressionWithPattern:@"\\s*[(\\[]?\\d{1,2}(:\\d{2}){1,2}(\\s*/\\s*\\d{1,2}(:\\d{2}){1,2})?[)\\]]?\\s*"
                                                      options:0 error:nil];
    lead = [NSRegularExpression regularExpressionWithPattern:@"^[\\s\\x{25B6}\\x{25BA}\\x{23F8}|\\-:]+" options:0 error:nil];
  }
  t = [clock stringByReplacingMatchesInString:t options:0 range:NSMakeRange(0, t.length) withTemplate:@" "];
  t = [lead stringByReplacingMatchesInString:t options:0 range:NSMakeRange(0, t.length) withTemplate:@""];
  t = [t stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" \t-|:"]];
  return t.length ? t : (pageTitle ?: @"");
}

// The Pinned/Today line: Arc 1.177 black / white 15% (shots/arc/3/today-divider-clear-*, measured on the background).
static NSColor* SidebarDividerColor(BOOL dark) { return [NSColor colorWithWhite:dark ? 1 : 0 alpha:0.15]; }
// A sidebar row's pill: selected (Arc's TabCellBackgroundSelected) or hovered, light or dark.
static NSColor* SidebarRowFill(BOOL dark, BOOL selected, BOOL hovered) {
  // Light: Arc 1.177 measured (shots/arc/3/tab-row-hover-light): selected white ~75%, hovered black ~5% (was white 85%
  // and 50%, a guess). Dark: Arc's colour assets.
  if (selected) return dark ? [NSColor colorWithSRGBRed:0.98 green:0.984 blue:1 alpha:0.20] : [NSColor colorWithWhite:1 alpha:0.75];
  if (hovered) return dark ? [NSColor colorWithSRGBRed:0.98 green:0.984 blue:1 alpha:0.12] : [NSColor colorWithWhite:0 alpha:0.05];
  return nil;
}
@interface SidebarRowView : NSTableRowView
- (CGFloat)todayLineEnd;  // where the Today line stops (before Clear / Tidy while they show)
- (NSRect)pillRect;  // the row's rounded pill (the Today header's: its bottom 41 pt, "+ New Tab")
@property(nonatomic) BOOL hovered;
@property(nonatomic) BOOL multi;
@property(nonatomic) BOOL shownRow;  // the tab on screen: Arc keeps its white pill inside a multi-selection
@property(nonatomic) BOOL pressed;
@property(nonatomic) BOOL separatorAbove;  // Arc's hairline between Pinned and Today
@property(nonatomic) BOOL newTabRow;       // Today header: hairline, then a "+ New Tab" pill at the bottom
@property(nonatomic) BOOL dropTarget;      // a tab dragged in the list will land inside this folder
@end
@implementation SidebarRowView
- (void)setHovered:(BOOL)hovered {
  _hovered = hovered;
  [self syncCloseButton];
}
- (void)setSelected:(BOOL)selected {
  [super setSelected:selected];
  [self syncCloseButton];
}
- (void)didAddSubview:(NSView*)v {
  [super didAddSubview:v];
  [self syncCloseButton];
}
// Arc: the close button shows on the hovered row; the title's fade moves in to make room.
- (void)syncCloseButton {
  for (NSView* cell in self.subviews) {
    RowCloseButton* b = [cell viewWithTag:81];
    if (![b isKindOfClass:RowCloseButton.class]) continue;
    BOOL show = b.applies && self.hovered;  // Arc's own videos: the selected row shows no cross until hovered
    b.hidden = !show;
    if (show) {  // Arc: centred 18.5 pt from the pill's end (set here: autoresizing left some rows half a point off)
      NSRect bf = b.frame;
      bf.origin.x = cell.bounds.size.width - 30.5;
      if (bf.origin.x != b.frame.origin.x) b.frame = bf;
    }
    if (!b.applies) continue;
    NSButton* speaker = [cell viewWithTag:84];  // a split row's speaker sits left of the cross while it shows
    // Arc 1.177: a tab's speaker is right after its favicon and stays there; only a split row's sits at the right.
    BOOL sound = speaker && !speaker.hidden && (speaker.autoresizingMask & NSViewMinXMargin);
    if (sound) {
      NSRect sf = speaker.frame;
      sf.origin.x = show ? NSMinX(b.frame) - 22 : cell.bounds.size.width - 34;
      speaker.frame = sf;
    }
    NSTextField* label = ((NSTableCellView*)cell).textField;
    NSRect lf = label.frame;
    CGFloat right = sound ? NSMinX(speaker.frame) - 2 : show ? NSMinX(b.frame) - 2 : cell.bounds.size.width - 8;
    lf.size.width = MAX(0, right - lf.origin.x);
    if (lf.size.width != label.frame.size.width) label.frame = lf;
  }
}
- (NSColor*)fill {
  BOOL dark = IsDark(self);
  // Arc 1.177 (shots/arc/6/multi-selected-light.png): in a Shift-click selection the tab on screen keeps its white
  // pill; the other selected rows get a 10% dark tint.
  BOOL extra = self.selected && self.multi && !self.shownRow;
  if (!self.pressed && !extra && !self.targetForDropOperation && !self.dropTarget &&
      (self.selected || self.hovered))
    return SidebarRowFill(dark, self.selected, self.hovered);
  if (self.pressed)  // Arc: TabCellBackgroundPressed
    return dark ? [NSColor colorWithSRGBRed:0.98 green:0.984 blue:1 alpha:0.065]
                : [NSColor colorWithSRGBRed:0.055 green:0.059 blue:0.063 alpha:0.065];
  if (extra)
    return dark ? [NSColor colorWithSRGBRed:0.98 green:0.984 blue:1 alpha:0.10] : [NSColor colorWithWhite:0 alpha:0.10];
  if (self.selected) return dark ? [NSColor colorWithSRGBRed:0.98 green:0.984 blue:1 alpha:0.20] : [NSColor colorWithWhite:1 alpha:0.85];
  if (self.targetForDropOperation || self.dropTarget)  // V21: a folder under a dragged tab lights up
    return dark ? [NSColor colorWithSRGBRed:0.98 green:0.984 blue:1 alpha:0.15] : [NSColor colorWithSRGBRed:0.055 green:0.059 blue:0.063 alpha:0.10];
  if (self.hovered) return dark ? [NSColor colorWithSRGBRed:0.98 green:0.984 blue:1 alpha:0.12] : [NSColor colorWithWhite:1 alpha:0.50];
  return nil;
}
- (void)drawPill {
  NSColor* c = [self fill];
  if (!c) return;
  NSBezierPath* path = [NSBezierPath bezierPathWithRoundedRect:[self pillRect] xRadius:kRowRadius yRadius:kRowRadius];
  if (self.selected && !(self.multi && !self.shownRow) && !IsDark(self)) {
    [NSGraphicsContext saveGraphicsState];
    NSShadow* sh = [NSShadow new];
    sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.20];
    sh.shadowBlurRadius = 2;
    sh.shadowOffset = NSMakeSize(0, -1);
    [sh set];
    [c setFill];
    [path fill];
    [NSGraphicsContext restoreGraphicsState];
    return;
  }
  [c setFill];
  [path fill];
}
// Arc draws no system blue drop ring: the target folder's own pill lights up instead (see -fill).
- (void)drawDraggingDestinationFeedbackInRect:(NSRect)dirtyRect { [self drawPill]; }
- (void)setTargetForDropOperation:(BOOL)t {
  [super setTargetForDropOperation:t];
  self.needsDisplay = YES;
}
- (void)setDropTarget:(BOOL)t {
  _dropTarget = t;
  self.needsDisplay = YES;
}
- (BOOL)dropHighlightShown { return (self.targetForDropOperation || self.dropTarget) && [self fill] != nil; }  // tests
// The row view includes the 2 pt gap between rows; the pill itself is 36 pt, as in Arc.
- (NSRect)pillRect {
  if (self.newTabRow) {  // the bottom kRowPitch of the header row
    CGFloat inset = (kRowPitch - kRowHeight) / 2;
    return NSMakeRect(0, self.flipped ? self.bounds.size.height - kRowPitch + inset : inset, self.bounds.size.width, kRowHeight);
  }
  return NSInsetRect(self.bounds, 0, (self.bounds.size.height - kRowHeight) / 2);  // Arc 1.177: 212 pt, as the address pill
}
- (void)drawBackgroundInRect:(NSRect)r {
  if (self.separatorAbove) {  // Arc: SidebarSeparator, 15% white (dark) / black (light)
    [SidebarDividerColor(IsDark(self)) setFill];
    CGFloat y = self.newTabRow ? 10 : 0;
    CGFloat end = self.newTabRow ? [self todayLineEnd] : self.bounds.size.width - 10;
    NSRectFillUsingOperation(NSMakeRect(10, self.flipped ? y : self.bounds.size.height - 1 - y, end - 10, 1),
                             NSCompositingOperationSourceOver);
  }
  if (!self.selected) [self drawPill];
}
- (void)drawSelectionInRect:(NSRect)r { [self drawPill]; }
// Arc: while Clear (and Tidy) show, the Today line stops 11 pt before their text.
- (CGFloat)todayLineEnd {
  CGFloat end = self.bounds.size.width - 10;
  for (NSView* cell in self.subviews)
    for (NSInteger tag : {83, 85}) {
      NSButton* b = [cell viewWithTag:tag];
      if (!b || b.hidden) continue;
      NSRect f = [self convertRect:b.frame fromView:b.superview];
      CGFloat text = [b isKindOfClass:TodayTextButton.class] ? NSMaxX(f) - [(TodayTextButton*)b textWidth] : NSMinX(f);
      end = MIN(end, text - 11);
    }
  return end;
}
- (BOOL)isEmphasized { return NO; }
- (NSString*)styleDescription {  // tests
  NSColor* c = [[self fill] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
  return [NSString stringWithFormat:@"h=%.0f r=%.0f sel=%d hover=%d pressed=%d sep=%d multi=%d shown=%d lum=%.2f alpha=%.2f",
                                    [self pillRect].size.height, kRowRadius, self.selected, self.hovered, self.pressed,
                                    self.separatorAbove, self.multi, self.shownRow, c ? c.redComponent : -1, c ? c.alphaComponent : 0];
}
@end

// Arc's sidebar never shows a scrollbar track, even with a mouse attached or "Show scroll bars: Always": the
// scroller is always the thin overlay kind and only appears while you scroll a list that doesn't fit.
@interface SidebarScroller : NSScroller
@end
@implementation SidebarScroller
+ (BOOL)isCompatibleWithOverlayScrollers { return YES; }
@end
@interface SidebarScrollView : NSScrollView
@end
@implementation SidebarScrollView
- (void)setScrollerStyle:(NSScrollerStyle)style { [super setScrollerStyle:NSScrollerStyleOverlay]; }
@end

// Arc doesn't indent top-level tabs under the Pinned/Today headers; only folder contents are indented.
// Visual parity V65: a new tab's row grows in from nothing, a closed one shrinks away while the rows below slide up,
// and an archived one flies toward the Library button. Done here, around every reload, so each path gets it.
// Arc's drop indicator in the sidebar list (arc-parity 6, shots/arc/6): a 2 pt line with a 7 pt ring at its left
// end, light lavender in light mode and near white in dark mode. Never takes clicks.
// Arc's "Create a Space" panel in the sidebar (arc-parity 4): laid out top-down.
@interface NewSpacePanelView : NSView
@end
@implementation NewSpacePanelView
- (BOOL)isFlipped { return YES; }
@end

@interface SidebarDropLineView : NSView
@end
@implementation SidebarDropLineView
- (BOOL)isFlipped { return YES; }
- (NSView*)hitTest:(NSPoint)p { return nil; }
+ (NSColor*)colorForDark:(BOOL)dark {
  return dark ? [NSColor colorWithSRGBRed:235 / 255.0 green:236 / 255.0 blue:252 / 255.0 alpha:1]
              : [NSColor colorWithSRGBRed:202 / 255.0 green:204 / 255.0 blue:246 / 255.0 alpha:1];
}
- (void)drawRect:(NSRect)dirty {
  [[SidebarDropLineView colorForDark:IsDark(self)] set];
  NSRect b = self.bounds;
  NSRectFill(NSMakeRect(0, NSMidY(b) - 1, NSWidth(b), 2));
  NSBezierPath* ring = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(0.75, NSMidY(b) - 2.75, 5.5, 5.5)];
  ring.lineWidth = 1.5;
  [ring stroke];
}
@end

@interface SidebarOutlineView : NSOutlineView
@property(nonatomic, copy) BOOL (^animationsAllowed)(void);
@property(nonatomic, copy) NSPoint (^libraryPoint)(void);  // the Library button, in this view's coordinates
@property(nonatomic) BOOL nextRemovalToLibrary;           // set just before an archive reload
@property(nonatomic, readonly) NSString* lastRowMotion;    // tests: "grow=N slideUp=N ghosts=N library=0|1"
- (BOOL)isGrowing:(id)item;
- (NSUInteger)flyItemsToLibrary:(NSArray*)items;
@property(nonatomic, readonly) SidebarDropLineView* dropLine;  // shown while a list drag is over a spot
- (void)showDropLineAtY:(CGFloat)y from:(CGFloat)x0 to:(CGFloat)x1;
- (void)showDropOnRow:(NSInteger)row;  // a folder row lights up; no line
- (void)hideDropFeedback;
- (NSInteger)dropOnRow;  // tests: the row lit as the drop target (-1: none)
@end
@implementation SidebarOutlineView {
  NSHashTable* _growing;
  SidebarDropLineView* _dropLine;
  NSInteger _dropOnRow;
  NSString* _lastRowMotion;
  BOOL _rowsFlown;
}
- (NSString*)lastRowMotion { return _lastRowMotion ?: @""; }
- (SidebarDropLineView*)dropLine { return _dropLine; }
- (NSInteger)dropOnRow { return _dropOnRow; }
- (void)showDropLineAtY:(CGFloat)y from:(CGFloat)x0 to:(CGFloat)x1 {
  [self showDropOnRow:-1];
  if (!_dropLine) _dropLine = [[SidebarDropLineView alloc] initWithFrame:NSZeroRect];
  if (_dropLine.superview != self) [self addSubview:_dropLine positioned:NSWindowAbove relativeTo:nil];
  NSRect f = NSMakeRect(x0, y - 3.5, MAX(0, x1 - x0), 7);
  if (!NSEqualRects(f, _dropLine.frame)) _dropLine.frame = f;
  _dropLine.hidden = NO;
  _dropLine.needsDisplay = YES;
}
- (void)showDropOnRow:(NSInteger)row {
  if (row >= 0) _dropLine.hidden = YES;
  [self enumerateAvailableRowViewsUsingBlock:^(NSTableRowView* rv, NSInteger r) {
    if ([rv isKindOfClass:SidebarRowView.class] && ((SidebarRowView*)rv).dropTarget && r != row)
      ((SidebarRowView*)rv).dropTarget = NO;
  }];
  NSTableRowView* target = row >= 0 && row < self.numberOfRows ? [self rowViewAtRow:row makeIfNecessary:YES] : nil;
  if ([target isKindOfClass:SidebarRowView.class]) ((SidebarRowView*)target).dropTarget = YES;
  _dropOnRow = row;
}
- (void)hideDropFeedback {
  _dropLine.hidden = YES;
  [self showDropOnRow:-1];
}
// The list draws its own drop feedback (feedback style None), so it clears it itself.
- (void)draggingExited:(id<NSDraggingInfo>)info {
  [super draggingExited:info];
  [self hideDropFeedback];
}
- (void)draggingEnded:(id<NSDraggingInfo>)info {
  [super draggingEnded:info];
  [self hideDropFeedback];
}
- (void)concludeDragOperation:(id<NSDraggingInfo>)info {
  [super concludeDragOperation:info];
  [self hideDropFeedback];
}
- (BOOL)isGrowing:(id)item { return [_growing containsObject:item]; }

// Every item the data source holds now (expanded or not), to tell which rows a reload is about to drop.
- (NSHashTable*)modelItems {
  NSHashTable* out = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];
  NSMutableArray* stack = [NSMutableArray arrayWithObject:NSNull.null];
  while (stack.count) {
    id parent = stack.lastObject;
    [stack removeLastObject];
    id p = parent == NSNull.null ? nil : parent;
    NSInteger n = [self.dataSource outlineView:self numberOfChildrenOfItem:p];
    for (NSInteger i = 0; i < n; ++i) {
      id c = [self.dataSource outlineView:self child:i ofItem:p];
      if (!c) continue;
      [out addObject:c];
      [stack addObject:c];
    }
  }
  return out;
}
// A picture of the row as drawn now, left where the row was: it squashes away, or flies to the Library button.
- (BOOL)ghostRow:(NSInteger)row toLibrary:(BOOL)toLibrary {
  NSView* rv = [self rowViewAtRow:row makeIfNecessary:NO];
  NSRect r = [self rectOfRow:row];
  if (!rv || NSIsEmptyRect(r)) return NO;
  NSBitmapImageRep* rep = [rv bitmapImageRepForCachingDisplayInRect:rv.bounds];
  if (!rep) return NO;
  [rv cacheDisplayInRect:rv.bounds toBitmapImageRep:rep];
  self.wantsLayer = YES;
  CALayer* ghost = [CALayer layer];
  ghost.frame = r;
  ghost.contents = (__bridge id)rep.CGImage;
  ghost.contentsGravity = kCAGravityResize;
  ghost.zPosition = 5;
  [self.layer addSublayer:ghost];
  CAAnimationGroup* g = [CAAnimationGroup animation];
  CABasicAnimation* fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
  fade.fromValue = @1;
  fade.toValue = @0;
  if (toLibrary && self.libraryPoint) {
    CABasicAnimation* move = [CABasicAnimation animationWithKeyPath:@"position"];
    move.fromValue = [NSValue valueWithPoint:NSMakePoint(NSMidX(r), NSMidY(r))];
    move.toValue = [NSValue valueWithPoint:self.libraryPoint()];
    CABasicAnimation* shrink = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    shrink.fromValue = @1;
    shrink.toValue = @0.2;
    g.animations = @[ move, shrink, fade ];
    g.duration = 0.42;
    g.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
  } else {
    CABasicAnimation* squash = [CABasicAnimation animationWithKeyPath:@"transform.scale.y"];
    squash.fromValue = @1;
    squash.toValue = @0.01;
    g.animations = @[ squash, fade ];
    g.duration = 0.2;
    g.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
  }
  g.removedOnCompletion = NO;
  g.fillMode = kCAFillModeForwards;
  [CATransaction begin];
  [CATransaction setCompletionBlock:^{ [ghost removeFromSuperlayer]; }];
  [ghost addAnimation:g forKey:@"rowGone"];
  [CATransaction commit];
  return YES;
}
- (BOOL)rowAnimationsOn {
  return self.window && !self.isHiddenOrHasHiddenAncestor && self.animationsAllowed && self.animationsAllowed() &&
         !NotArcReduceMotion() && self.numberOfRows > 0;
}
// Clear and auto-archive: the rows fly to the Library button before they go (call before changing the model).
- (NSUInteger)flyItemsToLibrary:(NSArray*)items {
  if (![self rowAnimationsOn]) return 0;
  NSUInteger n = 0;
  for (id it in items) {
    NSInteger r = [self rowForItem:it];
    if (r >= 0 && n < 16 && [self ghostRow:r toLibrary:YES]) n++;
  }
  _lastRowMotion = [NSString stringWithFormat:@"grow=0 slideUp=0 ghosts=%lu library=%d", (unsigned long)n, n > 0];
  _rowsFlown = n > 0;
  return n;
}
- (void)reloadData {
  [self animatedReload:^{ [super reloadData]; }];
}
- (void)reloadItem:(id)item reloadChildren:(BOOL)reloadChildren {
  if (!reloadChildren) return [super reloadItem:item reloadChildren:NO];
  [self animatedReload:^{ [super reloadItem:item reloadChildren:YES]; }];
}
- (void)animatedReload:(void (^)(void))reload {
  BOOL animate = [self rowAnimationsOn];
  BOOL toLibrary = self.nextRemovalToLibrary;
  self.nextRemovalToLibrary = NO;
  BOOL flown = _rowsFlown;  // Clear / auto-archive already sent pictures of these rows to the Library
  _rowsFlown = NO;
  if (!animate) {
    _lastRowMotion = @"none";
    return reload();
  }
  NSMutableArray* oldItems = [NSMutableArray array];
  NSMutableArray<NSNumber*>* oldY = [NSMutableArray array];
  NSHashTable* model = [self modelItems];
  NSMutableArray<NSNumber*>* goneRows = [NSMutableArray array];
  for (NSInteger r = 0; r < self.numberOfRows; ++r) {
    id item = [self itemAtRow:r];
    if (!item) continue;
    [oldItems addObject:item];
    [oldY addObject:@(NSMinY([self rectOfRow:r]))];
    if (![model containsObject:item]) [goneRows addObject:@(r)];
  }
  NSUInteger ghosts = 0;
  if (goneRows.count && goneRows.count <= 3 && !flown)
    for (NSNumber* r in goneRows) ghosts += [self ghostRow:r.integerValue toLibrary:toLibrary];
  reload();
  NSHashTable* oldSet = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];
  for (id it in oldItems) [oldSet addObject:it];
  NSMutableIndexSet* added = [NSMutableIndexSet indexSet];
  for (NSInteger r = 0; r < self.numberOfRows; ++r)
    if (![oldSet containsObject:[self itemAtRow:r]]) [added addIndex:(NSUInteger)r];
  if (added.count + goneRows.count == 0 || added.count > 3 || goneRows.count > 3 || flown) return;  // nothing, or a new list
  // Rows under a closed row slide up from where they were.
  NSUInteger slid = 0;
  if (goneRows.count)
    for (NSUInteger i = 0; i < oldItems.count; ++i) {
      NSInteger r = [self rowForItem:oldItems[i]];
      if (r < 0) continue;
      CGFloat d = oldY[i].doubleValue - NSMinY([self rectOfRow:r]);
      if (fabs(d) < 0.5) continue;
      NSView* rv = [self rowViewAtRow:r makeIfNecessary:YES];
      rv.wantsLayer = YES;
      CABasicAnimation* a = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
      a.fromValue = @(d);
      a.toValue = @0;
      a.duration = 0.2;
      a.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
      [rv.layer addAnimation:a forKey:@"rowSlide"];
      slid++;
    }
  // New rows start flat and grow to full height; the rows under them move down with them.
  if (added.count) {
    if (!_growing) _growing = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];
    [added enumerateIndexesUsingBlock:^(NSUInteger r, BOOL*) { [self->_growing addObject:[self itemAtRow:(NSInteger)r]]; }];
    [self noteHeightOfRowsWithIndexesChanged:added];
    [_growing removeAllObjects];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
      ctx.duration = 0.22;
      ctx.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
      [self noteHeightOfRowsWithIndexesChanged:added];
    }];
  }
  _lastRowMotion = [NSString stringWithFormat:@"grow=%lu slideUp=%lu ghosts=%lu library=%d", (unsigned long)added.count,
                                              (unsigned long)slid, (unsigned long)ghosts, toLibrary && ghosts > 0];
}
// Rows are exactly as wide as the visible sidebar (no hidden scroller gutter), so the pill's right corners show.
- (void)setFrameSize:(NSSize)size {
  NSClipView* clip = (NSClipView*)self.superview;
  if ([clip isKindOfClass:NSClipView.class] && clip.bounds.size.width > 0) size.width = clip.bounds.size.width;
  [super setFrameSize:size];
}
// Arc has no disclosure triangles: folders show their own chevron and toggle on click.
- (NSRect)frameOfOutlineCellAtRow:(NSInteger)row { return NSZeroRect; }
- (void)mouseDown:(NSEvent*)e {
  NSInteger row = [self rowAtPoint:[self convertPoint:e.locationInWindow fromView:nil]];
  SidebarRowView* rv = row >= 0 ? (SidebarRowView*)[self rowViewAtRow:row makeIfNecessary:NO] : nil;
  if (![rv isKindOfClass:SidebarRowView.class]) rv = nil;
  rv.pressed = YES;
  rv.needsDisplay = YES;
  [super mouseDown:e];  // tracks until mouse up
  rv.pressed = NO;
  rv.needsDisplay = YES;
}
- (NSRect)frameOfCellAtColumn:(NSInteger)column row:(NSInteger)row {
  NSRect f = [super frameOfCellAtColumn:column row:row];
  NSRect rr = [self rectOfRow:row];
  CGFloat x = NSMinX(rr) + MAX(0, [self levelForRow:row] - 1) * self.indentationPerLevel;
  f.size.width = NSMaxX(rr) - x;
  f.origin.x = x;
  return f;
}
@end


// The window backdrop's Space tint; tells the window when light/dark changes so the default theme can follow.
@interface ThemeBackdropView : NSView
@property(nonatomic, copy) void (^appearanceChanged)(void);
@end
@implementation ThemeBackdropView
- (void)viewDidChangeEffectiveAppearance {
  [super viewDidChangeEffectiveAppearance];
  if (self.appearanceChanged) self.appearanceChanged();
}
@end

// Arc's Space title row: just the name; the "..." button appears on hover; right-click opens the Space menu.
// Arc's Space icon picker (shots/arc/4/icon-picker-*): a popover under the Space's icon with "Emoji" and "Icon" (the
// chosen one a blue capsule) and a trash button that removes the icon, over a 6-column grid of 31 pt cells. Arc's Icon
// glyphs are its own; these are the closest SF Symbols, in Arc's order. Picking sets the icon at once.
static NSImage* EmojiImage(NSString* emoji, CGFloat size);
NSArray<NSString*>* ArcSpaceIconSymbols(void) {
  static NSArray<NSString*>* list;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    NSMutableArray* ok = [NSMutableArray array];
    for (NSString* n in @[
           @"heart.fill", @"flag.fill", @"bolt.fill", @"triangle.fill", @"asterisk", @"bell.fill",
           @"square.grid.2x2.fill", @"circle.grid.3x3.fill", @"square.stack.3d.up.fill", @"cylinder.split.1x2.fill",
           @"tray.fill", @"square.on.square.fill", @"calendar", @"envelope.fill", @"checkmark.square.fill", @"doc.fill",
           @"book.fill", @"bubble.left.fill", @"wrench.and.screwdriver.fill", @"square.fill", @"oval.portrait.fill",
           @"circle.fill", @"moon.fill", @"sun.max.fill", @"cloud.fill", @"pawprint.fill", @"basket.fill", @"gift.fill",
           @"bed.double.fill", @"fork.knife", @"music.note", @"paintpalette.fill", @"video.fill", @"bandage.fill",
           @"chevron.left.forwardslash.chevron.right", @"basketball.fill", @"ladybug.fill", @"leaf.fill",
           @"gamecontroller.fill", @"printer.fill", @"hand.thumbsup.fill", @"tram.fill", @"globe.americas.fill",
           @"star.fill", @"house.fill", @"briefcase.fill", @"cart.fill", @"graduationcap.fill", @"airplane",
           @"car.fill", @"camera.fill", @"figure.run", @"dumbbell.fill", @"lightbulb.fill"
         ])
      if ([NSImage imageWithSystemSymbolName:n accessibilityDescription:nil]) [ok addObject:n];
    list = ok;
  });
  return list;
}
static NSArray<NSString*>* ArcSpaceIconEmoji(void) {
  return [@"😀 😃 😄 😁 😆 😅 😂 🤣 😊 😇 🙂 😉 😍 🥰 😘 😋 😎 🤓 🧐 🤩 🥳 😏 😴 🤯 🤠 🥸 😈 👻 💀 👽 🤖 🎃 "
          @"👋 👍 👏 🙌 💪 🧠 👀 ❤️ 🧡 💛 💚 💙 💜 🖤 🤍 💯 ✨ 🔥 ⭐️ 🌈 ☀️ 🌙 ☁️ ⚡️ ❄️ 🌊 "
          @"🐶 🐱 🐭 🐰 🦊 🐻 🐼 🐨 🐯 🦁 🐮 🐷 🐸 🐵 🐔 🐧 🐦 🦉 🦋 🐝 🐢 🐙 🐠 🐬 🐳 🌵 🌲 🌴 🌱 🍀 🌸 🌻 🍄 "
          @"🍎 🍊 🍋 🍉 🍇 🍓 🍒 🥑 🥕 🌽 🍞 🧀 🍕 🍔 🌮 🍜 🍣 🍩 🍪 🎂 ☕️ 🍵 🍺 🍷 "
          @"⚽️ 🏀 🏈 ⚾️ 🎾 🏐 🏓 🎯 🎮 🎲 🧩 🎨 🎬 🎤 🎧 🎸 🎹 🏆 🥇 "
          @"🚀 ✈️ 🚗 🚲 ⛵️ 🏠 🏢 🏝 ⛰ 🗺 🧭 "
          @"💻 🖥 📱 ⌨️ 📷 💡 📚 📖 ✏️ 📝 📌 📎 🔒 🔑 🛠 🔧 🧪 🔬 💊 💰 💳 🛒 🎁 📦 📅 📈 💼 "
          @"✅ ❌ ❓ ❗️ 💬 🔔 🎵 ♻️ 🏁 🚩" componentsSeparatedByString:@" "];
}

@interface SpaceIconGridView : NSView  // flipped: rows from the top
@end
@implementation SpaceIconGridView
- (BOOL)isFlipped { return YES; }
@end

@interface SpaceIconPicker : NSViewController
@property(nonatomic, weak) MainWindowController* owner;
@property(nonatomic, strong) ArcSpace* space;
@property(nonatomic) BOOL emojiTab;
@property(nonatomic, strong) NSButton* emojiButton;
@property(nonatomic, strong) NSButton* iconButton;
@property(nonatomic, strong) NSButton* trashButton;
@property(nonatomic, strong) NSScrollView* scroll;
@property(nonatomic, strong) NSArray<NSButton*>* cells;
- (void)showTab:(BOOL)emoji;
@end
@implementation SpaceIconPicker
static const CGFloat kIconPickerW = 204, kIconPickerH = 268, kIconCell = 31, kIconPad = 9;
- (void)loadView {
  NSView* v = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, kIconPickerW, kIconPickerH)];
  CGFloat top = kIconPickerH - 8 - 26;
  self.emojiButton = [self tabButton:@"Emoji" x:kIconPad y:top action:@selector(emojiTabClicked:)];
  self.iconButton = [self tabButton:@"Icon" x:NSMaxX(self.emojiButton.frame) + 4 y:top action:@selector(iconTabClicked:)];
  NSButton* trash = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"trash" accessibilityDescription:@"Remove Icon"]
                                       target:self action:@selector(trashClicked:)];
  trash.bordered = NO;
  trash.toolTip = @"Remove Icon";
  trash.contentTintColor = NSColor.labelColor;
  trash.frame = NSMakeRect(NSMaxX(self.iconButton.frame) + 6, top, 26, 26);
  self.trashButton = trash;
  for (NSView* b in @[ self.emojiButton, self.iconButton, trash ]) [v addSubview:b];
  NSScrollView* sc = [[NSScrollView alloc] initWithFrame:NSMakeRect(kIconPad - 2, 6, kIconPickerW - 2 * kIconPad + 4, top - 12)];
  sc.drawsBackground = NO;
  sc.hasVerticalScroller = YES;
  sc.autohidesScrollers = YES;
  sc.scrollerStyle = NSScrollerStyleOverlay;
  self.scroll = sc;
  [v addSubview:sc];
  self.view = v;
  [self showTab:self.emojiTab];
}
- (NSButton*)tabButton:(NSString*)title x:(CGFloat)x y:(CGFloat)y action:(SEL)action {
  NSButton* b = [NSButton buttonWithTitle:title target:self action:action];
  b.bordered = NO;
  b.wantsLayer = YES;
  b.layer.cornerRadius = 8;
  b.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
  CGFloat w = ceil([title sizeWithAttributes:@{NSFontAttributeName : b.font}].width) + 24;
  b.frame = NSMakeRect(x, y, w, 26);
  return b;
}
- (void)styleTab:(NSButton*)b on:(BOOL)on {
  // Arc: the chosen tab a blue capsule, the other on a faint grey one.
  BOOL dark = [b.effectiveAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] ==
              NSAppearanceNameDarkAqua;
  b.layer.backgroundColor = on ? NSColor.controlAccentColor.CGColor : [NSColor colorWithWhite:dark ? 1 : 0 alpha:dark ? 0.10 : 0.05].CGColor;
  b.attributedTitle = [[NSAttributedString alloc]
      initWithString:b.title
          attributes:@{
            NSFontAttributeName : [NSFont systemFontOfSize:12 weight:NSFontWeightMedium],
            NSForegroundColorAttributeName : on ? NSColor.whiteColor : NSColor.labelColor
          }];
}
- (void)showTab:(BOOL)emoji {
  self.emojiTab = emoji;
  [self styleTab:self.emojiButton on:emoji];
  [self styleTab:self.iconButton on:!emoji];
  NSArray<NSString*>* items = emoji ? ArcSpaceIconEmoji() : ArcSpaceIconSymbols();
  NSUInteger cols = 6, rows = (items.count + cols - 1) / cols;
  CGFloat W = NSWidth(self.scroll.frame) - 4;
  CGFloat gap = (W - cols * kIconCell) / (cols - 1);
  SpaceIconGridView* grid = [[SpaceIconGridView alloc] initWithFrame:NSMakeRect(0, 0, W, rows * (kIconCell + 1))];
  NSMutableArray* cells = [NSMutableArray array];
  for (NSUInteger i = 0; i < items.count; ++i) {
    NSButton* b;
    if (emoji) {
      b = [NSButton buttonWithTitle:items[i] target:self action:@selector(cellClicked:)];
      b.font = [NSFont systemFontOfSize:17];
    } else {
      NSImageSymbolConfiguration* cfg = [NSImageSymbolConfiguration configurationWithPointSize:12 weight:NSFontWeightMedium];
      NSImage* img = [[NSImage imageWithSystemSymbolName:items[i] accessibilityDescription:items[i]] imageWithSymbolConfiguration:cfg];
      b = [NSButton buttonWithImage:img target:self action:@selector(cellClicked:)];
      b.contentTintColor = NSColor.secondaryLabelColor;
      b.imagePosition = NSImageOnly;
    }
    b.bordered = NO;
    b.identifier = items[i];
    b.toolTip = emoji ? nil : items[i];
    b.frame = NSMakeRect(round((i % cols) * (kIconCell + gap)), (i / cols) * (kIconCell + 1), kIconCell, kIconCell);
    [grid addSubview:b];
    [cells addObject:b];
  }
  self.cells = cells;
  self.scroll.documentView = grid;
}
- (void)emojiTabClicked:(id)sender { [self showTab:YES]; }
- (void)iconTabClicked:(id)sender { [self showTab:NO]; }
- (void)cellClicked:(NSButton*)b {
  if (self.emojiTab)
    [self.owner setIcon:b.identifier forSpace:self.space];
  else
    [self.owner setIconSymbol:b.identifier forSpace:self.space];
}
- (void)trashClicked:(id)sender {
  [self.owner setIcon:nil forSpace:self.space];
  [self.owner setIconSymbol:nil forSpace:self.space];
}
@end

// The Space title while it's being renamed in place (Arc): Return or clicking away keeps the name, Escape puts the
// old one back.
@interface SpaceTitleEditor : NSObject <NSTextFieldDelegate>
@property(nonatomic, copy) void (^finish)(NSString* name);  // nil: cancelled
@property(nonatomic) BOOL cancelled;
@end
@implementation SpaceTitleEditor
- (BOOL)control:(NSControl*)c textView:(NSTextView*)tv doCommandBySelector:(SEL)cmd {
  if (cmd != @selector(cancelOperation:)) return NO;
  self.cancelled = YES;
  [c.window makeFirstResponder:nil];
  return YES;
}
- (void)controlTextDidEndEditing:(NSNotification*)note {
  NSTextField* f = note.object;
  void (^done)(NSString*) = self.finish;
  self.finish = nil;
  if (done) done(self.cancelled ? nil : f.stringValue);
}
@end

// Arc 1.177's Space title row, measured (SELFTEST-SPACETITLE): the name's text from 7.5 pt in alone, 36.3 beside the
// icon or chevron (the label's frame is 2 pt left of its text); the chevron and "..." black / white 57%.
static const CGFloat kSpaceTitleRestX = 7.5 - 2, kSpaceTitleBesideX = 36.3 - 2;
static NSColor* SpaceTitleGlyphColor(void) {
  return [NSColor colorWithName:nil dynamicProvider:^NSColor*(NSAppearance* ap) {
    BOOL dark = [ap bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] == NSAppearanceNameDarkAqua;
    return [NSColor colorWithWhite:dark ? 1 : 0 alpha:0.57];
  }];
}
// Arc's Space title row (shots/arc/4/space-header-hover-*): at rest only the name, at the row's start; on hover the
// row tints (rounded 8), a chevron fades in at its start, the name slides right past it and "…" shows at the end.
@interface SpaceHeaderView : NSView
@property(nonatomic, weak) NSView* reveal;
@property(nonatomic, weak) NSButton* chevron;
@property(nonatomic, weak) NSImageView* icon;  // the Space's icon, in the chevron's place until hovered (Arc 1.177)
@property(nonatomic, weak) NSView* title;
@property(nonatomic, readonly) CALayer* tintLayer;
@property(nonatomic) CGFloat restX, hoverX;
@property(nonatomic) BOOL hoverOn;  // the hover look is on (the chevron's alpha lags it while it fades)
@property(nonatomic, copy) NSMenu* (^menuProvider)(void);
@end
@implementation SpaceHeaderView
- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  for (NSTrackingArea* t in self.trackingAreas) [self removeTrackingArea:t];
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                     options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways |
                                                             NSTrackingInVisibleRect
                                                       owner:self userInfo:nil]];
}
- (CALayer*)tintLayer {
  if (!self.layer) self.wantsLayer = YES;
  CALayer* t = self.layer.sublayers.firstObject;
  if (![t.name isEqual:@"spaceHeaderTint"]) {
    t = [CALayer layer];
    t.name = @"spaceHeaderTint";
    t.cornerRadius = 8;
    t.opacity = 0;
    [self.layer insertSublayer:t atIndex:0];
  }
  return t;
}
- (void)layout {
  [super layout];
  self.tintLayer.frame = self.bounds;  // Arc: the hover pill is the whole 212 x 36 row
}
- (void)updateLayer {
  BOOL dark = [self.effectiveAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] ==
              NSAppearanceNameDarkAqua;
  self.tintLayer.backgroundColor = [NSColor colorWithWhite:dark ? 1 : 0 alpha:dark ? 0.10 : 0.05].CGColor;
}
- (BOOL)wantsUpdateLayer { return YES; }
- (void)viewDidChangeEffectiveAppearance { self.needsDisplay = YES; }
- (void)setHovered:(BOOL)on {
  if (self.window && [self.window.firstResponder isKindOfClass:NSTextView.class] &&
      [(NSView*)self.window.firstResponder isDescendantOf:self])
    on = NO;  // renaming in place: Arc's own tint and Done, no hover look
  self.hoverOn = on;
  [self updateLayer];
  [CATransaction begin];
  [CATransaction setAnimationDuration:NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion ? 0 : 0.15];
  self.tintLayer.opacity = on ? 1 : 0;
  [CATransaction commit];
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* c) {
    c.duration = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion ? 0 : 0.15;
    self.reveal.animator.alphaValue = on ? 1 : 0;
    self.chevron.animator.alphaValue = on ? 1 : 0;
    self.icon.animator.alphaValue = on ? 0 : 1;
    if (self.title) {
      NSRect f = self.title.frame;
      CGFloat right = NSMaxX(f);
      f.origin.x = on ? self.hoverX : self.restX;
      f.size.width = right - f.origin.x;
      self.title.animator.frame = f;
    }
  }];
}
- (void)mouseEntered:(NSEvent*)e { [self setHovered:YES]; }
- (void)mouseExited:(NSEvent*)e { [self setHovered:NO]; }
- (NSMenu*)menuForEvent:(NSEvent*)e { return self.menuProvider ? self.menuProvider() : nil; }
@end

// Arc: "Drag a tab from your sidebar into the middle of the screen to create a Split View" (#37). The page card takes
// sidebar drags; the side nearest the pointer is where the new pane goes, shown by a tinted half while dragging.
// Arc's window buttons are macOS's own, always in their red, yellow and green with the shading and coloured rims
// (Omar, Nov 12; V73). macOS draws them grey whenever their window lacks key appearance: when another app is in front,
// and in NotArc also whenever a Chrome-style page (its own child window) has key focus, i.e. while you use the page.
// The buttons ask the window's (private) -hasKeyAppearance; claiming it keeps the system buttons themselves in colour in
// active and inactive windows alike. NotArc's own views don't follow it (the sidebar dims through applyWindowActive).
// The sidebar's top line (window buttons, toggle, back/forward/reload) is Arc's WindowDraggableView: its empty parts
// take a double-click as the window's title bar does (see -performTitleBarDoubleClick).
@interface SidebarTopStripView : NSView
@property(nonatomic, weak) id target;
@property(nonatomic) SEL doubleClickAction;
@end
@implementation SidebarTopStripView
- (void)mouseDown:(NSEvent*)e {
  if (e.clickCount == 2 && self.target && self.doubleClickAction) {
    [NSApp sendAction:self.doubleClickAction to:self.target from:self];
    return;
  }
  [super mouseDown:e];
}
@end

@interface NotArcBrowserWindow : NSWindow
@property(nonatomic) BOOL countsWindowDrags;  // tests: count window drags instead of running them
@property(nonatomic) NSInteger windowDrags;
@end
// The close, minimise and zoom buttons shown in the floating sidebar's own window (Chrome-style pages): AppKit's
// standard buttons, acting on the browser window. As a group they show their glyphs together under the pointer.
// The floating sidebar's and the edge strip's windows: placed exactly over the browser window, even where their shadow
// room reaches under the menu bar or off the screen (AppKit would push them down, off their buttons; seen on CI).
@interface UnconstrainedPanel : NSPanel
@end
@implementation UnconstrainedPanel
- (NSRect)constrainFrameRect:(NSRect)frameRect toScreen:(NSScreen*)screen {
  return frameRect;
}
@end

// Arc 1.177's sidebar hover card (shots/arc/3/tab-hover-card-*): measured fills #E9EAFF (light) and #090C4F (dark),
// title #090C4F / #DAD9FE, the hint #989AC0 / #5F6296; 9 pt above and below the two lines, 10 pt at the sides.
static const NSTimeInterval kHoverCardDelay = 0.8;  // Arc: the card is up within a second of resting on a row
@interface HoverTipView : NSView
@property(nonatomic, copy) NSString* title;
@property(nonatomic, copy) NSString* subtitle;
- (NSSize)fittingSizeForTip;
- (NSColor*)fillForAppearance:(NSAppearance*)a;
@end
@implementation HoverTipView
+ (NSFont*)titleFont { return [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold]; }
+ (NSFont*)hintFont { return [NSFont systemFontOfSize:11]; }
- (BOOL)darkFor:(NSAppearance*)a {
  return [a bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] == NSAppearanceNameDarkAqua;
}
- (NSColor*)fillForAppearance:(NSAppearance*)a {
  return [self darkFor:a] ? [NSColor colorWithSRGBRed:9 / 255.0 green:12 / 255.0 blue:79 / 255.0 alpha:1]
                          : [NSColor colorWithSRGBRed:233 / 255.0 green:234 / 255.0 blue:1 alpha:1];
}
- (NSDictionary*)attrs:(BOOL)title dark:(BOOL)dark {
  NSColor* c = title ? (dark ? [NSColor colorWithSRGBRed:0xda / 255.0 green:0xd9 / 255.0 blue:0xfe / 255.0 alpha:1]
                             : [NSColor colorWithSRGBRed:9 / 255.0 green:12 / 255.0 blue:79 / 255.0 alpha:1])
                     : (dark ? [NSColor colorWithSRGBRed:95 / 255.0 green:98 / 255.0 blue:150 / 255.0 alpha:1]
                             : [NSColor colorWithSRGBRed:152 / 255.0 green:154 / 255.0 blue:192 / 255.0 alpha:1]);
  return @{ NSFontAttributeName : title ? HoverTipView.titleFont : HoverTipView.hintFont, NSForegroundColorAttributeName : c };
}
- (NSSize)fittingSizeForTip {
  NSSize t = [self.title ?: @"" sizeWithAttributes:[self attrs:YES dark:NO]];
  NSSize h = [self.subtitle ?: @"" sizeWithAttributes:[self attrs:NO dark:NO]];
  return NSMakeSize(ceil(MIN(420, MAX(t.width, h.width) + 20)), 42);
}
- (void)drawRect:(NSRect)dirty {
  BOOL dark = [self darkFor:self.effectiveAppearance];
  NSRect b = self.bounds;
  NSBezierPath* card = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 0.5, 0.5) xRadius:8 yRadius:8];
  [[self fillForAppearance:self.effectiveAppearance] setFill];
  [card fill];
  [[NSColor colorWithWhite:dark ? 1 : 0 alpha:dark ? 0.12 : 0.10] setStroke];
  card.lineWidth = 1;
  [card stroke];
  NSMutableParagraphStyle* ps = [NSMutableParagraphStyle new];
  ps.lineBreakMode = NSLineBreakByTruncatingTail;
  NSMutableDictionary* ta = [[self attrs:YES dark:dark] mutableCopy];
  ta[NSParagraphStyleAttributeName] = ps;
  NSMutableDictionary* ha = [[self attrs:NO dark:dark] mutableCopy];
  ha[NSParagraphStyleAttributeName] = ps;
  [self.title ?: @"" drawInRect:NSMakeRect(10, NSHeight(b) - 7 - 16, NSWidth(b) - 20, 16) withAttributes:ta];
  [self.subtitle ?: @"" drawInRect:NSMakeRect(10, 6, NSWidth(b) - 20, 15) withAttributes:ha];
}
@end


@interface PeekWindowButtons : NSView
@property(nonatomic) BOOL pointerInside;
@end
@implementation PeekWindowButtons
- (void)updateTrackingAreas {
  for (NSTrackingArea* a in self.trackingAreas) [self removeTrackingArea:a];
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                     options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect
                                                       owner:self
                                                    userInfo:nil]];
  [super updateTrackingAreas];
}
- (void)setPointerInside:(BOOL)inside {
  _pointerInside = inside;
  for (NSView* b in self.subviews) b.needsDisplay = YES;
}
- (void)mouseEntered:(NSEvent*)e { self.pointerInside = YES; }
- (void)mouseExited:(NSEvent*)e { self.pointerInside = NO; }
- (BOOL)_mouseInGroup:(NSButton*)b { return _pointerInside; }  // AppKit asks the buttons' superview
@end

@implementation NotArcBrowserWindow
- (BOOL)hasKeyAppearance { return YES; }
// AppKit's NSWindow answers -toggleSidebar: itself (for a split view sidebar NotArc doesn't have) and greys it out, and it
// sits before the controller in the responder chain: View > Show/Hide Sidebar and Cmd-S did nothing (test Mac, Dec 17).
// NotArc's sidebar is the controller's.
- (IBAction)toggleSidebar:(id)sender {
  if ([self.delegate isKindOfClass:MainWindowController.class]) [(MainWindowController*)self.delegate toggleSidebar:sender];
}
- (BOOL)validateMenuItem:(NSMenuItem*)mi {
  if (mi.action == @selector(toggleSidebar:) && [self.delegate isKindOfClass:MainWindowController.class])
    return [(MainWindowController*)self.delegate validateMenuItem:mi];
  return [super validateMenuItem:mi];
}
// Window drags, as in Arc: a press on the window's own chrome moves it, wherever that is (AppKit alone only moves a
// window from its title bar strip), and a press on the page never does (AppKit moved it from the page's top 20 pt).
- (void)sendEvent:(NSEvent*)e {
  MainWindowController* owner = [self.delegate isKindOfClass:MainWindowController.class] ? (MainWindowController*)self.delegate : nil;
  if (e.type == NSEventTypeLeftMouseDown && owner) {
    NSPoint p = e.locationInWindow;
    if (e.clickCount == 1 && [owner windowDragsFromPoint:p]) {
      [self performWindowDragWithEvent:e];
      return;
    }
    if ([owner pressIsOnPage:p] && self.movable) {
      self.movable = NO;  // the title bar strip over the page's top: the press is the page's, not a window drag
      [super sendEvent:e];
      self.movable = YES;
      return;
    }
  }
  [super sendEvent:e];
}
- (void)performWindowDragWithEvent:(NSEvent*)e {
  if (self.countsWindowDrags) {  // a hidden test window: a real drag loop would follow the real pointer
    self.windowDrags++;
    return;
  }
  [super performWindowDragWithEvent:e];
}
@end

@interface PageDropView : NSView
@property(nonatomic, weak) MainWindowController* owner;
@property(nonatomic, strong) NSView* preview;
@end
// Arc (arc-parity 6, shots/arc/6/tab-onto-page-*): while a tab is held over the page, the page's card already shrinks
// to its half of the split (10 pt gap), and the other half shows a drop pane (an outlined, otherwise empty card) with
// a black card in its middle holding the tab's icon and title. The pane is a drop target too.
@interface PageDropPaneView : NSView
@property(nonatomic, weak) MainWindowController* owner;
@property(nonatomic, strong) NSView* card;
@property(nonatomic, strong) NSImageView* icon;
@property(nonatomic, strong) NSTextField* title;
@end

@interface MainWindowController ()
- (BOOL)inNativeFullScreen;
- (BOOL)canDropOnPage:(id<NSDraggingInfo>)info;
- (BOOL)dropOnPage:(id<NSDraggingInfo>)info side:(NSInteger)side;
- (NSDragOperation)pageDragMoved:(id<NSDraggingInfo>)info;
- (void)pageDragLeft;
- (BOOL)pageDragDropped:(id<NSDraggingInfo>)info;
- (void)favoriteClicked:(ArcItem*)item;
- (void)favoriteHovered:(ArcItem*)item rect:(NSRect)rect;
- (void)dismissFavoritesHint;
- (NSMenu*)sidebarMenuForItem:(ArcItem*)item;
- (BOOL)acceptFavoriteDrop:(id<NSDraggingInfo>)info index:(NSUInteger)index;
- (BOOL)canDropFavorite:(id<NSDraggingInfo>)info;
- (ArcItem*)draggedItem:(id<NSDraggingInfo>)info;
- (void)favoritesGridNeedsLayout;
- (void)favoritesGridDragEnded;
- (NSImage*)iconImageForItem:(ArcItem*)item;
- (FaviconColors*)faviconColorsForItem:(ArcItem*)item;
- (NSView*)favoritesGridView;
- (ArcItem*)shownItem;
- (BOOL)usingDefaultTheme;
@end

// Arc's Favorites: a grid of icon tiles above the Space (rows of up to 4, balanced: 6 favorites = 2 rows of 3).
// Tiles are 47 pt tall, 8 pt apart both ways (two Favorites: 102 + 8 + 102 = 212 pt, measured in Arc, arc-parity 6),
// radius 10, 10% white; the open favorite is brighter.
constexpr CGFloat kRowSpeakerShift = 26;  // Arc 1.177: a playing tab's title moves from x 44 to 70 for its speaker
constexpr CGFloat kFavTileHeight = 47, kFavRowGap = 8, kFavColGap = 8, kFavRadius = 10;
// Unread count a page puts in its title, as Gmail ("Inbox (12) - ..."), Slack/LinkedIn/X ("(3) ..."),
// Outlook ("Mail - 5 unread") do. 0 = none. Arc shows it as a badge on the Favorite's tile.
NSInteger UnreadCountFromTitle(NSString* title) {
  if (!title.length) return 0;
  static NSRegularExpression* lead, *paren, *word;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    lead = [NSRegularExpression regularExpressionWithPattern:@"^\\s*[\\(\\[](\\d{1,5})\\+?[\\)\\]]" options:0 error:nil];
    paren = [NSRegularExpression regularExpressionWithPattern:@"\\((\\d{1,5})\\+?\\)" options:0 error:nil];
    word = [NSRegularExpression regularExpressionWithPattern:@"(\\d{1,5})\\s+(unread|new)\\b"
                                                     options:NSRegularExpressionCaseInsensitive error:nil];
  });
  NSRange all = NSMakeRange(0, title.length);
  for (NSRegularExpression* re in @[ lead, paren, word ]) {
    NSTextCheckingResult* m = [re firstMatchInString:title options:0 range:all];
    if (m) return [[title substringWithRange:[m rangeAtIndex:1]] integerValue];
  }
  return 0;
}

// Arc 1.177 badges a Favorite only for the sites its own fetchers read (strings in Arc: GmailDataFetcher,
// MicrosoftOutlookDataFetcher, TwitterDataFetcher, WhatsAppDataFetcher); a page elsewhere titled "(3) Inbox" gets no
// badge and no "Show Unread Badge" (shots/arc/3/fav-unread-*).
BOOL UnreadBadgeSiteForURL(NSString* url) {
  NSString* host = url.length ? [NSURL URLWithString:url].host.lowercaseString : nil;
  if (!host.length) return NO;
  for (NSString* site in @[ @"mail.google.com", @"outlook.live.com", @"outlook.office.com", @"outlook.office365.com",
                            @"x.com", @"twitter.com", @"web.whatsapp.com" ])
    if ([host isEqualToString:site] || [host hasSuffix:[@"." stringByAppendingString:site]]) return YES;
  return NO;
}

// Drag and drop, as in Arc: press a tile and move the pointer a few points to lift it. The other tiles slide aside
// around a drop spot (an outlined empty slot) that follows the pointer; the drop puts the Favorite there and the order
// is saved with the sidebar. A tab dragged in from the list opens a drop spot the same way and lands at that slot; a
// Favorite dragged out closes its place up and can be dropped in the list (or on the page, to split). A short click
// still opens the site.
constexpr CGFloat kFavDragThreshold = 4;  // points the pointer moves before a press becomes a drag
constexpr double kFavSlideSeconds = 0.18;
// Arc (arc-parity 6, shots/arc/6/into-favorites-2-*, favorite-out-to-today-*): a tab dragged over Favorites turns into
// a lifted tile the size of its drop spot; a Favorite dragged over the list turns into a row. Tests read the last look.
static NSString* gSidebarDragLook = @"";
static void SetDragImage(id<NSDraggingInfo> info, NSView* view, NSImage* img, NSString* look) {
  if (!img) return;
  NSPoint p = [view convertPoint:info.draggingLocation fromView:nil];
  NSRect frame = NSMakeRect(round(p.x - img.size.width / 2), round(p.y - img.size.height / 2), img.size.width, img.size.height);
  [info enumerateDraggingItemsWithOptions:0 forView:view classes:@[ NSPasteboardItem.class ] searchOptions:@{}
                               usingBlock:^(NSDraggingItem* d, NSInteger idx, BOOL* stop) {
    if (idx == 0) [d setDraggingFrame:frame contents:img];
  }];
  gSidebarDragLook = [NSString stringWithFormat:@"%@ %.0fx%.0f", look, img.size.width, img.size.height];
}
static NSString* const kFavSpotKey = @"\u00b7spot";

@interface FavoritesGridView : NSView <NSViewToolTipOwner, NSDraggingSource>
@property(nonatomic, weak) MainWindowController* owner;
@property(nonatomic, copy) NSArray<ArcItem*>* items;
@property(nonatomic) NSInteger hovered;
@property(nonatomic, strong) ArcItem* dragItem;  // the tab dragged over the grid or out of it (nil: no drag)
@property(nonatomic) BOOL ownDrag;               // the drag started on this grid and hasn't ended
@property(nonatomic) NSInteger dropIndex;        // the drop spot's slot among the other tiles (-1: none)
@property(nonatomic) BOOL testDrag;              // hidden self-tests: drag start recorded, no real drag loop
@property(nonatomic) NSUInteger drawCount;       // tests: drawRect calls (an idle grid draws nothing)
@property(nonatomic) BOOL showsEmptyHint;        // no Favorites yet: Arc's "Drag to add Favorites" box
- (BOOL)hintShown;
- (NSRect)hintCloseRect;
+ (NSUInteger)rowsForCount:(NSUInteger)n;
- (BOOL)glowAnimating;
- (CGFloat)heightForWidth:(CGFloat)w;
- (NSRect)tileRect:(NSUInteger)i;
- (NSRect)tileRect:(NSUInteger)i count:(NSUInteger)n;
- (NSArray*)slots;
- (BOOL)animating;
- (NSRect)shownRectForKey:(NSString*)key;
- (NSRect)targetRectForKey:(NSString*)key;
- (void)endDrag;
- (void)leaveDrag;
- (void)changeSlots:(void (^)(void))change landing:(ArcItem*)landing;
- (NSImage*)liftedImageFor:(ArcItem*)it size:(NSSize)s;
@end
@implementation FavoritesGridView {
  NSInteger _pressIndex;  // the tile under the mouse-down (-1: none)
  NSPoint _pressPoint;
  NSDictionary<NSString*, NSValue*>* _slideFrom;  // where each tile was drawn when the slots last changed
  CFTimeInterval _slideStart;
  NSTimer* _slideTimer;
  __weak ArcItem* _glowItem;  // the open Favorite whose coloured border is shown (or fading in)
  CFTimeInterval _glowStart;
  NSTimer* _glowTimer;        // runs only while the border fades in (~0.25 s), never when idle
}
+ (NSUInteger)rowsForCount:(NSUInteger)n { return n ? (n + 3) / 4 : 0; }
+ (NSUInteger)columnsForCount:(NSUInteger)n {
  NSUInteger rows = [self rowsForCount:n];
  return rows ? (n + rows - 1) / rows : 0;
}
- (instancetype)initWithFrame:(NSRect)f {
  if ((self = [super initWithFrame:f])) {
    _hovered = -1;
    _dropIndex = -1;
    _pressIndex = -1;
    [self registerForDraggedTypes:@[ kSidebarItemPasteboardType ]];
  }
  return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent*)e { return YES; }  // a Favorite opens on the first click, active window or not
// The tiles other than the one being dragged out, with the drop spot (NSNull) at its slot.
- (NSArray<ArcItem*>*)baseItems {
  if (!_dragItem || ![_items containsObject:_dragItem]) return _items ?: @[];
  NSMutableArray* a = [_items mutableCopy];
  [a removeObject:_dragItem];
  return a;
}
- (NSArray*)slots {
  NSMutableArray* s = [[self baseItems] mutableCopy];
  if (_dropIndex >= 0) [s insertObject:NSNull.null atIndex:MIN((NSUInteger)_dropIndex, s.count)];
  return s;
}
// While its only Favorite is dragged out the grid keeps one slot, so the drag can come back.
- (NSUInteger)layoutCount {
  NSUInteger n = self.slots.count;
  return n == 0 && _ownDrag ? 1 : n;
}
// Arc 1.177 (shots/arc/3/favorites-empty-*): with no Favorites the grid's place holds a dashed rounded box, 212 x 95:
// a blue star badge, "Drag to add Favorites" in bold, "Favorites keep your most used sites and apps close" in two dim
// centred lines, and an x at the top right that closes it for good. A tab dragged onto it becomes the first Favorite.
constexpr CGFloat kFavHintHeight = 95;
- (BOOL)hintShown { return self.showsEmptyHint && self.baseItems.count == 0 && !_ownDrag; }
- (NSRect)hintCloseRect { return NSMakeRect(NSWidth(self.bounds) - 24, 7, 18, 18); }
- (void)drawHint:(BOOL)dark {
  NSRect box = NSInsetRect(NSMakeRect(0, 0, NSWidth(self.bounds), kFavHintHeight), 0.5, 0.5);
  NSBezierPath* p = [NSBezierPath bezierPathWithRoundedRect:box xRadius:10 yRadius:10];
  [[NSColor colorWithWhite:1 alpha:dark ? 0.02 : (_dropIndex >= 0 ? 0.16 : 0.08)] setFill];
  [p fill];
  NSColor* dash = dark ? [NSColor colorWithSRGBRed:77 / 255.0 green:82 / 255.0 blue:109 / 255.0 alpha:1]
                       : [NSColor colorWithSRGBRed:141 / 255.0 green:163 / 255.0 blue:254 / 255.0 alpha:1];
  [dash setStroke];
  CGFloat pattern[2] = {4, 3};
  [p setLineDash:pattern count:2 phase:0];
  p.lineWidth = 1;
  [p stroke];
  CGFloat mid = NSWidth(self.bounds) / 2;
  NSColor* badge = dark ? [NSColor colorWithSRGBRed:237 / 255.0 green:237 / 255.0 blue:1 alpha:1]
                        : [NSColor colorWithSRGBRed:31 / 255.0 green:42 / 255.0 blue:1 alpha:1];
  [badge setFill];
  [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(mid - 8, 13, 16, 16)] fill];
  NSImage* star = [NSImage imageWithSystemSymbolName:@"star.fill" accessibilityDescription:nil];
  star = [star imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:8 weight:NSFontWeightBold]];
  NSImage* tinted = [NSImage imageWithSize:star.size flipped:NO drawingHandler:^BOOL(NSRect r) {
    [star drawInRect:r];
    [(dark ? [NSColor colorWithSRGBRed:9 / 255.0 green:12 / 255.0 blue:79 / 255.0 alpha:1] : NSColor.whiteColor) set];
    NSRectFillUsingOperation(r, NSCompositingOperationSourceAtop);
    return YES;
  }];
  [tinted drawInRect:NSMakeRect(mid - star.size.width / 2, 21 - star.size.height / 2, star.size.width, star.size.height)
            fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
  NSMutableParagraphStyle* c = [NSMutableParagraphStyle new];
  c.alignment = NSTextAlignmentCenter;
  NSColor* ink = dark ? [NSColor colorWithSRGBRed:222 / 255.0 green:223 / 255.0 blue:1 alpha:1]
                      : [NSColor colorWithSRGBRed:9 / 255.0 green:12 / 255.0 blue:79 / 255.0 alpha:1];
  NSColor* dim = dark ? [NSColor colorWithSRGBRed:158 / 255.0 green:161 / 255.0 blue:193 / 255.0 alpha:1]
                      : [NSColor colorWithSRGBRed:66 / 255.0 green:75 / 255.0 blue:130 / 255.0 alpha:1];
  [@"Drag to add Favorites" drawInRect:NSMakeRect(4, 34, NSWidth(self.bounds) - 8, 18)
                        withAttributes:@{ NSFontAttributeName : [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold],
                                          NSForegroundColorAttributeName : ink, NSParagraphStyleAttributeName : c }];
  NSDictionary* small = @{ NSFontAttributeName : [NSFont systemFontOfSize:12], NSForegroundColorAttributeName : dim,
                           NSParagraphStyleAttributeName : c };
  [@"Favorites keep your most" drawInRect:NSMakeRect(4, 54, NSWidth(self.bounds) - 8, 16) withAttributes:small];
  [@"used sites and apps close" drawInRect:NSMakeRect(4, 69, NSWidth(self.bounds) - 8, 16) withAttributes:small];
  NSRect x = NSInsetRect([self hintCloseRect], 5, 5);
  NSBezierPath* cross = [NSBezierPath bezierPath];
  [cross moveToPoint:x.origin];
  [cross lineToPoint:NSMakePoint(NSMaxX(x), NSMaxY(x))];
  [cross moveToPoint:NSMakePoint(NSMaxX(x), NSMinY(x))];
  [cross lineToPoint:NSMakePoint(NSMinX(x), NSMaxY(x))];
  cross.lineWidth = 1.5;
  cross.lineCapStyle = NSLineCapStyleRound;
  [dim setStroke];
  [cross stroke];
}
- (CGFloat)heightForWidth:(CGFloat)w {
  if ([self hintShown]) return kFavHintHeight;
  NSUInteger rows = [FavoritesGridView rowsForCount:self.layoutCount];
  return rows ? rows * kFavTileHeight + (rows - 1) * kFavRowGap : 0;
}
- (NSRect)tileRect:(NSUInteger)i count:(NSUInteger)n {
  NSUInteger cols = MAX((NSUInteger)1, [FavoritesGridView columnsForCount:n]);
  CGFloat w = (self.bounds.size.width - (cols - 1) * kFavColGap) / cols;
  NSUInteger r = i / cols, c = i % cols;
  return NSMakeRect(round(c * (w + kFavColGap)), r * (kFavTileHeight + kFavRowGap), round(w), kFavTileHeight);
}
- (NSRect)tileRect:(NSUInteger)i { return [self tileRect:i count:self.layoutCount]; }
// The Favorite (index in items) whose tile is under p, -1 for none or the drop spot.
- (NSInteger)indexAt:(NSPoint)p {
  NSArray* slots = self.slots;
  for (NSUInteger i = 0; i < slots.count; ++i)
    if (slots[i] != NSNull.null && NSPointInRect(p, [self tileRect:i])) return (NSInteger)[_items indexOfObject:slots[i]];
  return -1;
}
- (NSString*)keyFor:(id)slot {
  if (slot == NSNull.null) return kFavSpotKey;
  return ((ArcItem*)slot).itemID ?: [NSString stringWithFormat:@"%p", slot];
}
- (NSDictionary<NSString*, NSValue*>*)targetRects {
  NSArray* slots = self.slots;
  NSUInteger n = self.layoutCount;
  NSMutableDictionary* d = [NSMutableDictionary dictionary];
  for (NSUInteger i = 0; i < slots.count; ++i) d[[self keyFor:slots[i]]] = [NSValue valueWithRect:[self tileRect:i count:n]];
  return d;
}
- (double)slideProgress {
  if (!_slideFrom) return 1;
  double t = (CACurrentMediaTime() - _slideStart) / kFavSlideSeconds;
  return t >= 1 ? 1 : 1 - pow(1 - t, 3);  // ease out
}
- (BOOL)animating { return _slideFrom && [self slideProgress] < 1; }
- (NSRect)targetRectForKey:(NSString*)key {
  NSValue* v = self.targetRects[key];
  return v ? v.rectValue : NSZeroRect;
}
- (NSRect)shownRectForKey:(NSString*)key {
  NSRect to = [self targetRectForKey:key];
  NSValue* from = _slideFrom[key];
  double p = [self slideProgress];
  if (!from || p >= 1 || NSIsEmptyRect(to)) return to;
  NSRect f = from.rectValue;
  return NSMakeRect(f.origin.x + (to.origin.x - f.origin.x) * p, f.origin.y + (to.origin.y - f.origin.y) * p,
                    f.size.width + (to.size.width - f.size.width) * p, f.size.height + (to.size.height - f.size.height) * p);
}
// Every change to the slots goes through here: each tile slides from where it's drawn now to its new place. A tab
// that lands in the drop spot starts from the spot.
- (void)changeSlots:(void (^)(void))change landing:(ArcItem*)landing {
  NSMutableDictionary* now = [NSMutableDictionary dictionary];
  for (NSString* k in self.targetRects) now[k] = [NSValue valueWithRect:[self shownRectForKey:k]];
  CGFloat oldH = [self heightForWidth:0];
  change();
  if (landing.itemID && now[kFavSpotKey]) now[landing.itemID] = now[kFavSpotKey];
  if (NotArcReduceMotion()) {
    _slideFrom = nil;
  } else {
    _slideFrom = now;
    _slideStart = CACurrentMediaTime();
    if (!_slideTimer) {
      __weak FavoritesGridView* weakSelf = self;
      _slideTimer = [NSTimer timerWithTimeInterval:1.0 / 60 repeats:YES block:^(NSTimer* t) { [weakSelf slideTick]; }];
      [NSRunLoop.mainRunLoop addTimer:_slideTimer forMode:NSRunLoopCommonModes];  // also ticks inside the drag loop
    }
  }
  if ([self heightForWidth:0] != oldH) [self.owner favoritesGridNeedsLayout];
  self.needsDisplay = YES;
}
- (void)slideTick {
  self.needsDisplay = YES;
  if ([self slideProgress] < 1) return;
  [_slideTimer invalidate];
  _slideTimer = nil;
  _slideFrom = nil;
}
- (void)setItems:(NSArray<ArcItem*>*)items {
  _items = [items copy];
  [self removeAllToolTips];
  for (NSUInteger i = 0; i < _items.count; ++i) [self addToolTipRect:[self tileRect:i count:_items.count] owner:self userData:NULL];
  self.needsDisplay = YES;
}
- (void)setFrameSize:(NSSize)s {
  [super setFrameSize:s];
  self.items = _items;
}
- (NSString*)view:(NSView*)v stringForToolTip:(NSToolTipTag)tag point:(NSPoint)p userData:(void*)d {
  NSInteger i = _dragItem ? -1 : [self indexAt:p];
  return i >= 0 ? self.items[(NSUInteger)i].displayTitle : @"";
}
// Arc's site colour on a Favorite: the open one gets a thin border running through its icon's colours (YouTube red,
// Gmail red-yellow-green-blue around the tile) with a soft inner glow and a light tint of its main colour; hovering
// another shows a fainter border. Arc's border is a static gradient (no idle shimmer); it fades in when opened.
// The colours come from FaviconColorStore (worked out off the main thread, cached per icon image).
static void FillRing(NSBezierPath* clip, NSRect r, NSArray<NSColor*>* stops, CGFloat alpha) {
  if (!stops.count || alpha <= 0) return;
  [NSGraphicsContext saveGraphicsState];
  [clip addClip];
  const int kWedges = 48;
  CGFloat cx = NSMidX(r), cy = NSMidY(r), w = r.size.width, h = r.size.height;
  NSUInteger n = stops.count;
  for (int i = 0; i < kWedges; ++i) {
    double t0 = 2 * M_PI * i / kWedges, t1 = 2 * M_PI * (i + 1.08) / kWedges, mid = (i + 0.5) / kWedges * n;
    NSUInteger k = (NSUInteger)floor(mid) % n;
    double f = mid - floor(mid);
    NSColor* c = [stops[k] blendedColorWithFraction:f ofColor:stops[(k + 1) % n]] ?: stops[k];
    [[c colorWithAlphaComponent:alpha] setFill];
    NSBezierPath* p = [NSBezierPath bezierPath];  // a slice from the centre, angles from the top, clockwise (flipped view)
    [p moveToPoint:NSMakePoint(cx, cy)];
    [p lineToPoint:NSMakePoint(cx + sin(t0) * w, cy - cos(t0) * h)];
    [p lineToPoint:NSMakePoint(cx + sin(t1) * w, cy - cos(t1) * h)];
    [p closePath];
    [p fill];
  }
  [NSGraphicsContext restoreGraphicsState];
}
static NSBezierPath* TileRing(NSRect r, CGFloat inset, CGFloat width) {
  NSRect o = NSInsetRect(r, inset, inset), i = NSInsetRect(o, width, width);
  NSBezierPath* p = [NSBezierPath bezierPathWithRoundedRect:o xRadius:kFavRadius - inset yRadius:kFavRadius - inset];
  [p appendBezierPath:[NSBezierPath bezierPathWithRoundedRect:i xRadius:MAX(0, kFavRadius - inset - width)
                                                       yRadius:MAX(0, kFavRadius - inset - width)]];
  p.windingRule = NSWindingRuleEvenOdd;
  return p;
}
- (void)drawGlow:(FaviconColors*)fc rect:(NSRect)r strength:(CGFloat)k selected:(BOOL)sel dark:(BOOL)dark {
  if (k <= 0) return;
  NSBezierPath* shape = [NSBezierPath bezierPathWithRoundedRect:r xRadius:kFavRadius yRadius:kFavRadius];
  if (!fc.tint) {  // no colour in the icon or the page: a light grey rim (Arc's GitHub tile)
    FillRing(TileRing(r, 0, 2), r, @[ [NSColor colorWithWhite:dark ? 1 : 0 alpha:1] ], (dark ? 0.38 : 0.14) * k);
    return;
  }
  [[fc.tint colorWithAlphaComponent:(dark ? 0.12 : 0.07) * k] setFill];  // the light tint of the site's colour
  [shape fill];
  // Measured on Omar's own Arc (dark theme): a solid ~2 pt border, the site colour about a third of the way to white
  // (YouTube 255,111,113); a multi-colour icon's border drifts gently between its colours (Gmail pink to tan), so
  // each side's colour is pulled most of the way to the main one. No inner glow.
  NSMutableArray<NSColor*>* stops = [NSMutableArray array];
  for (NSColor* c in fc.ring) {
    NSColor* m = [c blendedColorWithFraction:0.55 ofColor:fc.tint] ?: c;
    [stops addObject:[m blendedColorWithFraction:dark ? 0.3 : 0.15 ofColor:NSColor.whiteColor] ?: m];
  }
  FillRing(TileRing(r, 0, 2), r, stops, k);
}
- (void)drawTile:(ArcItem*)it rect:(NSRect)r selected:(BOOL)sel hovered:(BOOL)hov dark:(BOOL)dark {
  // Arc's open Favorite is about half white on a dark sidebar (150,150,158 over 42,40,62 in Omar's Arc).
  CGFloat a = dark ? (sel ? 0.48 : hov ? 0.15 : 0.10) : (sel ? 0.85 : hov ? 0.6 : 0.4);
  NSColor* fill = dark ? [NSColor colorWithSRGBRed:0.98 green:0.984 blue:1 alpha:a] : [NSColor colorWithWhite:1 alpha:a];
  [fill setFill];
  [[NSBezierPath bezierPathWithRoundedRect:r xRadius:kFavRadius yRadius:kFavRadius] fill];
  if (sel || hov) {
    FaviconColors* fc = [self.owner faviconColorsForItem:it];
    if (fc) [self drawGlow:fc rect:r strength:sel ? [self glowProgress] : 0.4 selected:sel dark:dark];
  }
  NSImage* icon = [self.owner iconImageForItem:it];
  NSRect ir = NSMakeRect(round(NSMidX(r) - 8), round(NSMidY(r) - 8), 16, 16);
  if (icon.isTemplate) {
    NSImage* tinted = [icon copy];
    [tinted lockFocus];
    [(dark ? [NSColor colorWithWhite:1 alpha:0.6] : [NSColor colorWithWhite:0 alpha:0.5]) set];
    NSRectFillUsingOperation(NSMakeRect(0, 0, tinted.size.width, tinted.size.height), NSCompositingOperationSourceAtop);
    [tinted unlockFocus];
    icon = tinted;
  }
  [icon drawInRect:ir fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
  // Arc's unread badge: a small pill over the icon's top-right corner (a dot when there's no room for the number).
  NSInteger unread = it.hideUnreadBadge || !UnreadBadgeSiteForURL(it.url) ? 0 : UnreadCountFromTitle(it.liveTitle);
  if (unread > 0) {
    NSString* text = unread > 99 ? @"99+" : [NSString stringWithFormat:@"%ld", (long)unread];
    NSDictionary* attrs = @{NSFontAttributeName : [NSFont systemFontOfSize:9 weight:NSFontWeightBold],
                            NSForegroundColorAttributeName : NSColor.whiteColor};
    NSSize ts = [text sizeWithAttributes:attrs];
    CGFloat h = 13, w = MAX(h, ceil(ts.width) + 7);
    NSRect b = NSMakeRect(round(NSMaxX(ir) - 5), round(NSMinY(ir) - 6), w, h);
    [[NSColor colorWithSRGBRed:0.96 green:0.27 blue:0.33 alpha:1] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:b xRadius:h / 2 yRadius:h / 2] fill];
    [text drawAtPoint:NSMakePoint(round(NSMidX(b) - ts.width / 2), round(NSMidY(b) - ts.height / 2)) withAttributes:attrs];
  }
}
// The drop spot: an empty slot with a dashed outline, where the dragged Favorite will land.
- (void)drawDropSpot:(NSRect)r dark:(BOOL)dark {
  NSBezierPath* p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 1, 1) xRadius:kFavRadius - 1 yRadius:kFavRadius - 1];
  [[NSColor colorWithWhite:dark ? 1 : 0 alpha:dark ? 0.06 : 0.05] setFill];
  [p fill];
  CGFloat dash[2] = {4, 3};
  [p setLineDash:dash count:2 phase:0];
  p.lineWidth = 1.5;
  [[NSColor colorWithWhite:dark ? 1 : 0 alpha:dark ? 0.45 : 0.35] setStroke];
  [p stroke];
}
// The border fades in over a quarter second when a Favorite opens; the timer stops as soon as it's done.
- (double)glowProgress {
  if (!_glowTimer) return 1;
  double t = (CACurrentMediaTime() - _glowStart) / 0.25;
  return t >= 1 ? 1 : 1 - pow(1 - t, 2);
}
- (BOOL)glowAnimating { return _glowTimer != nil; }
- (void)glowTick {
  self.needsDisplay = YES;
  if (CACurrentMediaTime() - _glowStart < 0.25) return;
  [_glowTimer invalidate];
  _glowTimer = nil;
}
- (void)noteShown:(ArcItem*)shown {
  if (shown == _glowItem) return;
  _glowItem = shown;
  if (!shown || ![_items containsObject:shown] || NotArcReduceMotion()) return;
  _glowStart = CACurrentMediaTime();
  if (!_glowTimer) {
    __weak FavoritesGridView* weakSelf = self;
    _glowTimer = [NSTimer timerWithTimeInterval:1.0 / 60 repeats:YES block:^(NSTimer* t) { [weakSelf glowTick]; }];
    [NSRunLoop.mainRunLoop addTimer:_glowTimer forMode:NSRunLoopCommonModes];
  }
}
- (void)drawRect:(NSRect)dirty {
  self.drawCount++;
  BOOL dark = IsDark(self);
  ArcItem* shown = [self.owner shownItem];
  [self noteShown:shown];
  if ([self hintShown]) {
    [self drawHint:dark];
    return;
  }
  for (id slot in self.slots) {
    NSRect r = [self shownRectForKey:[self keyFor:slot]];
    if (slot == NSNull.null) {
      [self drawDropSpot:r dark:dark];
      continue;
    }
    ArcItem* it = slot;
    [self drawTile:it rect:r selected:it == shown hovered:!_dragItem && (NSInteger)[_items indexOfObject:it] == self.hovered dark:dark];
  }
}
// The tile as it lifts off the grid: its own look on a solid backing, with a soft shadow under it.
- (NSImage*)liftedImageFor:(ArcItem*)it size:(NSSize)s {
  const CGFloat pad = 12;
  BOOL dark = IsDark(self);
  NSSize sz = NSMakeSize(s.width + 2 * pad, s.height + 2 * pad);
  __weak FavoritesGridView* weakSelf = self;
  return [NSImage imageWithSize:sz flipped:YES drawingHandler:^BOOL(NSRect b) {
    NSRect r = NSMakeRect(pad, pad, s.width, s.height);
    [NSGraphicsContext saveGraphicsState];
    NSShadow* sh = [NSShadow new];
    sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.35];
    sh.shadowBlurRadius = 10;
    sh.shadowOffset = NSMakeSize(0, -4);
    [sh set];
    [(dark ? [NSColor colorWithSRGBRed:0.2 green:0.2 blue:0.26 alpha:0.96] : [NSColor colorWithWhite:1 alpha:0.97]) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:kFavRadius yRadius:kFavRadius] fill];
    [NSGraphicsContext restoreGraphicsState];
    [weakSelf drawTile:it rect:r selected:NO hovered:NO dark:dark];
    return YES;
  }];
}
- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  for (NSTrackingArea* t in self.trackingAreas) [self removeTrackingArea:t];
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                     options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited |
                                                             NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
                                                       owner:self userInfo:nil]];
}
- (void)mouseMoved:(NSEvent*)e {
  if (_dragItem) return;
  NSInteger i = [self indexAt:[self convertPoint:e.locationInWindow fromView:nil]];
  if (i != self.hovered) {
    self.hovered = i;
    self.needsDisplay = YES;
    [self.owner favoriteHovered:i >= 0 ? self.items[(NSUInteger)i] : nil rect:i >= 0 ? [self tileRect:(NSUInteger)i] : NSZeroRect];
  }
}
- (void)mouseExited:(NSEvent*)e {
  self.hovered = -1;
  self.needsDisplay = YES;
  [self.owner favoriteHovered:nil rect:NSZeroRect];
}
- (void)mouseDown:(NSEvent*)e {
  _pressPoint = [self convertPoint:e.locationInWindow fromView:nil];
  _pressIndex = _dragItem ? -1 : [self indexAt:_pressPoint];
}
- (void)mouseDragged:(NSEvent*)e {
  if (_pressIndex < 0 || _dragItem || _pressIndex >= (NSInteger)_items.count) return;
  NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
  if (hypot(p.x - _pressPoint.x, p.y - _pressPoint.y) < kFavDragThreshold) return;  // a hand's wobble is still a click
  NSUInteger i = (NSUInteger)_pressIndex;
  _pressIndex = -1;
  [self beginDragOf:i event:e];
}
- (void)mouseUp:(NSEvent*)e {
  NSInteger pressed = _pressIndex;
  _pressIndex = -1;
  if (_dragItem || _ownDrag) return;  // the end of a drag never opens the site
  if ([self hintShown]) {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    if (NSPointInRect(p, NSInsetRect([self hintCloseRect], -4, -4)) && NSPointInRect(_pressPoint, NSInsetRect([self hintCloseRect], -4, -4)))
      [self.owner dismissFavoritesHint];
    return;
  }
  NSInteger i = [self indexAt:[self convertPoint:e.locationInWindow fromView:nil]];
  if (i >= 0 && i == pressed) [self.owner favoriteClicked:self.items[(NSUInteger)i]];
}
- (void)beginDragOf:(NSUInteger)i event:(NSEvent*)e {
  ArcItem* it = _items[i];
  if (!it.itemID.length) return;
  NSRect r = [self tileRect:i];
  self.hovered = -1;
  [self.owner favoriteHovered:nil rect:NSZeroRect];  // no Gmail/Calendar preview while dragging
  [self changeSlots:^{
    self.dragItem = it;
    self.ownDrag = YES;
    self.dropIndex = (NSInteger)i;  // its own place is the drop spot until the pointer moves on
  } landing:nil];
  if (self.owner.selfTestProfiles) {  // hidden runs: a real drag loop would follow the real pointer
    self.testDrag = YES;
    return;
  }
  NSPasteboardItem* pb = [NSPasteboardItem new];
  [pb setString:it.itemID forType:kSidebarItemPasteboardType];
  NSDraggingItem* d = [[NSDraggingItem alloc] initWithPasteboardWriter:pb];
  NSImage* img = [self liftedImageFor:it size:r.size];
  [d setDraggingFrame:NSMakeRect(NSMinX(r) - 12, NSMinY(r) - 12, img.size.width, img.size.height) contents:img];
  NSDraggingSession* s = [self beginDraggingSessionWithItems:@[ d ] event:e source:self];
  s.animatesToStartingPositionsOnCancelOrFail = YES;
}
- (NSDragOperation)draggingSession:(NSDraggingSession*)s sourceOperationMaskForDraggingContext:(NSDraggingContext)c {
  return c == NSDraggingContextWithinApplication ? NSDragOperationMove : NSDragOperationNone;
}
- (void)draggingSession:(NSDraggingSession*)s endedAtPoint:(NSPoint)p operation:(NSDragOperation)op { [self endDrag]; }
- (void)endDrag {
  if (!_ownDrag && !_dragItem && _dropIndex < 0) return;
  ArcItem* back = _dragItem;  // a cancelled drag puts it back from the drop spot
  [self changeSlots:^{
    self.dragItem = nil;
    self.ownDrag = NO;
    self.testDrag = NO;
    self.dropIndex = -1;
  } landing:back];
  [self.owner favoritesGridDragEnded];
}
// The slot (0..n-1 in an n-slot grid) whose centre is nearest the point.
- (NSInteger)slotNearest:(NSPoint)p count:(NSUInteger)n {
  NSInteger best = 0;
  CGFloat bestD = CGFLOAT_MAX;
  for (NSUInteger i = 0; i < n; ++i) {
    NSRect r = [self tileRect:i count:n];
    CGFloat d = hypot(p.x - NSMidX(r), p.y - NSMidY(r));
    if (d < bestD) bestD = d, best = (NSInteger)i;
  }
  return best;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info { return [self dragMoved:info]; }
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)info { return [self dragMoved:info]; }
- (NSDragOperation)dragMoved:(id<NSDraggingInfo>)info {
  ArcItem* dragged = [self.owner draggedItem:info];
  if (!dragged || ![self.owner canDropFavorite:info]) {
    [self leaveDrag];
    return NSDragOperationNone;
  }
  NSUInteger others = _items.count - ([_items containsObject:dragged] ? 1 : 0);
  NSInteger slot = [self slotNearest:[self convertPoint:info.draggingLocation fromView:nil] count:others + 1];
  BOOL newSpot = dragged != _dragItem || slot != _dropIndex;
  if (newSpot)
    [self changeSlots:^{
      self.dragItem = dragged;
      self.dropIndex = slot;
    } landing:nil];
  if (newSpot || ![gSidebarDragLook hasPrefix:@"tile"]) {
    NSSize tile = [self tileRect:(NSUInteger)slot count:others + 1].size;
    SetDragImage(info, self, [self liftedImageFor:dragged size:tile], @"tile");
  }
  return NSDragOperationMove;
}
- (void)draggingExited:(id<NSDraggingInfo>)info {
  [self leaveDrag];
  gSidebarDragLook = @"";  // AppKit puts the source's own image back when the drag leaves
}
- (void)draggingEnded:(id<NSDraggingInfo>)info {  // a tab from the list dropped elsewhere or cancelled over the grid
  if (!_ownDrag) [self leaveDrag];
}
- (void)leaveDrag {  // the pointer left: the drop spot closes up (a tab from the list is no longer ours to show)
  if (_dropIndex < 0 && (_ownDrag || !_dragItem)) return;
  [self changeSlots:^{
    self.dropIndex = -1;
    if (!self.ownDrag) self.dragItem = nil;
  } landing:nil];
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info {
  ArcItem* dragged = [self.owner draggedItem:info];
  NSUInteger slot = _dropIndex >= 0 ? (NSUInteger)_dropIndex : self.baseItems.count;
  __block BOOL ok = NO;
  [self changeSlots:^{
    self.dropIndex = -1;
    self.dragItem = nil;
    ok = [self.owner acceptFavoriteDrop:info index:slot];
  } landing:dragged];
  return ok;
}
- (NSMenu*)menuForEvent:(NSEvent*)e {
  NSInteger i = [self indexAt:[self convertPoint:e.locationInWindow fromView:nil]];
  return i >= 0 ? [self.owner sidebarMenuForItem:self.items[(NSUInteger)i]] : nil;
}
@end

@implementation PageDropView
- (instancetype)initWithFrame:(NSRect)f {
  if ((self = [super initWithFrame:f])) [self registerForDraggedTypes:@[ @"io.github.donnadieu.notarc.sidebar-item" ]];
  return self;
}
// 0 right, 1 left, 2 bottom, 3 top: the edge closest to the point (by fraction of width/height).
+ (NSInteger)sideForPoint:(NSPoint)p inSize:(NSSize)s {
  CGFloat fx = s.width > 0 ? p.x / s.width : 0.5, fy = s.height > 0 ? p.y / s.height : 0.5;
  CGFloat dRight = 1 - fx, dLeft = fx, dTop = 1 - fy, dBottom = fy;
  CGFloat m = MIN(MIN(dRight, dLeft), MIN(dTop, dBottom));
  if (m == dRight) return 0;
  if (m == dLeft) return 1;
  return m == dBottom ? 2 : 3;
}
- (NSInteger)sideFor:(id<NSDraggingInfo>)info {
  return [PageDropView sideForPoint:[self convertPoint:info.draggingLocation fromView:nil] inSize:self.bounds.size];
}
- (void)showPreview:(NSInteger)side {
  if (!self.preview) {
    self.preview = [[NSView alloc] initWithFrame:NSZeroRect];
    self.preview.wantsLayer = YES;
    self.preview.layer.backgroundColor = [NSColor.controlAccentColor colorWithAlphaComponent:0.22].CGColor;
    self.preview.layer.borderColor = [NSColor.controlAccentColor colorWithAlphaComponent:0.6].CGColor;
    self.preview.layer.borderWidth = 2;
    self.preview.layer.cornerRadius = 8;
  }
  NSRect b = NSInsetRect(self.bounds, 6, 6), r = b;
  if (side == 0) r = NSMakeRect(NSMidX(b), b.origin.y, b.size.width / 2, b.size.height);
  if (side == 1) r = NSMakeRect(b.origin.x, b.origin.y, b.size.width / 2, b.size.height);
  if (side == 2) r = NSMakeRect(b.origin.x, b.origin.y, b.size.width, b.size.height / 2);
  if (side == 3) r = NSMakeRect(b.origin.x, NSMidY(b), b.size.width, b.size.height / 2);
  self.preview.frame = r;
  [self addSubview:self.preview positioned:NSWindowAbove relativeTo:nil];
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info { return [self.owner pageDragMoved:info]; }
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)info { return [self.owner pageDragMoved:info]; }
- (void)draggingExited:(id<NSDraggingInfo>)info { [self.owner pageDragLeft]; }
- (void)draggingEnded:(id<NSDraggingInfo>)info { [self.owner pageDragLeft]; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info { return [self.owner pageDragDropped:info]; }
@end

@implementation PageDropPaneView
- (instancetype)initWithFrame:(NSRect)f {
  if ((self = [super initWithFrame:f])) {
    self.wantsLayer = YES;
    self.layer.cornerRadius = kCardRadius;
    self.layer.borderWidth = 1;
    self.layer.borderColor = [NSColor colorWithWhite:1 alpha:0.45].CGColor;
    self.layer.backgroundColor = NSColor.clearColor.CGColor;
    _card = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 164, 250)];
    _card.wantsLayer = YES;
    _card.layer.cornerRadius = 18;
    _card.layer.backgroundColor = NSColor.blackColor.CGColor;
    _icon = [[NSImageView alloc] initWithFrame:NSMakeRect(74, 136, 16, 16)];
    _title = [NSTextField labelWithString:@""];
    _title.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
    _title.textColor = NSColor.whiteColor;
    _title.alignment = NSTextAlignmentCenter;
    _title.lineBreakMode = NSLineBreakByTruncatingTail;
    _title.frame = NSMakeRect(10, 100, 144, 16);
    [_card addSubview:_icon];
    [_card addSubview:_title];
    [self addSubview:_card];
    [self registerForDraggedTypes:@[ @"io.github.donnadieu.notarc.sidebar-item" ]];
  }
  return self;
}
- (void)layout {
  [super layout];
  _card.frame = NSMakeRect(round(NSMidX(self.bounds) - 82), round(NSMidY(self.bounds) - 125), 164, 250);
}
- (NSView*)hitTest:(NSPoint)p { return nil; }  // never takes clicks; drags reach it as a registered destination
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info { return [self.owner pageDragMoved:info]; }
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)info { return [self.owner pageDragMoved:info]; }
- (void)draggingExited:(id<NSDraggingInfo>)info { [self.owner pageDragLeft]; }
- (void)draggingEnded:(id<NSDraggingInfo>)info { [self.owner pageDragLeft]; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info { return [self.owner pageDragDropped:info]; }
@end

NSInteger PageDropSide(NSPoint p, NSSize s) { return [PageDropView sideForPoint:p inSize:s]; }

@interface SplitDividerView : NSView
@property(nonatomic, weak) MainWindowController* owner;
@property(nonatomic) NSUInteger index;
@property(nonatomic) BOOL horizontal;
@end

@implementation SplitDividerView
// Arc's dragger handles use AppKit's own resize cursors: left-right between side-by-side panes, up-down between
// stacked ones (SplitViewDraggerHandleView / SplitViewBottomDraggerHandleView).
- (NSCursor*)cursor { return self.horizontal ? NSCursor.resizeUpDownCursor : NSCursor.resizeLeftRightCursor; }
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:self.cursor]; }
- (BOOL)acceptsFirstMouse:(NSEvent*)event { return YES; }
- (void)mouseDown:(NSEvent*)event {}
- (void)mouseDragged:(NSEvent*)event {
  NSView* content = self.superview;
  NSPoint p = [content convertPoint:event.locationInWindow fromView:nil];
  NSRect b = content.bounds;
  CGFloat position = self.horizontal ? (b.size.height - p.y) / b.size.height : p.x / b.size.width;
  [self.owner moveDivider:self.index toPosition:position];
}
@end

static BOOL RemoveItem(ArcItem* parent, ArcItem* target);
static NSImage* EmojiImage(NSString* emoji, CGFloat size);

// Capture Area overlay: dims the page, the dragged rectangle shows clear with a size label.
@interface CaptureAreaView : NSView
@property(nonatomic, copy) void (^finished)(NSRect rect);  // page points, top-left origin; empty = cancelled
@end

@implementation CaptureAreaView {
  NSPoint _start;
  NSRect _sel;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:NSCursor.crosshairCursor]; }
- (void)drawRect:(NSRect)dirty {
  NSBezierPath* p = [NSBezierPath bezierPathWithRect:self.bounds];
  if (!NSIsEmptyRect(_sel)) [p appendBezierPathWithRect:_sel];
  p.windingRule = NSWindingRuleEvenOdd;
  [[NSColor colorWithWhite:0 alpha:0.35] setFill];
  [p fill];
  // a dark capsule with the hint at the top (Arc's capture banner); the selection gets a white outline and a size tag
  auto capsule = ^(NSString* text, NSPoint centre, CGFloat fontSize) {
    NSDictionary* a = @{NSForegroundColorAttributeName : NSColor.whiteColor,
                        NSFontAttributeName : [NSFont systemFontOfSize:fontSize weight:NSFontWeightMedium]};
    NSSize s = [text sizeWithAttributes:a];
    NSRect r = NSMakeRect(round(centre.x - s.width / 2 - 12), round(centre.y - s.height / 2 - 6), s.width + 24, s.height + 12);
    [[NSColor colorWithWhite:0.08 alpha:0.85] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:r.size.height / 2 yRadius:r.size.height / 2] fill];
    [text drawAtPoint:NSMakePoint(NSMinX(r) + 12, NSMinY(r) + 6) withAttributes:a];
  };
  if (NSIsEmptyRect(_sel)) {
    capsule(@"Drag to capture an area  ·  Esc to cancel", NSMakePoint(NSMidX(self.bounds), 34), 13);
    return;
  }
  [[NSColor colorWithWhite:1 alpha:0.95] setStroke];
  NSBezierPath* b = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(_sel, -1, -1) xRadius:4 yRadius:4];
  b.lineWidth = 2;
  [b stroke];
  capsule([NSString stringWithFormat:@"%.0f × %.0f", _sel.size.width, _sel.size.height],
          NSMakePoint(NSMidX(_sel), MIN(NSMaxY(_sel) + 20, NSMaxY(self.bounds) - 16)), 11);
}
- (void)mouseDown:(NSEvent*)e {
  _start = [self convertPoint:e.locationInWindow fromView:nil];
  _sel = NSZeroRect;
}
- (void)mouseDragged:(NSEvent*)e {
  NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
  _sel = NSIntersectionRect(NSMakeRect(MIN(p.x, _start.x), MIN(p.y, _start.y), fabs(p.x - _start.x), fabs(p.y - _start.y)), self.bounds);
  self.needsDisplay = YES;
}
- (void)mouseUp:(NSEvent*)e { [self finish:(_sel.size.width >= 4 && _sel.size.height >= 4) ? _sel : NSZeroRect]; }
- (void)keyDown:(NSEvent*)e {
  if (e.keyCode == 53) [self finish:NSZeroRect];
  else [super keyDown:e];
}
- (void)cancelOperation:(id)sender { [self finish:NSZeroRect]; }
- (void)finish:(NSRect)r {
  void (^f)(NSRect) = self.finished;
  self.finished = nil;
  if (f) f(r);
}
@end

// Results of DevTools methods (used for page captures: Page.captureScreenshot).
class DevToolsResults : public CefDevToolsMessageObserver {
 public:
  std::map<int, std::function<void(bool, const std::string&)>> pending;
  void OnDevToolsMethodResult(CefRefPtr<CefBrowser>, int message_id, bool success, const void* result,
                              size_t result_size) override {
    auto it = pending.find(message_id);
    if (it == pending.end()) return;
    auto cb = it->second;
    pending.erase(it);
    cb(success, std::string(static_cast<const char*>(result), result_size));
  }
  IMPLEMENT_REFCOUNTING(DevToolsResults);
};

// Which window hosts each page (#39). Every window shares one BrowserClient, so its callbacks look the page up
// here; a page moved to another window keeps running and its events follow it.
static NSMapTable<NSNumber*, MainWindowController*>* gBrowserOwners;
static MainWindowController* OwnerOf(int browserId, MainWindowController* fallback) {
  MainWindowController* w = [gBrowserOwners objectForKey:@(browserId)];
  return w ?: fallback;
}
// The first window owns the shared pieces (profile contexts, sidebar save); others are views onto the same
// Spaces, like Arc's StorableWindows (one sidebar, each window with its own Space, tab and split).
static __weak MainWindowController* gMainWindow;
static __weak MainWindowController* gFrontWindow;  // the browser window last in front (links from other apps open there)
static NSMutableArray<MainWindowController*>* gWindows;
// An incognito window's Space names this profile: never a Chromium folder (they have no parentheses), never on disk.
static NSString* const kIncognitoProfile = @"(incognito)";
static BOOL gQuitting = NO;  // quitting closes every window, but the other windows should come back next launch

@interface MainWindowController () <SpaceDotsDropOwner>
@end

// Fills a Space switcher icon's right-click menu with that Space's menu as it opens.
static char kSpaceIconFillerKey;
@interface SpaceIconMenuFiller : NSObject <NSMenuDelegate>
@property(nonatomic, weak) MainWindowController* owner;
@property(nonatomic, weak) ArcSpace* space;
@end
@implementation SpaceIconMenuFiller
- (void)menuNeedsUpdate:(NSMenu*)menu {
  NSMenu* fresh = [self.owner spaceMenuForSpace:self.space];
  [menu removeAllItems];
  menu.autoenablesItems = NO;
  for (NSMenuItem* mi in [fresh.itemArray copy]) {
    [fresh removeItem:mi];
    [menu addItem:mi];
  }
}
@end

@implementation MainWindowController {
  NSMutableArray<ArcSpace*>* _spaces;
  ArcSpace* _space;  // currently shown Space
  NSPopUpButton* _spacePicker;
  NSOutlineView* _outline;
  NSView* _content;
  CardEdgeView* _cardEdge;
  __weak ArcItem* _lastTidied;
  NSMutableSet<NSString*>* _translateOffered;  // hosts offered a translation this launch (#52)
  NSString* _lastTranslateOffer;
  NSSize _lastCopiedImageSize;  // tests (#70)
  ArcItem* _maximizedPane;       // split pane filling the card (#37)
  NSDictionary* _lastNotification;  // tests (#78)  // for the "Renamed to ..." toast's Undo (#18)  // border and light-mode shadow of the page card (#122)
  id _swipeMonitor;           // two-finger swipe back/forward (#77)
  NSView* _swipeArrow;
  CefRefPtr<BrowserClient> _client;
  std::map<int, CefRefPtr<CefBrowser>> _browsers;
  NSMutableDictionary<NSNumber*, ChromePageHost*>* _chromePages;  // browser id -> Chrome-style page (#66)
  std::map<std::string, CefRefPtr<CefRequestContext>> _contexts;  // profile dir -> context
  std::set<std::string> _readyContexts;
  BOOL _importingFromArc;  // Import Everything from Arc is running
  BOOL _arcKeyFailed;      // ... and macOS didn't give Arc's key this time (don't ask twice)
  NSMutableDictionary<NSString*, NSMutableArray<ArcItem*>*>* _pendingTabs;  // waiting for their context
  ArcItem* _shown;
  BOOL _closing;
  NSPanel* _commandBar;
  NSTableView* _suggestionTable;
  NSScrollView* _suggestionScroll;
  CommandSuggestionList* _suggestionList;
  NSBox* _commandDivider;
  NSTextField* _commandField;
  NSImageView* _commandIcon;
  NSButton* _commandInfoButton;  // Arc's (i) at the right of the big bar's field
  NSView* _commandInfoFooter;     // what it opens: why suggestions are fetched, Search Settings… and Dismiss
  NSString* _commandTyped;        // what was typed, without the inline completion after it
  NSView* _commandScrim;
  NSButton* _navBack;
  NSButton* _navReload;  // Arc: turns into Stop (an X) while the page loads
  NSButton* _navToggle;
  NSButton* _navMore;    // Arc's "..." in a narrow sidebar: the toggle and reload
  NSView* _peekScrim;
  NSBox* _updateBanner;
  NSDictionary* _siteSearch;
  NSTextField* _siteCapsule;
  NSView* _captureCard;
  NSString* _lastCapturePath;
  NSPopover* _downloadsTray;
  NSUInteger _downloadsTrayToken;
  NSInteger _downloadFlights;
  DownloadRingView* _downloadBadge;      // on the Library button: the ring while a file comes in, then its icon
  PointerWatchView* _libraryWatch;       // the pointer over the Library button raises the downloads stack
  NSMutableSet<NSNumber*>* _badgeGoing;  // downloads seen in progress
  DownloadEntry* _badgeDone;             // the last of them to finish, shown for kDownloadBadgeLinger s
  NSUInteger _badgeToken;
  NSInteger _restartToUpdateClicks;
  BOOL _sidebarPeeking;      // the hidden sidebar shown floating over the page (pointer at the left edge)
  NSView* _edgeStrip;        // 6 pt strip at the window's left edge while the sidebar is hidden
  NSPanel* _edgePanel;       // Chrome-style pages reaching the left edge: the strip's own window above them
  HoverTracker* _edgeTracker;
  HoverTracker* _peekTracker;
  NSTrackingArea* _peekArea;
  id _pointerMonitor;        // pointer moves anywhere in this window (page windows included): the left-edge reveal
  NSPanel* _peekPanel;       // Chrome-style pages: the floating sidebar's own window, above the page windows
  BOOL _incognito;           // an incognito window (Arc): its own in-memory Space and profile
  NSTextField* _toolbarDomain;  // the toolbar's site, centred on the card (Arc)
  NSImageView* _toolbarLinkIcon;
  NSView* _toolbarLine;         // the hairline under the toolbar
  NSView* _peekButtons;      // the window buttons drawn in that window (it covers the real ones), acting on this one
  BOOL _peekLeavePending;
  BOOL _restoringWindowState;  // applying a saved state: not saved again
  CALayer* _loadingGlow;     // the loading bar's layer (Arc's capsule above the card while the shown page loads)
  NSView* _loadingBarView;
  BOOL _pillButtonsForced;
  BOOL _testInactive;
  BOOL _todayHeaderHovered;
  NSButton* _navForward;
  BOOL _commandOpensNewTab;
  BOOL _commandCompact;         // Arc's small dropdown over the address pill (clicking it, Cmd+L), not the big bar
  BOOL _commandBarWasKey;       // it became key since it opened (losing focus then closes it)
  id _commandClickMonitor;      // closes the bar on a click outside it
  BOOL _saveScheduled;
  NSMutableArray<ArchivedTab*>* _archive;
  NSTimer* _archiveTimer;
  ArchiveWindowController* _archiveWindow;
  LibraryPanelView* _library;  // the sidebar's Library panel (Archive), nil until first opened
  BOOL _libraryShown;
  CGFloat _pageGapBeforeLibrary;  // the page card's gap from the sidebar, kept while the Library is open
  CGFloat _widthBeforeLibrary;   // the sidebar's width before the Library widened it (Arc: 416 pt while it's open)
  NSString* _lastLibraryTile;    // the Library opens on the last tile (Media the first time)
  NSButton* _libraryExit;        // Arc's Exit Library button at the bottom left, while it's open
  NSButton* _libraryButton;
  NSButton* _plusButton;  // the "+" at the sidebar's bottom right
  __weak NSResponder* _responderBeforeLibrary;
  ArchiveWindowController* _historyWindow;
  HistoryStore* _history;
  BOOL _focusMode;
  CAGradientLayer* _themeGradient;
  CALayer* _themeGrain;  // film grain over the theme (#26)
  NSPanel* _hoverCard;      // Arc's sidebar hover card (a small tooltip card next to the pointer)
  NSPoint _hoverCardPointer;  // where the pointer was when it was placed (screen)
  NSTimer* _thumbTimer;           // tab thumbnails (#65): copy of the shown tab, due 1 s after it settles
  NSUInteger _showGeneration;     // bumped on every tab switch; a copy started before a switch is dropped
  NSDate* _thumbPendingSince;     // a copy is in flight
  NSPanel* _switcher;             // Ctrl+Tab recent-tab switcher
  NSArray<ArcItem*>* _switcherItems;
  NSMutableArray<NSView*>* _switcherTiles;
  NSInteger _switcherIndex;
  NSEventModifierFlags _switcherMods;
  unsigned short _switcherKey;
  id _switcherMonitor;
  id _switcherResignObserver;
  NSTimer* _switcherRevealTimer;
  NSView* _mediaBar;
  NSView* _meetingBar;  // next meeting from Calendar (#56)
  NSTextField* _meetingTitle;
  NSButton* _meetingJoin;
  CalendarEvent* _meeting;
  NSTimer* _meetingTimer;
  NSArray<CalendarEvent*>* _todayEvents;
  NSDate* _calendarTestNow;  // tests: fixed clock
  NSPopover* _favPreview;      // Gmail / Calendar Favorite preview (#57)
  NSTimer* _favPreviewTimer;
  __weak ArcItem* _favPreviewItem;
  id _defaultsObserver;
  NSArray<NSDictionary*>* _lastFavoritePreview;
  NSButton* _callMic;
  NSButton* _callCam;
  NSMutableDictionary<NSNumber*, NSView*>* _crashViews;
  ArcItem* _hungItem;
  ArcAlert* _hungAlert;
  NSTextField* _mediaTitle;
  NSButton* _mediaPlay;
  NSButton* _mediaMute;
  NSButton* _mediaPrev;
  NSButton* _mediaNext;
  NSImageView* _mediaArt;
  NSTextField* _mediaSubtitle;
  ArcItem* _mediaItem;
  NSTextField* _mediaHoverTitle;  // V79: what's playing, over the controls while the pointer is on the card
  NSButton* _mediaReopen;         // V79: brings the floating video back
  CGFloat _sidebarWidth;          // Arc: drag the sidebar's right edge (kSidebarMinWidth-kSidebarMaxWidth), per window
  CGFloat _sidebarWidthAtDragStart;
  BOOL _sidebarCollapsedByDrag;  // this drag already collapsed the sidebar
  SidebarEdgeView* _sidebarEdge;
  NSButton* _mediaClose;          // V79: stops the sound and removes the player
  NSPopover* _volumePopover;      // V78: Arc's Adjust Tab Volume
  FloatingVideo* _float;          // V75-V77: the floating video and its controls
  ArcItem* _floatItem;
  NSTimer* _floatPoll;
  NSDate* _pipGuardUntil;         // the page's own PiP state is trusted again after this
  NSScrollView* _sidebarScroll;
  NSTimer* _mediaTimer;
  ArcItem* _hoverItem;
  NSTimer* _hoverTimer;
  NSPopover* _themePopover;  // Arc's theme picker (V52)
  NSView* _newSpacePanel;
  NSArray* _outlineDragItems;   // the rows of the sidebar drag in flight
  NSInteger _pageDropSide;      // a tab held over the page: 1 + the side it would split to (0 = none)
  NSRect _pageCardFullFrame;    // the card's frame before it shrank for the drop preview
  PageDropPaneView* _pageDropPane;    // Arc's "Create a Space" panel, in the sidebar itself (V54, arc-parity 4)
  WelcomeView* _welcome;     // first-launch welcome (V56, V57)
  NSDictionary* _newSpaceFields;
  NSUInteger _newSpaceSwatch;
  NSUndoManager* _undo;
  BOOL _sidebarWasHidden;
  NSPanel* _findBar;
  NSString* _lastTitleBarDoubleClick;  // tests
  StatusBubble* _statusBubble;       // the hovered link's address at the card's bottom-left
  NSSearchField* _findField;
  NSString* _findSeed;
  NSMenu* _lastPoppedMenu;  // tests: a menu a command would have shown
  std::set<int> _schemeEmulated;  // classic pages given View > Appearance's Light or Dark  // Use Selection to Find's text, put in the Find field when it opens
  NSTextField* _findLabel;
  int _lastFindCount;
  NSMutableArray<ArcItem*>* _splitItems;  // panes of the active split, in order; nil when no split
  BOOL _splitHorizontal;
  BOOL _commandOpensSplit;
  BOOL _commandOpensLittle;
  BOOL _splitBefore;
  BOOL _pendingSplitHorizontal;
  ArcItem* _splitGroup;  // sidebar item of the split being shown
  NSMutableArray<NSView*>* _dividers;
  NSMutableArray<LittleWindowController*>* _littleWindows;
  CefRefPtr<CefRequestContext> _incognitoContext;
  BOOL _incognitoReady;
  BOOL _commandOpensIncognito;
  LittleWindowController* _peek;
  NSView* _toast;
  AutofillController* _autofill;  // passwords and autofill (#67)
  NSView* _toolbar;
  NSMutableArray<NSDictionary*>* _sitePrompts;  // queue; first one is showing
  // Camera / microphone allowed in a tab for the site it's on (Chrome's "allow this time"): browser id ->
  // {origin, names}. Later requests from that site in that tab (Meet asks for camera+mic, then mic, then camera)
  // are answered with no new card; it ends when the tab leaves the site.
  NSMutableDictionary<NSNumber*, NSDictionary*>* _mediaGrants;
  NSPopover* _siteAlert;  // the site prompt that drops down from the address pill
  NSButton* _sitePromptRemember;
  NSPopUpButton* _sitePromptChoice;  // a certificate card's list
  NSString* _externalOpenedForTest;  // tests: the app link Allow would have opened
  NSPopover* _sitePopover;
  NSString* _siteSettingsOrigin;
  NSTextField* _address;
  NSTimer* _toastTimer;
  NSTimeInterval _lastToastFade;  // tests: how long the last toast faded in (0 with Reduce Motion)
  NSPanel* _toastWindow;  // the toast's own child window, so it shows above Chrome-style pages too
  NSString* _lastClosedPeekURL;
  NSView* _sidebar;
  SidebarPillView* _addressPill;
  NSButton* _devToolsButton;  // Developer Mode (#68)
  NSMutableDictionary<NSString*, NoteEditorView*>* _noteEditors;  // notes on screen (one per pane), by item ID
  EaselView* _easelView;      // Easel canvas, shown in the page card
  NSScrollView* _easelScroll;
  ArcItem* _easelItem;
  NSMutableSet<NSString*>* _clipsRefreshing;  // live clips being re-rendered (easel folder | link | region)
  CefRefPtr<DevToolsResults> _devtoolsResults;
  std::map<int, CefRefPtr<CefRegistration>> _devtoolsRegs;
  int _devtoolsNextId;
  NSData* _lastCapture;
  NSString* _lastLookUp;
  NSString* _lastSpoken;
  NSString* _suggestRequested;               // search suggestions (#31): query last fetched
  NSString* _suggestQuery;                   // query the current _searchSuggestions belong to
  NSArray<NSString*>* _searchSuggestions;
  NSURLSessionDataTask* _suggestTask;
  NSUInteger _suggestToken;
  NSString* _lastCaptureLink;
  NSView* _captureOverlay;
  NSString* _captureDirectory;
  NSButton* _extensionsButton;  // puzzle piece in the address pill: More (the rest of the extensions, #66, V69)
  NSButton* _copyURLButton;     // Copy URL in the address pill's hover row
  NSButton* _siteControlsButton;  // the site control center button (V49, V72)
  NSArray<NSButton*>* _pinnedExtensionButtons;  // this profile's pinned extensions, own icons (V69)
  NSString* _pillExtensionsProfile;  // the profile the pinned buttons were built for
  __weak NSView* _extensionAnchorOverride;  // the pinned icon whose popup is open
  NSDictionary<NSString*, NotArcExtension*>* _pillExtensions;  // by ID, for the pinned buttons
  NSUInteger _pillInstalledCount;
  NSArray<NSButton*>* _pillButtonOrder;  // left to right, as laid out
  NSString* _sitePopoverAnchor;  // tests: "site" (the pill's button), "toolbar" or "page"
  NSInteger _relaunchRequests;
  ExtensionPopup* _extensionPopup;  // the open extension popup bubble, if any (#66)
  NSString* _boostIndicator; // tests: "on" / "off" / "none"
  NSTextField* _addressPillText;
  NSView* _sidebarNav;
  NSView* _spaceBar;        // Arc's bottom bar: archive, Space icons, "+"
  SpaceDotsView* _spaceIcons;
  NSView* _spaceHeader;            // Arc's Space title row: icon + name, "..." menu
  FavoritesGridView* _favGrid;     // Arc's Favorites tiles under the address pill
  BOOL _iconRefreshQueued;
  NSMutableDictionary<NSString*, NSString*>* _profileNames;  // profile folder -> name
  NSTextField* _spaceHeaderTitle;
  SpaceTitleEditor* _spaceTitleEditor;  // while the Space is renamed in place
  NSButton* _spaceTitleDone;            // Arc's "Done" at the right of the title row while renaming
  NSPopover* _spaceIconPopover;         // Arc's Emoji / Icon picker
  NSString* _lastSpaceSlide;   // tests: "left" / "right" / "none"
  NSString* _lastSidebarMotion;  // tests (V66)
  NSUInteger _liftedDrags;
  __weak ArcSpace* _rowAnimationSpace;  // V65: the Space the sidebar rows were last drawn for
  NSMutableArray<Boost*>* _boosts;
  NSPanel* _boostPanel;
  Boost* _boostEditing;
  NSMutableDictionary<NSString*, NSView*>* _boostControls;
  BoostColorWheel* _boostWheel;
  int _zapBrowser;
  NSUInteger _cardPops;        // tests
  NSHashTable* _sidebarDirtyFrom;  // windows whose sidebar change other windows haven't picked up yet
  BOOL _sidebarRefreshScheduled;
  BOOL _syncingSidebar;
  BOOL _placingWindowButtons;       // positionWindowButtons is moving them (ignore their frame notes)
  BOOL _windowButtonsFixPending;    // a re-placement is queued for the next run-loop turn
  NSView* _watchedTitlebar;         // the title bar container whose frame changes are watched
  CFAbsoluteTime _windowButtonsFixWindow;
  NSUInteger _windowButtonsFixCount;
  BOOL _pageFullscreen;              // a page is in its own full screen (a video's full-screen button)
  BOOL _pageFullscreenEnteredNative; // ...and it took the window into macOS full screen (leaving takes it out again)
  BOOL _pageFullscreenSidebarWasHidden;
  int _pageFullscreenBrowser;
  NSUInteger _nativeFullScreenTogglesForTest;
  BOOL _testNativeFullScreen;        // a hidden test window's stand-in for macOS full screen
  NSArray* _activeWatchers;          // main/key/app-active observers for the sidebar's dimming
}

- (instancetype)initWithSpaces:(NSArray<ArcSpace*>*)spaces focusedSpaceID:(NSString*)focusedID {
  NSWindow* window = [[NotArcBrowserWindow alloc]
      initWithContentRect:NSMakeRect(0, 0, 1280, 820)
                styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                          NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable |
                          NSWindowStyleMaskFullSizeContentView
                  backing:NSBackingStoreBuffered
                    defer:NO];
  window.titlebarAppearsTransparent = YES;
  window.titleVisibility = NSWindowTitleHidden;
  window.title = @"NotArc";
  window.minSize = kWindowMinSize;
  [window center];
  if ((self = [super initWithWindow:window])) {
    window.delegate = self;
    _spaces = [spaces mutableCopy];
    _space = spaces.firstObject;
    for (ArcSpace* s in spaces)
      if ([s.spaceID isEqualToString:focusedID]) _space = s;
    _sidebarWidth = SavedSidebarWidth();  // the main window's last width; other windows then take their own
    [self buildLayout];
    [self startPointerMonitor];
    if (SettingBool(@"sidebarHidden")) [self applySavedSidebarHidden:YES];  // as the main window was left
    [self positionWindowButtons];  // also for a window that opens behind another and isn't main yet (V73)
  }
  return self;
}

- (void)buildLayout {
  NSView* root = self.window.contentView;
  NSRect bounds = root.bounds;

  // Window frame: one backdrop behind the sidebar and around the page card, tinted by the Space theme. As in Arc, the
  // desktop shows faintly through it (the theme tint leaves some of this blur visible, see applyTheme), also while the
  // window isn't the front one.
  NSVisualEffectView* frameView = [[NSVisualEffectView alloc] initWithFrame:bounds];
  // FullScreenUI, not Sidebar: the Sidebar material's own tint hides 80% of the blur in dark mode (84% in light).
  frameView.material = NSVisualEffectMaterialFullScreenUI;
  frameView.blendingMode = NSVisualEffectBlendingModeBehindWindow;
  frameView.state = NSVisualEffectStateActive;
  frameView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [root addSubview:frameView];
  NSView* sidebar = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, _sidebarWidth, bounds.size.height)];
  sidebar.autoresizingMask = NSViewHeightSizable;
  _sidebar = sidebar;
  // Space theme tint: a gradient over the whole frame, under every control.
  ThemeBackdropView* backdrop = [[ThemeBackdropView alloc] initWithFrame:bounds];
  __weak MainWindowController* weakOwner = self;
  backdrop.appearanceChanged = ^{ [weakOwner applyTheme]; };
  _themeView = backdrop;
  _themeView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  _themeView.wantsLayer = YES;
  _themeGradient = [CAGradientLayer layer];
  _themeGradient.frame = _themeView.bounds;
  _themeGradient.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
  _themeGradient.startPoint = CGPointMake(0.5, 1);
  _themeGradient.endPoint = CGPointMake(0.5, 0);
  [_themeView.layer addSublayer:_themeGradient];
  _themeGrain = [CALayer layer];
  _themeGrain.frame = _themeView.bounds;
  _themeGrain.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
  _themeGrain.backgroundColor = GrainPatternColor();
  _themeGrain.opacity = 0;
  [_themeView.layer addSublayer:_themeGrain];
  _themeView.hidden = YES;
  [root addSubview:_themeView];
  [root addSubview:sidebar];

  // Arc's mini player: a dark card above the bottom bar with the artwork (or the site's icon), what's playing and
  // the site on two lines, and back / play-pause / forward; mute shows while the pointer is over the card.
  MediaCardView* card = [[MediaCardView alloc] initWithFrame:NSMakeRect(8, 46, _sidebarWidth - 16, kMediaCardHeight)];
  card.hoverChanged = ^(BOOL inside) { [weakOwner updateMediaBar]; };
  card.autoresizingMask = NSViewWidthSizable;  // follows the sidebar's width (layoutMediaCard places the controls)
  _mediaBar = card;
  _mediaBar.wantsLayer = YES;
  _mediaBar.layer.cornerRadius = 8;
  auto mediaButton = ^NSButton*(NSString* symbol, NSString* label, SEL action, CGFloat size) {
    NSButton* b = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:label]
                                     target:self action:action];
    b.bordered = NO;
    b.imagePosition = NSImageOnly;
    b.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:size weight:NSFontWeightMedium];
    b.toolTip = label;
    return b;
  };
  _mediaArt = [[NSImageView alloc] initWithFrame:NSMakeRect(13, 8, 16, 16)];
  _mediaArt.imageScaling = NSImageScaleProportionallyUpOrDown;
  _mediaArt.wantsLayer = YES;
  _mediaArt.layer.cornerRadius = 6;
  _mediaArt.layer.masksToBounds = YES;
  NSClickGestureRecognizer* goArt = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(mediaBarShowTab:)];
  [_mediaArt addGestureRecognizer:goArt];
  _mediaTitle = [FadingLabel labelWithString:@""];
  _mediaTitle.lineBreakMode = NSLineBreakByClipping;
  _mediaTitle.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
  _mediaTitle.frame = NSMakeRect(48, 24, 120, 16);
  NSClickGestureRecognizer* go = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(mediaBarShowTab:)];
  [_mediaTitle addGestureRecognizer:go];
  _mediaSubtitle = [FadingLabel labelWithString:@""];
  _mediaSubtitle.lineBreakMode = NSLineBreakByClipping;
  _mediaSubtitle.font = [NSFont systemFontOfSize:11];
  _mediaSubtitle.frame = NSMakeRect(48, 9, 120, 14);
  // Sizes measured from Arc: back / forward 13 pt wide, play 10, speaker 19 with its waves.
  _mediaPrev = mediaButton(@"backward.end.fill", @"Previous", @selector(mediaBarPrevious:), 13);
  _mediaPlay = mediaButton(@"pause.fill", @"Pause", @selector(mediaBarPlay:), 13);
  _mediaNext = mediaButton(@"forward.end.fill", @"Next", @selector(mediaBarNext:), 13);
  _mediaMute = mediaButton(@"speaker.wave.3.fill", @"Adjust Tab Volume", @selector(mediaBarVolume:), 13);
  // Arc's hover row (Omar's screenshot): the title on the left, Open Picture in Picture and Close Mini Player right.
  _mediaHoverTitle = [NSTextField labelWithString:@""];
  _mediaHoverTitle.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
  _mediaHoverTitle.lineBreakMode = NSLineBreakByTruncatingTail;
  _mediaHoverTitle.cell.truncatesLastVisibleLine = YES;
  _mediaReopen = mediaButton(@"pip.enter", @"Open Picture in Picture", @selector(mediaBarReopen:), 12);
  _mediaClose = mediaButton(@"xmark", @"Close Mini Player", @selector(mediaBarClose:), 12);
  _mediaHoverTitle.hidden = _mediaReopen.hidden = _mediaClose.hidden = YES;
  // Arc's call controls: in a call, the bar shows microphone and camera toggles instead of play / mute.
  _callCam = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"video.fill" accessibilityDescription:@"Camera"]
                                target:self action:@selector(callBarCamera:)];
  _callCam.bordered = NO;
  _callCam.frame = NSMakeRect(_sidebarWidth - 16 - 56, 5, 24, 24);
  _callMic = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"mic.fill" accessibilityDescription:@"Microphone"]
                                target:self action:@selector(callBarMic:)];
  _callMic.bordered = NO;
  _callMic.frame = NSMakeRect(_sidebarWidth - 16 - 28, 5, 24, 24);
  _callCam.hidden = _callMic.hidden = YES;
  for (NSView* v in @[ _mediaArt, _mediaTitle, _mediaSubtitle, _mediaPrev, _mediaPlay, _mediaNext, _mediaMute, _callCam, _callMic,
                       _mediaHoverTitle, _mediaReopen, _mediaClose ])
    [_mediaBar addSubview:v];
  _mediaBar.hidden = YES;
  [sidebar addSubview:_mediaBar];
  // Arc's next-meeting bar (#56): title, when, and Join for a video-call link; from the Mac's Calendar.
  // Arc's sidebar cards above the bottom bar (next meeting, update ready): a soft rounded card with an icon, one line
  // and a small capsule button in Arc's updater-button colours (white on light, black on dark).
  _meetingBar = SidebarBannerCard(@"calendar", self, @selector(joinMeeting:), @"Join");
  _meetingTitle = [_meetingBar viewWithTag:1];
  _meetingJoin = [_meetingBar viewWithTag:2];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(downloadStarted:)
                                             name:DownloadStartedNotification object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(downloadsChanged:)
                                             name:DownloadsChangedNotification object:nil];
  _updateBanner = SidebarBannerCard(@"arrow.down.circle.fill", self, @selector(restartToUpdate:), @"Restart");
  _updateBanner.hidden = YES;
  for (NSView* card in @[ _updateBanner, _meetingBar ]) {  // made at Arc's default width; this window's may differ
    NSRect f = card.frame;
    f.size.width = _sidebarWidth - 16;
    card.frame = f;
  }
  _updateBanner.toolTip = @"Restart NotArc to finish updating; your tabs come back";
  [sidebar addSubview:_updateBanner];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updateReady:)
                                             name:UpdaterUpdateReadyNotification object:nil];
  _meetingBar.hidden = YES;
  [sidebar addSubview:_meetingBar];

  _spacePicker = [[NSPopUpButton alloc]
      initWithFrame:NSMakeRect(8, bounds.size.height - 120, _sidebarWidth - 16, 26) pullsDown:NO];
  _spacePicker.autoresizingMask = NSViewMinYMargin | NSViewWidthSizable;
  [self rebuildSpacePicker];
  _spacePicker.target = self;
  _spacePicker.action = @selector(spaceChanged:);
  // The pop-up stays as the Space list model; Arc shows a plain title row instead of a drop-down.
  // Arc's Space title: the name in dim semibold text; "..." shows on hover; right-click opens the Space menu.
  SpaceHeaderView* header = [[SpaceHeaderView alloc] initWithFrame:NSMakeRect(8, bounds.size.height - 234, _sidebarWidth - 16, 36)];
  header.autoresizingMask = NSViewMinYMargin;
  _spaceHeader = header;
  _spaceHeaderTitle = [NSTextField labelWithString:@""];
  _spaceHeaderTitle.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
  _spaceHeaderTitle.textColor = [NSColor colorWithName:nil dynamicProvider:^NSColor*(NSAppearance* ap) {
    BOOL dark = [ap bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] == NSAppearanceNameDarkAqua;
    return [NSColor colorWithWhite:dark ? 1 : 0 alpha:0.50];  // Arc 1.177 measured (SPACETITLE)
  }];
  _spaceHeaderTitle.lineBreakMode = NSLineBreakByTruncatingTail;
  // Arc 1.177 (SPACETITLE): the name's cap top 13 pt down the 36 pt row; its text from x 7.5 in the row (15.5 in the
  // sidebar), or 36.3 (44.3) beside the icon or chevron; the label draws its text 2 pt in.
  {
    NSFont* f = _spaceHeaderTitle.font;
    _spaceHeaderTitle.frame = NSMakeRect(kSpaceTitleRestX, 36 - 18 - (13 - (f.ascender - f.capHeight)),
                                         _spaceHeader.bounds.size.width - 35 - kSpaceTitleRestX, 18);
  }
  [_spaceHeader addSubview:_spaceHeaderTitle];
  NSButton* more = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"ellipsis" accessibilityDescription:@"Space menu"]
                                      target:self action:@selector(showSpaceMenu:)];
  more.bordered = NO;
  more.toolTip = @"Space options";
  more.contentTintColor = SpaceTitleGlyphColor();
  more.frame = NSMakeRect(_spaceHeader.bounds.size.width - 30, 4, 26, 26);
  more.alphaValue = 0;
  [_spaceHeader addSubview:more];
  header.reveal = more;
  // Arc 1.177 (shots/arc/3/space-title-hover-*, measured): the chevron centred 18 pt in, on the row's middle, "..."
  // centred 18 pt from the end, both black / white 57%; the Space's icon in the chevron's place until hovered.
  NSButton* chev = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"chevron.down" accessibilityDescription:nil]
                                      target:self action:@selector(togglePinnedSection:)];
  chev.bordered = NO;
  chev.contentTintColor = SpaceTitleGlyphColor();
  chev.frame = NSMakeRect(18 - 9, 18 - 9, 18, 18);
  chev.alphaValue = 0;
  [_spaceHeader addSubview:chev];
  header.chevron = chev;
  NSImageView* icon = [NSImageView imageViewWithImage:[NSImage new]];
  icon.frame = NSMakeRect(18 - 9, 18 - 9, 18, 18);
  icon.imageScaling = NSImageScaleProportionallyDown;
  icon.contentTintColor = _spaceHeaderTitle.textColor;
  icon.hidden = YES;
  [_spaceHeader addSubview:icon];
  header.icon = icon;
  header.title = _spaceHeaderTitle;
  header.restX = kSpaceTitleRestX;
  header.hoverX = kSpaceTitleBesideX;
  more.frame = NSMakeRect(NSWidth(_spaceHeader.bounds) - 18 - 13, 18 - 13, 26, 26);
  more.autoresizingMask = NSViewMinXMargin;
  header.menuProvider = ^NSMenu*{ return [weakOwner spaceMenu]; };
  NSClickGestureRecognizer* rename = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(renameCurrentSpace:)];
  rename.numberOfClicksRequired = 2;  // double-click the name to rename, as in Arc
  [_spaceHeaderTitle addGestureRecognizer:rename];
  [sidebar addSubview:_spaceHeader];
  _favGrid = [[FavoritesGridView alloc] initWithFrame:NSMakeRect(8, bounds.size.height - 90, _sidebarWidth - 16, 0)];
  _favGrid.owner = self;
  _favGrid.autoresizingMask = NSViewMinYMargin;
  [sidebar addSubview:_favGrid];
  [self updateSpaceHeader];

  NSScrollView* scroll = [[SidebarScrollView alloc]
      initWithFrame:NSMakeRect(8, 42, _sidebarWidth - 16, bounds.size.height - 166)];
  scroll.autoresizingMask = NSViewHeightSizable;
  scroll.drawsBackground = NO;
  scroll.verticalScroller = [SidebarScroller new];
  scroll.hasVerticalScroller = YES;
  scroll.hasHorizontalScroller = NO;
  scroll.autohidesScrollers = YES;
  scroll.scrollerStyle = NSScrollerStyleOverlay;
  scroll.automaticallyAdjustsContentInsets = NO;
  _sidebarScroll = scroll;

  _outline = [[SidebarOutlineView alloc] initWithFrame:scroll.bounds];
  {  // V65: row animations only for changes within the same Space and while the Library isn't covering the list
    SidebarOutlineView* ov = (SidebarOutlineView*)_outline;
    __weak MainWindowController* weakMe = self;
    ov.animationsAllowed = ^BOOL {
      MainWindowController* me = weakMe;
      if (!me) return NO;
      BOOL same = me->_rowAnimationSpace == me->_space && me->_space != nil;
      me->_rowAnimationSpace = me->_space;
      return same && !me->_libraryShown;
    };
    ov.libraryPoint = ^NSPoint {
      MainWindowController* me = weakMe;
      NSButton* lib = me ? me->_libraryButton : nil;
      if (!lib.window) return NSZeroPoint;
      NSRect r = [lib convertRect:lib.bounds toView:me->_outline];
      return NSMakePoint(NSMidX(r), NSMidY(r));
    };
  }
  NSTableColumn* col = [[NSTableColumn alloc] initWithIdentifier:@"item"];
  col.width = _sidebarWidth - 16;
  col.resizingMask = NSTableColumnAutoresizingMask;
  [_outline addTableColumn:col];
  _outline.outlineTableColumn = col;
  _outline.headerView = nil;
  _outline.backgroundColor = NSColor.clearColor;
  _outline.rowHeight = kRowHeight;
  _outline.style = NSTableViewStylePlain;
  _outline.intercellSpacing = NSMakeSize(0, 0);  // rows carry Arc's 5 pt gap themselves (41 pt pitch)
  _outline.indentationPerLevel = 16;  // Arc: folder contents sit 16 pt in
  _outline.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
  _outline.floatsGroupRows = NO;
  _outline.allowsMultipleSelection = YES;
  _outline.dataSource = self;
  _outline.delegate = self;
  _outline.target = self;
  _outline.action = @selector(sidebarClicked:);
  _outline.doubleAction = @selector(sidebarDoubleClicked:);
  // Arc: links dragged from a page land as tabs at the drop line (files from Finder don't; see sidebarDropLink:).
  [_outline registerForDraggedTypes:@[ kSidebarItemPasteboardType, NSPasteboardTypeURL, NSPasteboardTypeFileURL ]];
  // Arc (shots/arc/6): no gap opens and no row moves while a tab is dragged; the list draws Arc's drop line itself.
  _outline.draggingDestinationFeedbackStyle = NSTableViewDraggingDestinationFeedbackStyleNone;
  [_outline addTrackingArea:[[NSTrackingArea alloc]
                                initWithRect:NSZeroRect
                                     options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited |
                                             NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
                                       owner:self
                                    userInfo:nil]];
  [_outline setDraggingSourceOperationMask:NSDragOperationMove forLocal:YES];
  _outline.menu = [[NSMenu alloc] initWithTitle:@"Sidebar"];
  _outline.menu.delegate = self;
  scroll.documentView = _outline;
  [sidebar addSubview:scroll];

  // Sidebar top, as in Arc: window buttons, then sidebar toggle; back, forward, reload at the right; then the
  // 36 pt address pill (8 pt from each side, 46 pt from the top) with copy-link and site-settings buttons.
  // Arc: window buttons and these icons share one line centred 23.5 pt below the top; toggle centred at x 94,
  // back / forward / reload at 183 / 217 / 251.
  SidebarTopStripView* strip =  // the whole top line, under the nav row and the window buttons
      [[SidebarTopStripView alloc] initWithFrame:NSMakeRect(0, bounds.size.height - kSidebarTopStrip, _sidebarWidth, kSidebarTopStrip)];
  strip.autoresizingMask = NSViewMinYMargin | NSViewWidthSizable;
  strip.target = self;
  strip.doubleClickAction = @selector(performTitleBarDoubleClick);
  [sidebar addSubview:strip positioned:NSWindowBelow relativeTo:nil];  // only where nothing else is
  SidebarTopStripView* navRow = [[SidebarTopStripView alloc] initWithFrame:NSMakeRect(0, bounds.size.height - 39, _sidebarWidth, 32)];  // Arc: buttons 7-39 pt from the top
  navRow.target = self;
  navRow.doubleClickAction = @selector(performTitleBarDoubleClick);
  _sidebarNav = navRow;
  _sidebarNav.autoresizingMask = NSViewMinYMargin | NSViewWidthSizable;
  NSArray* nav = @[ @[ @"sidebar.left", @"toggleSidebar:", @81 ], @[ @"arrow.left", @"goBack:", @170 ],
                    @[ @"arrow.right", @"goForward:", @204 ], @[ @"arrow.clockwise", @"reloadPage:", @238 ] ];
  for (NSArray* n in nav) {
    NSButton* b = [NavHoverButton buttonWithImage:[NSImage imageWithSystemSymbolName:n[0] accessibilityDescription:nil]
                                           target:self action:NSSelectorFromString(n[1])];
    b.bordered = NO;
    b.contentTintColor = SidebarIconColor();
    b.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:14 weight:NSFontWeightMedium];
    b.frame = NSMakeRect([n[2] doubleValue], 0, 32, 32);  // placed by layoutNavButtons
    // Arc's tooltips name the action and its shortcut.
    b.toolTip = [n[1] isEqual:@"toggleSidebar:"] ? @"Hide sidebar  \u2318S" : [n[1] isEqual:@"goBack:"] ? @"Go back  \u2318["
              : [n[1] isEqual:@"goForward:"] ? @"Go forward  \u2318]" : @"Reload this page  \u2318R";
    if ([n[1] isEqual:@"goBack:"]) _navBack = b;
    if ([n[1] isEqual:@"goForward:"]) _navForward = b;
    if ([n[1] isEqual:@"reloadPage:"]) {
      _navReload = b;
      b.image.accessibilityDescription = @"Reload";
    }
    if ([n[1] isEqual:@"toggleSidebar:"]) _navToggle = b;
    [_sidebarNav addSubview:b];
  }
  // Arc: in a narrow sidebar the toggle and reload go into a "..." button after forward.
  _navMore = [NavHoverButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"ellipsis" accessibilityDescription:@"More"]
                                      target:self action:@selector(showNavOverflowMenu:)];
  _navMore.bordered = NO;
  _navMore.contentTintColor = SidebarIconColor();
  _navMore.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:14 weight:NSFontWeightMedium];
  _navMore.toolTip = @"More";
  _navMore.frame = NSMakeRect(0, 1, 26, 26);
  [_sidebarNav addSubview:_navMore];
  [self layoutNavButtons];
  [sidebar addSubview:_sidebarNav];
  // Arc 1.177: 8 pt in on both sides (212 x 36 at its 228 pt sidebar), 46 pt from the top.
  _addressPill = [[SidebarPillView alloc] initWithFrame:NSMakeRect(8, bounds.size.height - 82, _sidebarWidth - 16, 36)];
  _addressPill.wantsLayer = YES;
  _addressPill.autoresizingMask = NSViewMinYMargin | NSViewWidthSizable;
  __weak MainWindowController* weakSelf = self;
  _addressPill.onClick = ^{ [weakSelf openLocation:nil]; };
  _addressPill.hoverChanged = ^{ [weakSelf updatePillButtons]; };
  _addressPillText = [NSTextField labelWithString:@""];
  _addressPillText.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];  // Arc 1.177: 13 pt medium
  NSColor* pillInk = [NSColor colorWithName:nil dynamicProvider:^NSColor*(NSAppearance* ap) {
    BOOL dark = [ap bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] == NSAppearanceNameDarkAqua;
    return dark ? [NSColor colorWithSRGBRed:0xaa / 255.0 green:0xa8 / 255.0 blue:0xb9 / 255.0 alpha:1]
                : [NSColor colorWithWhite:0 alpha:0.55];  // Arc: ~55% black (its darkest text pixel over the pill)
  }];
  _addressPillText.textColor = pillInk;
  {  // Arc: with no page shown (a new window) the pill reads "Search or Enter URL..." after a magnifier.
    NSTextAttachment* glass = [[NSTextAttachment alloc] init];
    NSImage* g = [NSImage imageWithSystemSymbolName:@"magnifyingglass" accessibilityDescription:nil];
    glass.image = [g imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:11 weight:NSFontWeightMedium]];
    glass.bounds = NSMakeRect(0, -1, glass.image.size.width, glass.image.size.height);
    NSMutableAttributedString* ph = [[NSAttributedString attributedStringWithAttachment:glass] mutableCopy];
    [ph appendAttributedString:[[NSAttributedString alloc] initWithString:@"  Search or Enter URL..."]];
    [ph addAttributes:@{NSForegroundColorAttributeName : pillInk, NSFontAttributeName : _addressPillText.font} range:NSMakeRange(0, ph.length)];
    _addressPillText.placeholderAttributedString = ph;
  }
  _addressPillText.lineBreakMode = NSLineBreakByTruncatingTail;
  _addressPillText.frame = NSMakeRect(12, 9, _addressPill.bounds.size.width - 12 - 60, 18);
  [_addressPill addSubview:_addressPillText];
  // Arc's hover row (Omar's Arc 1.169 screenshot, Nov 11): this profile's pinned extensions, the puzzle (More) for
  // the rest, Copy URL, then the site control center. No Boost button: Arc keeps Boosts in the site control center
  // (V74). Developer Mode sites get Developer Tools at the far left. Laid out by layoutPillButtons.
  NSButton* (^pillButton)(NSString*, SEL, NSString*, NSString*) = ^NSButton*(NSString* symbol, SEL action, NSString* tip, NSString* ident) {
    NSButton* b = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:tip] target:self action:action];
    b.bordered = NO;
    b.toolTip = tip;
    b.identifier = ident;
    b.contentTintColor = pillInk;  // Arc draws them like the text
    b.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:14 weight:NSFontWeightMedium];
    b.frame = NSMakeRect(0, 4, 28, 28);
    b.tag = 90;  // site buttons: shown while the pointer is over the pill (updatePillButtons)
    [_addressPill addSubview:b];
    return b;
  };
  _extensionsButton = pillButton(@"puzzlepiece.extension", @selector(showExtensionPicker:), @"Extensions", @"more");
  _copyURLButton = pillButton(@"link", @selector(copyCurrentURL:), @"Copy URL", @"copy");
  // Arc's site control center icon: sliders in a rounded square.
  _siteControlsButton = pillButton([NSImage imageWithSystemSymbolName:@"slider.horizontal.2.square" accessibilityDescription:nil]
                                       ? @"slider.horizontal.2.square" : @"slider.horizontal.3",
                                   @selector(showSiteSettings:), @"Site Controls", @"site");
  // Arc's square is 16 px, as tall as the link icon's diagonal
  _siteControlsButton.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:17 weight:NSFontWeightMedium];
  _devToolsButton = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"hammer" accessibilityDescription:@"Developer Tools"]
                                       target:self action:@selector(toggleDevTools:)];
  _devToolsButton.bordered = NO;
  _devToolsButton.identifier = @"devtools";
  _devToolsButton.toolTip = @"Developer Tools (Developer Mode)";
  _devToolsButton.contentTintColor = NSColor.secondaryLabelColor;
  _devToolsButton.frame = NSMakeRect(0, 5, 26, 26);
  _devToolsButton.hidden = YES;
  [_addressPill addSubview:_devToolsButton];
  [sidebar addSubview:_addressPill];

  // Bottom bar, as in Arc: archive (Library) at the left, one icon per Space in the middle, "+" menu at the right.
  // Arc 1.177: 32 pt buttons 9 pt above the bottom (icons centred 25 pt up), the Library at x 8, "+" 40 pt in from the
  // right (x 188 at Arc's 228 pt sidebar).
  _spaceBar = [[NSView alloc] initWithFrame:NSMakeRect(0, 9, _sidebarWidth, 32)];
  NSButton* lib = [NSButton buttonWithImage:ArcLibraryIcon() target:self action:@selector(showLibrary:)];
  lib.bordered = NO;
  lib.toolTip = @"View Library";  // Arc 1.177's tip
  lib.contentTintColor = SidebarIconColor();
  lib.frame = NSMakeRect(8, 0, 32, 32);
  _libraryButton = lib;
  [_spaceBar addSubview:lib];
  NSButton* plus = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"plus" accessibilityDescription:@"New"]
                                      target:self action:@selector(showNewMenu:)];
  plus.bordered = NO;
  plus.toolTip = @"New Tab, Folder or Space";
  plus.contentTintColor = SidebarIconColor();
  plus.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:17.5 weight:NSFontWeightMedium];  // Arc: 14 pt
  plus.frame = NSMakeRect(_spaceBar.bounds.size.width - 40, 0, 32, 32);
  plus.autoresizingMask = NSViewMinXMargin;
  _plusButton = plus;
  [_spaceBar addSubview:plus];
  // From the Library icon's centre to the "+" button's centre, so the dots stay centred between them at any width.
  _spaceIcons = [[SpaceDotsView alloc] initWithFrame:NSMakeRect(NSMidX(lib.frame), 0, NSMidX(plus.frame) - NSMidX(lib.frame), 32)];
  _spaceIcons.owner = self;
  _spaceIcons.autoresizingMask = NSViewWidthSizable;  // follows the sidebar's width; it lays the dots out again
  _spaceBar.autoresizingMask = NSViewWidthSizable;
  [_spaceBar addSubview:_spaceIcons];
  [sidebar addSubview:_spaceBar];
  _libraryWatch = [[PointerWatchView alloc] initWithFrame:NSOffsetRect(lib.frame, 0, NSMinY(_spaceBar.frame))];
  __weak MainWindowController* weakLib = self;
  _libraryWatch.hovered = ^(BOOL inside) { [weakLib libraryButtonHovered:inside]; };
  [sidebar addSubview:_libraryWatch];
  _downloadBadge = [[DownloadRingView alloc] initWithFrame:NSZeroRect];
  _downloadBadge.hidden = YES;
  _downloadBadge.identifier = @"downloadBadge";
  [sidebar addSubview:_downloadBadge];
  [self rebuildSpaceBar];  // rebuildSpacePicker above ran before the bar existed

  PageDropView* pageDrop = [[PageDropView alloc] initWithFrame:NSMakeRect(_sidebarWidth, 0, bounds.size.width - _sidebarWidth,
                                                                           bounds.size.height)];
  pageDrop.owner = self;
  _content = pageDrop;
  _content.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  _content.wantsLayer = YES;
  _content.layer.cornerRadius = kCardRadius;
  _content.layer.masksToBounds = YES;
  [self applyCardFill];
  _cardEdge = [[CardEdgeView alloc] initWithFrame:_content.frame];
  _cardEdge.autoresizingMask = _content.autoresizingMask;  // follows the card on resize (windowDidResize re-syncs it too)
  _cardEdge.wantsLayer = YES;
  _cardEdge.card = _content;
  [root addSubview:_cardEdge];
  [root addSubview:_content];

  // Arc 1.177's toolbar (View > Show Toolbar, Shift+Cmd+D; shots/arc/2/toolbar-mode-*): a 32 pt bar that is the top of
  // the page card, #f3f3f3 with a #e2e2e2 line under it in light and dark alike; back / forward / reload (32 x 24)
  // centred 21 / 58 / 95 pt in; the site with a link icon, centred on the card (a click edits the full address);
  // Site Controls and Split View at the right.
  _toolbar = [[NSView alloc] initWithFrame:NSMakeRect(_sidebarWidth, bounds.size.height - kToolbarHeight,
                                                      bounds.size.width - _sidebarWidth, kToolbarHeight)];
  _toolbar.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
  _toolbar.wantsLayer = YES;
  _toolbar.layer.backgroundColor = [NSColor colorWithSRGBRed:0xf3 / 255.0 green:0xf3 / 255.0 blue:0xf3 / 255.0 alpha:1].CGColor;
  _toolbar.layer.maskedCorners = kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;  // the card's top corners
  _toolbar.layer.cornerCurve = kCACornerCurveContinuous;
  NSColor* barInk = [NSColor colorWithSRGBRed:0x61 / 255.0 green:0x61 / 255.0 blue:0x61 / 255.0 alpha:1];
  NSArray* buttons = @[ @[ @"arrow.left", @"goBack:", @"Go back  \u2318[" ], @[ @"arrow.right", @"goForward:", @"Go forward  \u2318]" ],
                        @[ @"arrow.clockwise", @"reloadPage:", @"Reload this page  \u2318R" ],
                        @[ @"slider.horizontal.3", @"showSiteSettings:", @"Site Controls" ],
                        @[ @"rectangle.split.2x1", @"addVerticalSplit:", @"Split View" ] ];
  for (NSArray* b in buttons) {
    NSButton* btn = [NavHoverButton buttonWithImage:[NSImage imageWithSystemSymbolName:b[0] accessibilityDescription:nil]
                                             target:self action:NSSelectorFromString(b[1])];
    btn.bordered = NO;
    btn.contentTintColor = barInk;
    btn.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightMedium];
    btn.toolTip = b[2];
    btn.frame = NSMakeRect(0, 4, 32, 24);  // placed by layoutContentArea
    btn.tag = 1;
    [_toolbar addSubview:btn];
  }
  _toolbarLinkIcon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"link" accessibilityDescription:nil]];
  _toolbarLinkIcon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:12 weight:NSFontWeightRegular];
  _toolbarLinkIcon.contentTintColor = barInk;
  [_toolbar addSubview:_toolbarLinkIcon];
  _toolbarDomain = [NSTextField labelWithString:@""];
  _toolbarDomain.font = [NSFont systemFontOfSize:13];
  _toolbarDomain.textColor = barInk;
  _toolbarDomain.alignment = NSTextAlignmentCenter;
  _toolbarDomain.lineBreakMode = NSLineBreakByTruncatingMiddle;
  [_toolbar addSubview:_toolbarDomain];
  NSClickGestureRecognizer* editURL = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(beginToolbarAddressEdit:)];
  [_toolbarDomain addGestureRecognizer:editURL];
  _address = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 4, 100, 24)];
  _address.bezelStyle = NSTextFieldRoundedBezel;
  _address.font = [NSFont systemFontOfSize:13];
  _address.lineBreakMode = NSLineBreakByTruncatingMiddle;
  _address.cell.scrollable = YES;
  _address.target = self;
  _address.action = @selector(addressEntered:);
  _address.delegate = self;
  _address.hidden = YES;  // shown while the address is being edited
  [_toolbar addSubview:_address];
  _toolbarLine = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(_toolbar.bounds), 1)];
  _toolbarLine.wantsLayer = YES;
  _toolbarLine.layer.backgroundColor = [NSColor colorWithSRGBRed:0xe2 / 255.0 green:0xe2 / 255.0 blue:0xe2 / 255.0 alpha:1].CGColor;
  _toolbarLine.autoresizingMask = NSViewWidthSizable;
  [_toolbar addSubview:_toolbarLine];
  _toolbar.hidden = YES;
  [root addSubview:_toolbar];
  if (!SettingBool(kSettingShowSpaceHeader)) [self applySpaceHeader:NO];
  // Arc: the sidebar's right edge resizes it. Above the sidebar and the page, over the gap between them.
  _sidebarEdge = [[SidebarEdgeView alloc] initWithFrame:NSZeroRect];
  _sidebarEdge.autoresizingMask = NSViewHeightSizable;
  __weak MainWindowController* weakEdgeOwner = self;
  _sidebarEdge.began = ^{
    MainWindowController* me = weakEdgeOwner;
    if (me) {
      me->_sidebarWidthAtDragStart = me->_sidebarWidth;
      me->_sidebarCollapsedByDrag = NO;
    }
  };
  _sidebarEdge.moved = ^(CGFloat dx) {
    MainWindowController* me = weakEdgeOwner;
    if (!me || me->_sidebarCollapsedByDrag) return;
    CGFloat w = me->_sidebarWidthAtDragStart + dx;
    if (w < kSidebarMinWidth - 60 && !me.sidebarHidden) {  // Arc: dragging well past the minimum collapses it (Cmd+S)
      me->_sidebarCollapsedByDrag = YES;
      [me setSidebarWidth:me->_sidebarWidthAtDragStart];  // it comes back at the width it had
      [me toggleSidebar:nil];
      return;
    }
    if (fabs(w - kSidebarDefaultWidth) < 5) w = kSidebarDefaultWidth;  // Arc snaps to its default width
    [me setSidebarWidth:w];
  };
  _sidebarEdge.ended = ^{ [weakEdgeOwner saveSidebarWidth]; };
  [root addSubview:_sidebarEdge positioned:NSWindowAbove relativeTo:nil];
  [self layoutContentArea];

  [self reloadSidebar];
}

// Sidebar column, top down (Arc): pill 46-82; Favorites grid from 90; Space title 8 below the grid; tabs after it,
// down to the bottom bar (or the media bar above it).
- (void)layoutSidebar {
  // Arc 1.177: everything in the sidebar is 8 pt in on both sides (212 pt rows, pill and Favorites at 228).
  CGFloat H = _sidebar.bounds.size.height, w = NSWidth(_sidebar.bounds) - 16;
  CGFloat gridH = [_favGrid heightForWidth:w];
  _favGrid.hidden = gridH == 0;
  // Arc 1.177 with the toolbar shown: no address pill or back / forward / reload in the sidebar; what was under the
  // pill moves up 46 pt (shots/arc/2/toolbar-mode-light.png).
  BOOL lean = _toolbar && SettingBool(kSettingShowToolbar) && !_focusMode && !_pageFullscreen;
  CGFloat up = lean ? 46 : 0;
  _favGrid.frame = NSMakeRect(8, H - 90 + up - gridH, w, gridH);
  CGFloat below = (gridH ? 90 + gridH : 82) - up;
  // Arc 1.177 (sidebar-whole-*): the title row 11 pt under the Favorites, 36 tall; the first row's middle one row (41 pt)
  // under its middle (the list's first pill sits 26.5 pt down the list).
  _spaceHeader.frame = NSMakeRect(8, H - below - 11 - 36, w, 36);
  CGFloat top = _spaceHeader.hidden ? below + 8 : below + 11 + 18 + 41 - 26.5;
  // The mini player's full height: under the pointer it grows to two rows, and the list ends above it. (The list
  // sits above the card, so a row of the card under the list's frame lost its clicks: reopen and X did nothing.)
  CGFloat bottom = _mediaBar.hidden ? 48 : 52 + MAX(kMediaCardHeight, NSHeight(_mediaBar.frame)) + 4;  // above Arc's bottom row
  NSRect mf = _meetingBar.frame;
  mf.origin.y = bottom + 2;
  _meetingBar.frame = mf;
  if (!_meetingBar.hidden) bottom += 40;
  NSRect uf = _updateBanner.frame;
  uf.origin.y = bottom + 2;
  _updateBanner.frame = uf;
  if (!_updateBanner.hidden) bottom += 40;
  _sidebarScroll.frame = NSMakeRect(8, bottom, w, MAX(0, H - top - bottom));
  // The rows follow the sidebar's width (Arc: 212 pt pills at 228); the column otherwise keeps its first width.
  if (fabs(NSWidth(_outline.frame) - w) > 0.5) [_outline setFrameSize:NSMakeSize(w, NSHeight(_outline.frame))];
  // The column is capped at the list's width: the table's own autoresizing grew it back to the sidebar's full width.
  NSTableColumn* listColumn = _outline.outlineTableColumn;
  if (listColumn && (fabs(listColumn.width - w) > 0.5 || fabs(listColumn.maxWidth - w) > 0.5)) {
    listColumn.maxWidth = w;
    listColumn.width = w;
    [_outline tile];
  }
  // The Library takes the place of Favorites, the Space title and the tabs, between the address pill and the bars.
  // Arc 1.177: the Library takes the whole (wider) sidebar: its rail and list, no address pill, top buttons or bottom
  // row; only the window buttons and an Exit Library button at the bottom left.
  _library.hidden = !_libraryShown;
  if (_libraryShown) {
    _library.frame = NSMakeRect(0, 0, NSWidth(_sidebar.bounds), H);
    _favGrid.hidden = YES;
    if (_library.superview == _sidebar) [_sidebar addSubview:_library positioned:NSWindowAbove relativeTo:nil];
  }
  _sidebarScroll.hidden = _libraryShown;
  _spaceHeader.alphaValue = _libraryShown ? 0 : 1;
  _addressPill.hidden = _libraryShown;
  _sidebarNav.hidden = _libraryShown;
  _spaceBar.hidden = _libraryShown;
  _mediaBar.alphaValue = _libraryShown ? 0 : 1;  // under the Library (it covers the sidebar)
  if (_libraryShown && !_libraryExit) {
    _libraryExit = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"arrow.left" accessibilityDescription:@"Exit Library"]
                                      target:self
                                      action:@selector(exitLibrary:)];
    _libraryExit.bordered = NO;
    _libraryExit.wantsLayer = YES;
    _libraryExit.layer.cornerRadius = 7;
    _libraryExit.toolTip = @"Exit Library";
    _libraryExit.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightSemibold];
    [_sidebar addSubview:_libraryExit];
  }
  if (_libraryExit) {
    _libraryExit.frame = NSMakeRect(9, 11, 28, 28);  // Arc: 28 x 28, 9 pt in, 11 pt up
    _libraryExit.hidden = !_libraryShown;
    if (_libraryShown) [_sidebar addSubview:_libraryExit positioned:NSWindowAbove relativeTo:nil];
  }
  // Arc's "Create a Space" takes the whole sidebar under the top bar: no address pill, Favorites, title or tabs.
  BOOL creating = _newSpacePanel && !_newSpacePanel.hidden;
  _addressPill.hidden = creating || _libraryShown || lean;
  [self layoutNavButtons];
  if (creating) {
    _newSpacePanel.frame = NSMakeRect(8, 42, w, MAX(0, H - 40 - 42));
    _favGrid.hidden = _sidebarScroll.hidden = _library.hidden = YES;
    _spaceHeader.alphaValue = 0;
  }
}

- (void)updateFavoritesGrid {
  NSMutableArray* items = [NSMutableArray array];
  for (ArcItem* f in _space.favorites.children)
    if (f.url.length && !f.isFolder) [items addObject:f];
  _favGrid.items = items;
  BOOL hint = !SettingBool(kSettingFavoritesHintDismissed) && !_incognito;
  if (_favGrid.showsEmptyHint != hint) {
    _favGrid.showsEmptyHint = hint;
    _favGrid.needsDisplay = YES;
  }
  [self layoutSidebar];
}

// Arc's default theme when a Space has no colour of its own: deep indigo in dark mode (top #120C39 to #140D40).
- (BOOL)usingDefaultTheme { return _space.themeColors.count == 0 && IsDark(self.window.contentView); }

// Arc lines the window buttons up with the sidebar icons (centres 19.5 / 42.5 / 66, 23.5 pt down).
- (void)positionWindowButtons {
  NSWindow* win = self.window;
  if (win.styleMask & NSWindowStyleMaskFullScreen) return;
  NSButton* close = [win standardWindowButton:NSWindowCloseButton];
  NSView* container = close.superview.superview;
  if (!container) return;
  [self watchWindowButtons:container];
  _placingWindowButtons = YES;
  CGFloat h = [self sidebarCollapsed] && !_sidebarPeeking ? kToolbarHeight : 47;
  // Arc: the window buttons go with the sidebar and come back with it (or with the toolbar); never in focus mode.
  BOOL hideButtons = _focusMode || _pageFullscreen || (_sidebar.hidden && !_sidebarPeeking && _toolbar.hidden);
  for (NSWindowButton k : {NSWindowCloseButton, NSWindowMiniaturizeButton, NSWindowZoomButton})
    [win standardWindowButton:k].hidden = hideButtons;
  NSRect cf = container.frame;
  cf.size.height = h;
  cf.origin.y = win.frame.size.height - h;
  if (!NSEqualRects(cf, container.frame)) container.frame = cf;
  CGFloat xs[3] = {13, 36, 59};
  // The floating sidebar sits 6 pt in from the window's left and top edges, its top row with it: the buttons move
  // with it, as in Arc (shots/arc/2/sidebar-hidden-edge-hover-*).
  CGFloat dx = _sidebarPeeking ? 6 : 0, dy = _sidebarPeeking ? 6 : 0;
  NSWindowButton kinds[3] = {NSWindowCloseButton, NSWindowMiniaturizeButton, NSWindowZoomButton};
  for (int i = 0; i < 3; ++i) {
    NSButton* b = [win standardWindowButton:kinds[i]];
    NSRect f = b.frame;
    f.origin.x = xs[i] + dx;
    f.origin.y = round((h - f.size.height) / 2) - dy;
    if (!NSEqualRects(f, b.frame)) b.frame = f;
  }
  _placingWindowButtons = NO;
}
// AppKit lays the title bar out again by itself (an appearance change such as macOS turning dark at sunset, a sheet,
// a title bar refresh), putting the buttons back at its own spots until the window next became main. Watch the
// container and the buttons and put them back on the next run-loop turn (V73). A burst limit keeps a layout fight
// from spinning.
- (void)watchWindowButtons:(NSView*)container {
  if (_watchedTitlebar == container) return;
  NSNotificationCenter* nc = NSNotificationCenter.defaultCenter;
  if (_watchedTitlebar) [nc removeObserver:self name:NSViewFrameDidChangeNotification object:nil];
  _watchedTitlebar = container;
  NSMutableArray<NSView*>* views = [NSMutableArray arrayWithObject:container];
  for (NSWindowButton k : {NSWindowCloseButton, NSWindowMiniaturizeButton, NSWindowZoomButton})
    if (NSButton* b = [self.window standardWindowButton:k]) [views addObject:b];
  for (NSView* v in views) {
    v.postsFrameChangedNotifications = YES;
    [nc addObserver:self selector:@selector(windowButtonsMoved:) name:NSViewFrameDidChangeNotification object:v];
  }
}
- (void)windowButtonsMoved:(NSNotification*)note {
  if (_placingWindowButtons || _windowButtonsFixPending) return;
  CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
  if (now - _windowButtonsFixWindow > 1) {
    _windowButtonsFixWindow = now;
    _windowButtonsFixCount = 0;
  }
  if (++_windowButtonsFixCount > 30) return;  // more than 30 a second: AppKit keeps moving them; stop fighting
  _windowButtonsFixPending = YES;
  __weak MainWindowController* weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    MainWindowController* me = weakSelf;
    if (!me) return;
    me->_windowButtonsFixPending = NO;
    [me positionWindowButtons];
  });
}
- (NSRect)windowButtonFrame {  // tests: the close button, in window coordinates
  NSButton* close = [self.window standardWindowButton:NSWindowCloseButton];
  return [close convertRect:close.bounds toView:nil];
}
- (void)windowDidEndLiveResize:(NSNotification*)note { [self positionWindowButtons]; }
- (void)windowDidBecomeMain:(NSNotification*)note {
  if (note.object == self.window) gFrontWindow = self;
  [self positionWindowButtons];
  [self applyWindowActive];
}

- (void)reloadSidebar {
  [_outline reloadData];
  [self updateFavoritesGrid];
  if (!_space) return;
  if (_space.pinnedCollapsed) [_outline collapseItem:_space.pinned];
  else [_outline expandItem:_space.pinned];
  [_outline expandItem:_space.unpinned];
  [self updateSpaceHeaderChevron];
}

- (void)spaceChanged:(id)sender {
  ArcSpace* picked = _spacePicker.selectedItem.representedObject;
  if (picked) [self switchToSpace:picked];
}

class BlockDeleteCookies : public CefDeleteCookiesCallback {
 public:
  explicit BlockDeleteCookies(void (^done)(int)) : done_([done copy]) {}
  void OnComplete(int n) override {
    void (^done)(int) = done_;
    if (done) dispatch_async(dispatch_get_main_queue(), ^{ done(n); });
  }
 private:
  void (^done_)(int);
  IMPLEMENT_REFCOUNTING(BlockDeleteCookies);
};

// Visits every cookie, collects those matching `match`; when the visit ends, deletes them one by one
// through DeleteCookies (which reports completion) if `remove`, then reports the count on the main queue.
class MatchCookieVisitor : public CefCookieVisitor {
 public:
  MatchCookieVisitor(CefRefPtr<CefCookieManager> mgr, std::function<bool(const CefCookie&)> match, bool remove,
                     void (^done)(NSUInteger))
      : mgr_(mgr), match_(std::move(match)), remove_(remove), done_([done copy]) {}
  ~MatchCookieVisitor() override {
    auto hits = std::make_shared<std::vector<std::pair<std::string, std::string>>>(std::move(hits_));
    void (^done)(NSUInteger) = done_;
    CefRefPtr<CefCookieManager> mgr = mgr_;
    BOOL remove = remove_;
    dispatch_async(dispatch_get_main_queue(), ^{
      NSUInteger n = hits->size();
      if (!remove || hits->empty()) {
        if (done) done(n);
        return;
      }
      dispatch_group_t g = dispatch_group_create();
      for (auto& h : *hits) {
        dispatch_group_enter(g);
        std::string dbgUrl = h.first, dbgName = h.second;
        if (!mgr->DeleteCookies(h.first, h.second, new BlockDeleteCookies(^(int deleted) {
              if (getenv("NOTARC_COOKIE_DEBUG"))
                fprintf(stderr, "COOKIE-DEL %s %s -> %d\n", dbgUrl.c_str(), dbgName.c_str(), deleted);
              dispatch_group_leave(g);
            })))
          dispatch_group_leave(g);
      }
      dispatch_group_notify(g, dispatch_get_main_queue(), ^{
        if (done) done(n);
      });
    });
  }
  bool Visit(const CefCookie& c, int, int, bool&) override {
    if (getenv("NOTARC_COOKIE_DEBUG") && CefString(&c.name).ToString().rfind("nt_", 0) == 0)
      fprintf(stderr, "COOKIE-SEEN %s domain=%s path=%s match=%d\n", CefString(&c.name).ToString().c_str(),
              CefString(&c.domain).ToString().c_str(), CefString(&c.path).ToString().c_str(), (int)match_(c));
    if (match_(c)) {
      std::string d = CefString(&c.domain).ToString();
      if (!d.empty() && d[0] == '.') d = d.substr(1);
      std::string url = (c.secure ? "https://" : "http://") + d + CefString(&c.path).ToString();
      hits_.emplace_back(url, CefString(&c.name).ToString());
    }
    return true;
  }
 private:
  CefRefPtr<CefCookieManager> mgr_;
  std::function<bool(const CefCookie&)> match_;
  bool remove_;
  void (^done_)(NSUInteger);
  std::vector<std::pair<std::string, std::string>> hits_;
  IMPLEMENT_REFCOUNTING(MatchCookieVisitor);
};

class BlockCompletion : public CefCompletionCallback {
 public:
  explicit BlockCompletion(void (^done)(void)) : done_([done copy]) {}
  void OnComplete() override {
    void (^done)(void) = done_;
    if (done) dispatch_async(dispatch_get_main_queue(), done);
  }
 private:
  void (^done_)(void);
  IMPLEMENT_REFCOUNTING(BlockCompletion);
};

class BlockSetCookie : public CefSetCookieCallback {
 public:
  explicit BlockSetCookie(void (^done)(void)) : done_([done copy]) {}
  void OnComplete(bool ok) override {
    if (getenv("NOTARC_COOKIE_DEBUG")) fprintf(stderr, "COOKIE-SET ok=%d\n", ok);
    void (^done)(void) = done_;
    if (done) dispatch_async(dispatch_get_main_queue(), done);
  }
 private:
  void (^done_)(void);
  IMPLEMENT_REFCOUNTING(BlockSetCookie);
};

static double CookieCreatedUnix(const CefCookie& c) {
  return c.creation.val / 1e6 - 11644473600.0;  // microseconds since 1601 -> seconds since 1970
}

static std::string HostOf(const std::string& url) {
  NSURL* u = [NSURL URLWithString:[NSString stringWithUTF8String:url.c_str()]];
  return u.host.lowercaseString.UTF8String ?: "";
}

// Cookie domain ".example.com" or "example.com" belongs to host "www.example.com" / "example.com".
static bool CookieBelongsToHost(const CefCookie& c, const std::string& host) {
  std::string d = CefString(&c.domain).ToString();
  if (!d.empty() && d[0] == '.') d = d.substr(1);
  if (d.empty() || host.empty()) return false;
  if (host == d) return true;
  return host.size() > d.size() && host.compare(host.size() - d.size(), d.size(), d) == 0 &&
         host[host.size() - d.size() - 1] == '.';
}

NSString* CleanLinkURL(NSString* url) {
  NSURLComponents* c = [NSURLComponents componentsWithString:url ?: @""];
  if (!c || !c.queryItems.count) return url;
  static NSSet* exact = [NSSet setWithArray:@[
    @"fbclid", @"gclid", @"gclsrc", @"dclid", @"gbraid", @"wbraid", @"msclkid", @"mc_cid", @"mc_eid", @"igshid",
    @"yclid", @"twclid", @"ttclid", @"li_fat_id", @"_hsenc", @"_hsmi", @"mkt_tok", @"vero_id", @"oly_anon_id",
    @"oly_enc_id", @"rb_clickid", @"s_cid", @"ref_src", @"ref_url", @"si", @"__s", @"_ga", @"_gl", @"spm"
  ]];
  NSMutableArray* kept = [NSMutableArray array];
  for (NSURLQueryItem* q in c.queryItems) {
    NSString* n = q.name.lowercaseString;
    if ([n hasPrefix:@"utm_"] || [n hasPrefix:@"pk_"] || [exact containsObject:n]) continue;
    [kept addObject:q];
  }
  if (kept.count == c.queryItems.count) return url;
  c.queryItems = kept.count ? kept : nil;
  return c.string ?: url;
}

// One isolated browser profile per Arc Space (cookies, storage), keyed by Arc's profile name.
- (BOOL)contextIsReady:(NSString*)profile {
  if (gMainWindow && gMainWindow != self) return [gMainWindow contextIsReady:profile];
  if ([profile isEqualToString:kIncognitoProfile]) return _incognitoContext && _incognitoReady;
  return _readyContexts.count(profile.UTF8String) > 0;
}

- (CefRefPtr<CefRequestContext>)contextForSpace:(ArcSpace*)space {
  // In memory only, shared by the incognito windows (whichever window asks for an incognito Space's profile).
  if (_incognito || [space.spaceID hasPrefix:@"incognito-"]) return [gMainWindow ?: self incognitoContext];
  if (gMainWindow && gMainWindow != self) return [gMainWindow contextForSpace:space];
  std::string key = space.profileDirectory.UTF8String;
  auto it = _contexts.find(key);
  if (it != _contexts.end()) return it->second;
  NSString* support =
      [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject
          stringByAppendingPathComponent:@"NotArc"];
  // Chrome-style CEF only accepts profile dirs that are direct children of root_cache_path.
  NSString* name = [(self.selfTestProfiles ? @"SelfTest Space " : @"Space ") stringByAppendingString:space.profileDirectory];
  NSString* path = [support stringByAppendingPathComponent:name];
  [[NSFileManager defaultManager] createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil];
  CefRequestContextSettings settings;
  CefString(&settings.cache_path) = path.UTF8String;
  settings.persist_session_cookies = true;  // session-only logins survive a restart (Arc does the same)
  __weak MainWindowController* weakSelf = self;
  NSString* profile = space.profileDirectory;
  CefRefPtr<CefRequestContext> ctx = CefRequestContext::CreateContext(
      settings, new SpaceContextHandler([weakSelf, profile]() { [weakSelf contextReady:profile]; }));
  _contexts[key] = ctx;
  return ctx;
}

// First time a Space's profile starts: copy that Arc profile's logins (cookies) in, then open tabs.
// A marker file in the profile makes this one-time, so later Arc changes never overwrite ours.
// View > Appearance (Arc: "Websites, Easels, and Notes will use:" Automatic, Light or Dark): the colour scheme pages
// see (prefers-color-scheme) in every profile. 0 Automatic follows macOS, 1 Light, 2 Dark.
NSInteger WebAppearanceMode() {
  NSInteger m = [SettingObject(@"webAppearance") integerValue];
  return m >= 0 && m <= 2 ? m : 0;
}
static void ApplyWebAppearance(CefRefPtr<CefRequestContext> ctx) {
  if (!ctx) return;
  NSInteger m = WebAppearanceMode();
  ctx->SetChromeColorScheme(m == 1 ? CEF_COLOR_VARIANT_LIGHT : m == 2 ? CEF_COLOR_VARIANT_DARK : CEF_COLOR_VARIANT_SYSTEM, 0);
}
- (void)applyWebAppearanceToAll {
  MainWindowController* main = gMainWindow ?: self;
  for (auto& kv : main->_contexts) ApplyWebAppearance(kv.second);
  ApplyWebAppearance(CefRequestContext::GetGlobalContext());
  for (NSWindow* win in NSApp.windows)
    if ([win.delegate isKindOfClass:MainWindowController.class]) {
      MainWindowController* c = (MainWindowController*)win.delegate;
      std::vector<int> ids;
      for (auto& kv : c->_browsers) ids.push_back(kv.first);
      for (int bid : ids) [c applyWebAppearanceToBrowser:bid];
    }
}

- (void)contextReady:(NSString*)profile {
  CefRefPtr<CefRequestContext> ctx = _contexts[profile.UTF8String];
  ApplyWebAppearance(ctx);
  NSString* marker = [[NSString stringWithUTF8String:ctx->GetCachePath().ToString().c_str()]
      stringByAppendingPathComponent:@"ArcCookiesImported"];
  if (!self.selfTestProfiles && ![[NSFileManager defaultManager] fileExistsAtPath:marker]) {
    __weak MainWindowController* weakSelf = self;
    [self importArcCookiesForProfile:profile context:ctx done:^(NSUInteger read, int ok) {
      std::fprintf(stderr, "imported %d/%lu Arc cookies into %s\n", ok, (unsigned long)read, profile.UTF8String);
      if (read > 0)
        [[NSString stringWithFormat:@"%d of %lu\n", ok, (unsigned long)read] writeToFile:marker atomically:YES
                                                                                  encoding:NSUTF8StringEncoding error:nil];
      [weakSelf openPendingTabsForProfile:profile];
    }];
    return;
  }
  [self openPendingTabsForProfile:profile];
}

- (void)importArcCookiesForProfile:(NSString*)profile
                           context:(CefRefPtr<CefRequestContext>)ctx
                              done:(void (^)(NSUInteger read, int ok))done {
  // The Keychain read can block for many seconds (securityd / access prompt). Do it and the
  // SQLite decrypt on a background queue; only the CEF calls happen back on the main thread.
  __weak MainWindowController* weakSelf = self;
  NSString* userData = [ArcDataDirectory() stringByAppendingPathComponent:@"User Data"];
  dispatch_async(ArcImportQueue(), ^{
    NSError* error = nil;
    NSData* key = ArcImportKey(&error);
    NSArray<ArcCookie*>* cookies =
        key ? ArcReadCookies(ArcCookieDBPathIn(userData, profile), key, nullptr, &error) : nil;
    dispatch_async(dispatch_get_main_queue(), ^{
      if (!cookies.count && error)
        std::fprintf(stderr, "Arc cookie import skipped for %s: %s\n", profile.UTF8String,
                     error.localizedDescription.UTF8String);
      [weakSelf setArcCookies:cookies context:ctx done:done];
    });
  });
}

// Sets each cookie through the Space's own CEF cookie manager, which stores it encrypted with NotArc's own key.
// A cookie that's already there (same name, domain and path) is replaced by Arc's newer copy.
- (void)setArcCookies:(NSArray<ArcCookie*>*)cookies
              context:(CefRefPtr<CefRequestContext>)ctx
                 done:(void (^)(NSUInteger read, int ok))done {
  CefRefPtr<CefCookieManager> manager = ctx ? ctx->GetCookieManager(nullptr) : nullptr;
  if (!cookies.count || !manager) {
    done(cookies.count, 0);
    return;
  }
  NSUInteger count = cookies.count;
  void (^finish)(NSUInteger, int) = [done copy];
  CefRefPtr<CookieImportCallback> cb = new CookieImportCallback(static_cast<int>(count), [finish, count, manager](int ok) {
    manager->FlushStore(nullptr);
    dispatch_async(dispatch_get_main_queue(), ^{ finish(count, ok); });
  });
  for (ArcCookie* c in cookies) {
    NSString* host = [c.host hasPrefix:@"."] ? [c.host substringFromIndex:1] : c.host;
    NSString* url = [NSString stringWithFormat:@"%@://%@%@", c.secure ? @"https" : @"http", host, c.path.length ? c.path : @"/"];
    CefCookie cookie;
    CefString(&cookie.name) = c.name.UTF8String;
    CefString(&cookie.value) = c.value.UTF8String;
    if ([c.host hasPrefix:@"."]) CefString(&cookie.domain) = c.host.UTF8String;  // else host-only
    CefString(&cookie.path) = (c.path.length ? c.path : @"/").UTF8String;
    cookie.secure = c.secure;
    cookie.httponly = c.httpOnly;
    cookie.has_expires = c.hasExpires;
    cookie.expires.val = c.expiresUTC;
    cookie.creation.val = c.creationUTC;
    cookie.last_access.val = c.lastAccessUTC;
    cookie.same_site = SameSiteFromChromiumDB(c.sameSite);
    cookie.priority = c.priority == 0 ? CEF_COOKIE_PRIORITY_LOW
                                      : (c.priority == 2 ? CEF_COOKIE_PRIORITY_HIGH : CEF_COOKIE_PRIORITY_MEDIUM);
    if (!manager->SetCookie(url.UTF8String, cookie, cb)) cb->OnComplete(false);
  }
}

// Import Everything from Arc: every Space profile's Arc cookies (its logins), copied again even if they came over
// before, so sessions Arc renewed since then work here too. Waits for each Space's profile to start. Reports, per
// profile, what was copied and, in plain words, anything that went wrong.
- (void)importArcCookiesFromUserData:(NSString*)userData key:(NSData*)key done:(void (^)(NSDictionary* report))done {
  void (^finish)(NSDictionary*) = [done copy];
  NSMutableArray<ArcSpace*>* spaces = [NSMutableArray array];
  NSMutableSet* seen = [NSMutableSet set];
  for (ArcSpace* s in _spaces) {
    NSString* p = s.profileDirectory.length ? s.profileDirectory : @"Default";
    if ([seen containsObject:p]) continue;
    [seen addObject:p];
    [spaces addObject:s];
  }
  NSMutableDictionary* report =
      [@{@"read" : @0, @"set" : @0, @"profiles" : @0, @"expired" : @0, @"locked" : @0, @"errors" : [NSMutableArray array]} mutableCopy];
  if (!key) {
    [report[@"errors"] addObject:@"macOS didn't give NotArc Arc's key, so no logins could be copied"];
    finish(report);
    return;
  }
  __weak MainWindowController* weakSelf = self;
  __block void (^step)(NSUInteger);
  void (^next)(NSUInteger) = ^(NSUInteger i) {
    MainWindowController* me = weakSelf;
    if (!me || i >= spaces.count) {
      // Break the step -> block -> step cycle later: clearing it now would free this block (and what it holds)
      // while it is still running.
      dispatch_async(dispatch_get_main_queue(), ^{ step = nil; });
      finish(report);
      return;
    }
    ArcSpace* space = spaces[i];
    NSString* profile = space.profileDirectory.length ? space.profileDirectory : @"Default";
    NSString* label = space.title.length ? space.title : profile;
    CefRefPtr<CefRequestContext> ctx = [me contextForSpace:space];
    __block int waited = 0;
    __block void (^whenReady)(void);
    void (^ready)(void) = ^{
      MainWindowController* me2 = weakSelf;
      if (!me2) return;
      if (![me2 contextIsReady:profile] && waited++ < 120) {  // up to 30 s for the profile to start
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), dispatch_get_main_queue(), whenReady);
        return;
      }
      dispatch_async(dispatch_get_main_queue(), ^{ whenReady = nil; });  // same: not while this block runs
      dispatch_async(ArcImportQueue(), ^{
        NSError* error = nil;
        ArcCookieStats st = {0, 0, 0};
        NSArray<ArcCookie*>* cookies = ArcReadCookies(ArcCookieDBPathIn(userData, profile), key, &st, &error);
        dispatch_async(dispatch_get_main_queue(), ^{
          report[@"profiles"] = @([report[@"profiles"] intValue] + 1);
          report[@"expired"] = @([report[@"expired"] unsignedIntegerValue] + st.expired);
          report[@"locked"] = @([report[@"locked"] unsignedIntegerValue] + st.undecryptable);
          if (!cookies.count) {
            if (error) [report[@"errors"] addObject:[NSString stringWithFormat:@"%@: %@", label, error.localizedDescription]];
            if (step) step(i + 1);
            return;
          }
          [weakSelf setArcCookies:cookies context:ctx done:^(NSUInteger read, int ok) {
            report[@"read"] = @([report[@"read"] unsignedIntegerValue] + read);
            report[@"set"] = @([report[@"set"] unsignedIntegerValue] + (NSUInteger)ok);
            if ((NSUInteger)ok < read)
              [report[@"errors"] addObject:[NSString stringWithFormat:@"%@: %lu of %lu logins weren't accepted by NotArc's "
                                                                     @"cookie store", label, (unsigned long)(read - ok),
                                                                     (unsigned long)read]];
            NSString* marker = [[NSString stringWithUTF8String:ctx->GetCachePath().ToString().c_str()]
                stringByAppendingPathComponent:@"ArcCookiesImported"];
            [[NSString stringWithFormat:@"%d of %lu\n", ok, (unsigned long)read] writeToFile:marker atomically:YES
                                                                                    encoding:NSUTF8StringEncoding error:nil];
            if (step) step(i + 1);
          }];
        });
      });
    };
    whenReady = ready;
    if (!ctx) {
      [report[@"errors"] addObject:[NSString stringWithFormat:@"%@: its profile couldn't start", label]];
      step(i + 1);
      return;
    }
    ready();
  };
  step = next;
  next(0);
}

- (void)openPendingTabsForProfile:(NSString*)profile {
  _readyContexts.insert(profile.UTF8String);
  NSArray<ArcItem*>* pending = _pendingTabs[profile];
  [_pendingTabs removeObjectForKey:profile];
  for (ArcItem* item in pending) {
    [self ensureBrowserForItem:item];
    if (item == _shown) [self showItem:item];
  }
}

- (ArcSpace*)spaceOwningItem:(ArcItem*)item {
  if ([_space.allTabs containsObject:item]) return _space;
  for (ArcSpace* s in _spaces)
    if ([s.allTabs containsObject:item]) return s;
  return _space;
}

// Must run after CefInitialize, on the main (CEF UI) thread.
// Two-finger swipe back/forward, as in Arc and Safari: a horizontal trackpad swipe that starts over the page
// tracks with an arrow at the page edge and navigates when released past the threshold. Follows the macOS
// "Swipe between pages" setting. Returns -1 back, 1 forward, 0 not a swipe (tests use this directly).
NSInteger SwipeDirectionForScroll(CGFloat dx, CGFloat dy, BOOL precise, BOOL began) {
  if (!precise || !began) return 0;
  if (fabs(dx) < 2 || fabs(dx) < fabs(dy) * 2) return 0;  // mostly horizontal
  return dx > 0 ? -1 : 1;  // fingers moving right = back (natural scrolling direction of history)
}

// Read on every link from another app (rare), so rule edits apply immediately.
- (LinkRouting*)linkRouting {
  NSString* path = self.linkRoutingPath;
  if (!path) return nil;
  LinkRouting* lr = [LinkRouting loadFrom:path];
  if (!lr) {  // first launch: Arc's rules, read-only
    lr = [LinkRouting fromArcFile:[ArcDataDirectory() stringByAppendingPathComponent:@"StorableLinkRouting.json"]];
    if (!lr) {
      lr = [LinkRouting new];
      lr.rules = @[];
      lr.defaultDestination = SettingBool(kSettingExternalLinksLittle) ? @"little" : @"space";
    }
    [lr saveTo:path];
  }
  // Before Nov 2026, links that matched no rule opened in a Little window (Arc's default, copied with Arc's rules).
  // Omar wants them as a tab in the front window: switch that default once; a choice made later in Air Traffic
  // Control stays.
  if (!SettingBool(kSettingLinksAsTabsMigrated)) {
    SettingSetBool(kSettingLinksAsTabsMigrated, YES);
    if ([lr.defaultDestination isEqualToString:@"little"]) {
      lr.defaultDestination = @"space";
      lr.defaultSpaceID = nil;
      [lr saveTo:path];
    }
  }
  return lr;
}

// The window a link from another app opens in: the browser window you were last using (Arc does the same), else the
// frontmost one, else the main one. NotArc is usually in the background then, so it can't just ask for the main window.
+ (MainWindowController*)windowForExternalLinks {
  MainWindowController* last = gFrontWindow;
  if (last && [gWindows containsObject:last] && !last->_closing && last.window.isVisible) return last;
  for (NSWindow* win in NSApp.orderedWindows)
    for (MainWindowController* w in gWindows)
      if (w.window == win && !w->_closing) return w;
  return gMainWindow;
}

- (NSString*)routeExternalLink:(NSString*)url sourceApp:(NSString*)bundleID {
  LinkRouting* lr = [self linkRouting];
  LinkRule* rule = [lr ruleForURL:url sourceApp:bundleID];
  NSString* to = rule ? rule.destination : (lr.defaultDestination ?: (SettingBool(kSettingExternalLinksLittle) ? @"little" : @"space"));
  NSString* spaceID = rule ? rule.spaceID : lr.defaultSpaceID;
  if ([to isEqualToString:@"little"]) {
    [self openLittleWindow:url];
    return @"little";
  }
  ArcSpace* target = _space;  // "most recent Space" = the one in front
  for (ArcSpace* s in _spaces) if (spaceID && [s.spaceID isEqualToString:spaceID]) target = s;
  if (target != _space) [self switchToSpace:target];
  [self openInNewTab:url];
  if (!self.selfTestProfiles) {  // a link from another app brings its window forward, even from the Dock
    if (self.window.miniaturized) [self.window deminiaturize:nil];
    [self.window makeKeyAndOrderFront:nil];
  }
  return target.title ?: @"";
}

- (NSWindowController*)airTrafficControlEditor {
  static NSMutableDictionary<NSString*, LinkRoutingEditor*>* editors;
  if (!editors) editors = [NSMutableDictionary dictionary];
  NSString* path = self.linkRoutingPath;
  if (!path) return nil;
  [self linkRouting];  // first time: seed from Arc
  NSMutableArray* spaces = [NSMutableArray array];
  for (ArcSpace* s in _spaces) if (s.spaceID.length) [spaces addObject:@[ s.spaceID, s.title ?: @"Space" ]];
  LinkRoutingEditor* e = [[LinkRoutingEditor alloc] initWithPath:path spaces:spaces];  // fresh: Spaces may have changed
  editors[path] = e;
  return e;
}

- (IBAction)showAirTrafficControl:(id)sender {
  NSWindowController* e = [self airTrafficControlEditor];
  [e showWindow:nil];
  [e.window makeKeyAndOrderFront:nil];
}

- (BOOL)swipeNavigationInstalled { return _swipeMonitor != nil; }

- (void)installSwipeNavigation {
  if (_swipeMonitor) return;
  __weak MainWindowController* weakSelf = self;
  _swipeMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskScrollWheel handler:^NSEvent*(NSEvent* e) {
    return [weakSelf handleSwipeScroll:e] ? nil : e;
  }];
}

// Arc: a two-finger swipe across the sidebar switches Spaces (#27): fingers moving left go to the next Space, right
// to the previous one, with the sidebar's slide. Returns NO at either end, like Arc (no wraparound).
- (BOOL)swipeSpacesBy:(NSInteger)step {
  NSInteger i = (NSInteger)[_spaces indexOfObject:_space] + step;
  if (!step || i < 0 || i >= (NSInteger)_spaces.count) return NO;
  [self selectSpaceAtIndex:(NSUInteger)i];
  return YES;
}
- (BOOL)handleSidebarSwipe:(NSEvent*)e {
  if (_sidebar.hidden || !NSPointInRect([_sidebar convertPoint:e.locationInWindow fromView:nil], _sidebar.bounds)) return NO;
  NSInteger dir = SwipeDirectionForScroll(e.scrollingDeltaX, e.scrollingDeltaY, e.hasPreciseScrollingDeltas,
                                          e.phase == NSEventPhaseBegan);
  NSInteger here = (NSInteger)[_spaces indexOfObject:_space], step = dir;  // dir -1 (fingers right) = previous Space
  if (!dir || here + step < 0 || here + step >= (NSInteger)_spaces.count) return NO;
  __block BOOL done = NO;
  [e trackSwipeEventWithOptions:NSEventSwipeTrackingLockDirection
       dampenAmountThresholdMin:dir < 0 ? 0 : -1
                            max:dir < 0 ? 1 : 0
                   usingHandler:^(CGFloat amount, NSEventPhase phase, BOOL complete, BOOL* stop) {
                     if (phase == NSEventPhaseEnded && !done && fabs(amount) >= 0.3) {
                       done = YES;
                       [self swipeSpacesBy:step];
                     }
                   }];
  return YES;
}

- (BOOL)handleSwipeScroll:(NSEvent*)e {
  if (e.window != self.window || !NSEvent.isSwipeTrackingFromScrollEventsEnabled || !_content) return NO;
  if ([self handleSidebarSwipe:e]) return YES;
  if (!NSPointInRect([_content convertPoint:e.locationInWindow fromView:nil], _content.bounds)) return NO;
  NSInteger dir = SwipeDirectionForScroll(e.scrollingDeltaX, e.scrollingDeltaY, e.hasPreciseScrollingDeltas,
                                          e.phase == NSEventPhaseBegan);
  if (!dir || (dir < 0 && ![self canGoBack]) || (dir > 0 && !([self currentBrowser] && [self currentBrowser]->CanGoForward()))) return NO;
  NSView* arrow = [self swipeArrow:dir];
  __block BOOL done = NO;
  [e trackSwipeEventWithOptions:NSEventSwipeTrackingLockDirection
       dampenAmountThresholdMin:dir < 0 ? 0 : -1
                            max:dir < 0 ? 1 : 0
                   usingHandler:^(CGFloat amount, NSEventPhase phase, BOOL complete, BOOL* stop) {
                     CGFloat a = fmin(1, fabs(amount));
                     arrow.alphaValue = a;
                     NSRect f = arrow.frame;
                     f.origin.x = dir < 0 ? -36 + 56 * a : self->_content.bounds.size.width - 20 - 56 * a;
                     arrow.frame = f;
                     if (phase == NSEventPhaseEnded && !done && fabs(amount) >= 0.5) {
                       done = YES;
                       dir < 0 ? [self goBack:nil] : [self goForward:nil];
                     }
                     if (complete) [arrow removeFromSuperview];
                   }];
  return YES;
}

- (NSView*)swipeArrow:(NSInteger)dir {
  [_swipeArrow removeFromSuperview];
  CGFloat s = 36, y = round(NSMidY(_content.bounds) - s / 2);
  NSImageView* v = [[NSImageView alloc] initWithFrame:NSMakeRect(dir < 0 ? -s : _content.bounds.size.width, y, s, s)];
  v.image = [NSImage imageWithSystemSymbolName:dir < 0 ? @"arrow.left" : @"arrow.right" accessibilityDescription:nil];
  v.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:15 weight:NSFontWeightSemibold];
  v.contentTintColor = NSColor.whiteColor;
  v.wantsLayer = YES;
  v.layer.backgroundColor = [NSColor colorWithWhite:0 alpha:0.55].CGColor;
  v.layer.cornerRadius = s / 2;
  v.alphaValue = 0;
  v.autoresizingMask = NSViewMinYMargin | NSViewMaxYMargin | (dir < 0 ? NSViewMaxXMargin : NSViewMinXMargin);
  [_content addSubview:v positioned:NSWindowAbove relativeTo:nil];
  _swipeArrow = v;
  return v;
}

- (void)createBrowsers {
  gMainWindow = self;
  if (!gWindows) gWindows = [NSMutableArray array];
  if (![gWindows containsObject:self]) [gWindows addObject:self];
  [self installSwipeNavigation];
  __weak MainWindowController* weakSelf = self;
  [self applyCalendarSetting];
  if (!_defaultsObserver)  // Settings checkbox for the meeting bar (#56)
    _defaultsObserver = [NSNotificationCenter.defaultCenter addObserverForName:NSUserDefaultsDidChangeNotification object:nil
                                                                         queue:NSOperationQueue.mainQueue
                                                                    usingBlock:^(NSNotification*) {
                                                                      MainWindowController* me = weakSelf;
                                                                      if (me && SettingBool(kSettingCalendar) != (me->_meetingTimer != nil))
                                                                        [me applyCalendarSetting];
                                                                    }];
  _client = new BrowserClient(
      [weakSelf](int browserId, const std::string& title) {
        [OwnerOf(browserId, weakSelf) browser:browserId title:[NSString stringWithUTF8String:title.c_str()] url:nil];
      },
      [weakSelf](int browserId, const std::string& url) {
        [OwnerOf(browserId, weakSelf) browser:browserId title:nil url:[NSString stringWithUTF8String:url.c_str()]];
      });
  _client->set_focus_callback([weakSelf](int browserId) { [OwnerOf(browserId, weakSelf) paneFocused:browserId]; });
  _client->set_link_menu_callback(
      [weakSelf](int browserId, int command, const std::string& url, const std::string& text, int x, int y) {
        NSString* target = [NSString stringWithUTF8String:url.c_str()];
        NSString* sel = [NSString stringWithUTF8String:text.c_str()];
        dispatch_async(dispatch_get_main_queue(), ^{
          [OwnerOf(browserId, weakSelf) handleLinkCommand:command url:target text:sel at:NSMakePoint(x, y) fromBrowser:browserId];
        });
      });
  _client->set_can_cast_callback([weakSelf](int browserId) {
    MainWindowController* strong = OwnerOf(browserId, weakSelf);
    return strong && [strong canRunChromeCommand:"IDC_ROUTE_MEDIA"];
  });
  _client->set_open_callback([weakSelf](int browserId, const std::string& url, int disposition, bool gesture) -> bool {
    MainWindowController* strong = OwnerOf(browserId, weakSelf);
    if (!strong) return false;
    NSString* target = [NSString stringWithUTF8String:url.c_str()];
    // Decide now (so CEF knows not to open its own window), act after this callback returns.
    BOOL handled = [strong handleOpenURL:target fromBrowser:browserId disposition:disposition userGesture:gesture];
    return handled;
  });
  _client->set_navigation_filter([weakSelf](int browserId, const std::string& url) -> bool {
    MainWindowController* strong = OwnerOf(browserId, weakSelf);
    if (!strong) return false;
    NSString* target = [NSString stringWithUTF8String:url.c_str()];
    if (![strong shouldPeekFromItem:[strong itemForBrowser:browserId] toURL:target]) return false;
    dispatch_async(dispatch_get_main_queue(), ^{ [strong openPeek:target]; });
    return true;
  });
  _client->set_media_callback([weakSelf](int browserId, const std::string& state, const std::string& title) {
    if (getenv("NOTARC_MEDIA_DEBUG") && !title.empty()) std::fprintf(stderr, "MEDIA-DEBUG %d %s %s\n", browserId, state.c_str(), title.c_str());
    [OwnerOf(browserId, weakSelf) browser:browserId mediaState:[NSString stringWithUTF8String:state.c_str()]
                                      info:[NSString stringWithUTF8String:title.c_str()]];
  });
  _mediaTimer = [NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer*) { [weakSelf pollMediaNow]; }];
  _client->set_renderer_callback([weakSelf](int browserId, int kind, int status) {
    [OwnerOf(browserId, weakSelf) browser:browserId rendererEvent:kind status:status];
  });
  _client->set_favicon_callback([weakSelf](int browserId, const std::string& url) {
    [OwnerOf(browserId, weakSelf) browser:browserId faviconURL:[NSString stringWithUTF8String:url.c_str()]];
  });
  _client->set_fullscreen_callback([weakSelf](int browserId, bool on) {
    [OwnerOf(browserId, weakSelf) browser:browserId pageFullscreen:on];
  });
  _client->set_loading_callback([weakSelf](int browserId, bool loading) {
    MainWindowController* owner = OwnerOf(browserId, weakSelf);
    dispatch_async(dispatch_get_main_queue(), ^{ [owner browser:browserId loading:loading]; });
  });
  _client->set_load_end_callback([weakSelf](int browserId, const std::string& url) {
    [OwnerOf(browserId, weakSelf) updateNavButtons];
    [OwnerOf(browserId, weakSelf) applyBoostToBrowser:browserId url:[NSString stringWithUTF8String:url.c_str()]];
    [OwnerOf(browserId, weakSelf) runChromePageScriptInBrowser:browserId url:url];
    [OwnerOf(browserId, weakSelf) applyAdBlockCosmeticsToBrowser:browserId url:[NSString stringWithUTF8String:url.c_str()]];
    [OwnerOf(browserId, weakSelf) installCallHookInBrowser:browserId];
    [OwnerOf(browserId, weakSelf) detectLanguageInBrowser:browserId url:[NSString stringWithUTF8String:url.c_str()]];
    [OwnerOf(browserId, weakSelf) probeThemeColorInBrowser:browserId url:[NSString stringWithUTF8String:url.c_str()]];
    [OwnerOf(browserId, weakSelf) thumbnailAfterLoadOfBrowser:browserId];
  });
  _client->set_notify_callback([weakSelf](int browserId, const std::string& json, const std::string& pageURL) {
    NSString* j = [NSString stringWithUTF8String:json.c_str()], *u = [NSString stringWithUTF8String:pageURL.c_str()];
    dispatch_async(dispatch_get_main_queue(), ^{ [OwnerOf(browserId, weakSelf) browser:browserId notification:j pageURL:u]; });
  });
  _client->set_theme_color_callback([weakSelf](int browserId, const std::string& css) {
    [OwnerOf(browserId, weakSelf) browser:browserId themeColor:[NSString stringWithUTF8String:css.c_str()] ?: @""];
  });
  _client->set_lang_callback([weakSelf](int browserId, const std::string& lang) {
    [OwnerOf(browserId, weakSelf) browser:browserId pageLanguage:[NSString stringWithUTF8String:lang.c_str()]];
  });
  _client->set_capture_callback([weakSelf](int browserId, bool video, bool audio) {
    [OwnerOf(browserId, weakSelf) browser:browserId captureVideo:video audio:audio];
  });
  _client->set_zap_callback([weakSelf](int browserId, const std::string& selector) {
    [OwnerOf(browserId, weakSelf) handleZapSelector:[NSString stringWithUTF8String:selector.c_str()] browser:browserId];
  });
  _client->set_permission_callback([weakSelf](int browserId, int requestId, const std::string& origin, uint32_t perms) {
    [OwnerOf(browserId, weakSelf) browser:browserId permissionRequest:requestId origin:[NSString stringWithUTF8String:origin.c_str()]
                 bits:perms];
  });
  _client->set_system_blocked_callback([weakSelf](int browserId, bool audio, bool video) {
    [OwnerOf(browserId, weakSelf) browser:browserId macOSBlockedAudio:audio video:video];
  });
  _client->set_external_callback([weakSelf](int browserId, const std::string& url) {
    [OwnerOf(browserId, weakSelf) browser:browserId externalURL:[NSString stringWithUTF8String:url.c_str()]];
  });
  _client->set_certificate_callback([weakSelf](int browserId, int requestId, const std::string& host, int port,
                                               const std::vector<std::string>& names) {
    NSMutableArray* list = [NSMutableArray array];
    for (auto& n : names) [list addObject:[NSString stringWithUTF8String:n.c_str()] ?: @"Certificate"];
    [OwnerOf(browserId, weakSelf) browser:browserId certificateRequest:requestId host:[NSString stringWithUTF8String:host.c_str()]
                                     port:port names:list];
  });
  _client->set_status_callback([weakSelf](int browserId, const std::string& text) {
    [OwnerOf(browserId, weakSelf) browser:browserId statusText:[NSString stringWithUTF8String:text.c_str()] ?: @""];
  });
  _client->set_autofill_callback([weakSelf](int browserId, const std::string& nonce, const std::string& origin,
                                            bool mainFrame, const std::string& json) {
    MainWindowController* owner = OwnerOf(browserId, weakSelf);
    [owner.autofill handleMessage:[NSString stringWithUTF8String:json.c_str()] browser:browserId
                            nonce:[NSString stringWithUTF8String:nonce.c_str()]
                           origin:[NSString stringWithUTF8String:origin.c_str()] mainFrame:mainFrame];
  });
  _client->set_find_callback([weakSelf](int browserId, int count, int active) {
    [OwnerOf(browserId, weakSelf) findResult:count active:active];
  });
  if (self.restoreOpenTabs) {
    NSUInteger n = 0;
    for (ArcSpace* sp in _spaces)
      for (ArcItem* t in sp.allTabs)
        if (t.wasOpen && n < 30) {  // cap: a crash with hundreds of open tabs shouldn't reload them all
          [self ensureBrowserForItem:t];
          ++n;
        }
    _restoredTabCount = n;
  }
  ArcItem* first = [self lastShownInSpace:_space];
  if (first) [self showItem:first];
  [self startAutoArchiveTimer];
}

- (ArcItem*)lastShownInSpace:(ArcSpace*)space {
  for (ArcItem* t in space.allTabs)
    if ([t.itemID isEqualToString:space.shownItemID]) return t;
  return space.allTabs.firstObject;
}

- (NSUInteger)liveTabCount { return _browsers.size(); }

// Web views are created lazily, the first time a tab is opened (Arc does the same).
- (void)adoptBrowser:(int)browserId {
  if (!gBrowserOwners) gBrowserOwners = [NSMapTable strongToWeakObjectsMapTable];
  [gBrowserOwners setObject:self forKey:@(browserId)];
  [self applyWebAppearanceToBrowser:browserId];
}

// Classic (Alloy) pages don't follow the request context's colour scheme: they follow macOS. View > Appearance's Light
// or Dark reaches them through DevTools' media emulation instead (it lasts across the page's navigations).
- (void)applyWebAppearanceToBrowser:(int)browserId {
  if (ChromePagesEnabled()) return;
  auto it = _browsers.find(browserId);
  if (it == _browsers.end()) return;
  NSInteger m = WebAppearanceMode();
  NSString* value = m == 1 ? @"light" : m == 2 ? @"dark" : @"";
  if (!m && !_schemeEmulated.count(browserId)) return;  // nothing to undo
  if (m) _schemeEmulated.insert(browserId); else _schemeEmulated.erase(browserId);
  CefRefPtr<CefDictionaryValue> feature = CefDictionaryValue::Create();
  feature->SetString("name", "prefers-color-scheme");
  feature->SetString("value", value.UTF8String);
  CefRefPtr<CefListValue> features = CefListValue::Create();
  features->SetDictionary(0, feature);
  CefRefPtr<CefDictionaryValue> params = CefDictionaryValue::Create();
  params->SetList("features", features);
  it->second->GetHost()->ExecuteDevToolsMethod(0, "Emulation.setEmulatedMedia", params);
}

- (BOOL)hostsBrowserOfItem:(ArcItem*)item {  // tests
  return item.browserId && OwnerOf(item.browserId, nil) == self && _browsers.count(item.browserId);
}

- (void)ensureBrowserForItem:(ArcItem*)item {
  if (item.noteID || item.easelID) return;  // notes and easels are native, no web view
  if (item.browserId || !item.url.length || !_client || !_content) return;
  ArcSpace* space = [self spaceOwningItem:item];
  CefRefPtr<CefRequestContext> context = [self contextForSpace:space];
  if (![self contextIsReady:space.profileDirectory]) {
    if (gMainWindow && gMainWindow != self) {  // the main window starts profiles; try again shortly
      __weak MainWindowController* weakSelf = self;
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), dispatch_get_main_queue(), ^{
        MainWindowController* me = weakSelf;
        if (!me || !me->_content) return;
        [me ensureBrowserForItem:item];
        if ([[me visiblePanes] containsObject:item]) [me layoutPanes];
      });
      return;
    }
    if (!_pendingTabs) _pendingTabs = [NSMutableDictionary dictionary];
    NSMutableArray* queue = _pendingTabs[space.profileDirectory] ?: [NSMutableArray array];
    if (![queue containsObject:item]) [queue addObject:item];
    _pendingTabs[space.profileDirectory] = queue;
    return;
  }
  if (ChromePagesEnabled()) {
    ChromePageHost* host = [[ChromePageHost alloc] initWithClient:_client url:item.url context:context hostView:_content];
    CefRefPtr<CefBrowser> browser = host.browser;
    if (!browser) {
      std::fprintf(stderr, "failed to create Chrome-style page for %s\n", item.url.UTF8String);
      [host close];
      return;
    }
    if (!_chromePages) _chromePages = [NSMutableDictionary dictionary];
    _chromePages[@(browser->GetIdentifier())] = host;
    item.browserId = browser->GetIdentifier();
    _browsers[item.browserId] = browser;
  [self adoptBrowser:item.browserId];
    [self hidePageUnlessShown:item];
    return;
  }
  CefWindowInfo info;
  NSRect r = _content.bounds;
  info.SetAsChild(CAST_NSVIEW_TO_CEF_WINDOW_HANDLE(_content),
                  CefRect(0, 0, static_cast<int>(r.size.width), static_cast<int>(r.size.height)));
  CefBrowserSettings settings;
  CefRefPtr<CefBrowser> browser = CefBrowserHost::CreateBrowserSync(
      info, _client, item.url.UTF8String, settings, nullptr, context);
  if (!browser) {
    std::fprintf(stderr, "failed to create browser for %s\n", item.url.UTF8String);
    return;
  }
  NSView* view = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(browser->GetHost()->GetWindowHandle());
  view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  view.frame = _content.bounds;
  item.browserId = browser->GetIdentifier();
  _browsers[item.browserId] = browser;
  [self adoptBrowser:item.browserId];
  [self hidePageUnlessShown:item];
}

// A page made for a tab that isn't on screen (tabs whose Space profile was still starting, crash restore) starts
// hidden. It used to sit unhidden over the card until the next layout: a Chrome-style page's own window even covered
// the shown page, at the size the card had when it was made.
- (void)hidePageUnlessShown:(ArcItem*)item {
  if ([[self visiblePanes] containsObject:item]) return;
  auto it = _browsers.find(item.browserId);
  if (it == _browsers.end()) return;
  [self pageViewForBrowser:it->second].hidden = YES;
  it->second->GetHost()->WasHidden(true);
}

// Automatic picture-in-picture (#46): a video playing in the tab you leave pops out; coming back puts it back.
// Runs with a user gesture (DevTools Runtime.evaluate) because the page itself can only open PiP from a click.
static NSString* const kPiPEnterJS =
    @"(()=>{if(document.pictureInPictureElement)return 'already';const vs=[...document.querySelectorAll('video')]"
    @".filter(x=>!x.ended&&x.readyState>1&&!x.disablePictureInPicture);"
    @"const v=vs.find(x=>!x.paused)||vs.find(x=>x.currentTime>0&&x.videoWidth>0);if(!v)return 'none';"
    @"return v.requestPictureInPicture().then(()=>'pip',e=>'error:'+e.name);})()";
static NSString* const kPiPExitJS =
    @"(()=>document.pictureInPictureElement?document.exitPictureInPicture().then(()=>'exited',e=>'error:'+e.name):'none')()";

- (void)pictureInPicture:(BOOL)enter item:(ArcItem*)item done:(void (^)(NSString* result))done {
  if (!item.browserId) { if (done) done(@"nobrowser"); return; }
  [self devtools:item method:@"Runtime.evaluate"
          params:@{@"expression" : enter ? kPiPEnterJS : kPiPExitJS, @"userGesture" : @YES, @"awaitPromise" : @YES,
                   @"returnByValue" : @YES}
            done:^(NSDictionary* r) {
              id v = r[@"result"][@"value"];
              NSString* res = [v isKindOfClass:NSString.class] ? v : (r ? @"error" : @"failed");
              if (enter) item.inPictureInPicture = [res isEqualToString:@"pip"] || [res isEqualToString:@"already"];
              else if (![res hasPrefix:@"error"]) item.inPictureInPicture = NO;
              if (done) done(res);
            }];
}

// Arc's floating video (V75-V77): the PiP window Chromium opens is found, made Arc's size and anchored over the
// sidebar's bottom-left, with NotArc's controls on top. While it floats, the mini player stays hidden.
- (void)floatVideoOfItem:(ArcItem*)item {
  if (!item.browserId || _floatItem == item) return;
  // Windows on screen now; Chromium may show its earlier (hidden) PiP window again, so hidden ones don't count.
  NSMutableSet<NSWindow*>* before = [NSMutableSet set];
  for (NSWindow* w in NSApp.windows)
    if (w.isVisible) [before addObject:w];
  _pipGuardUntil = [NSDate dateWithTimeIntervalSinceNow:2];
  __weak MainWindowController* weakSelf = self;
  [self pictureInPicture:YES item:item done:^(NSString* result) {
    if (item.inPictureInPicture) [weakSelf adoptVideoWindowOfItem:item before:before tries:30];
    [weakSelf updateMediaBar];
  }];
}

- (void)adoptVideoWindowOfItem:(ArcItem*)item before:(NSSet<NSWindow*>*)before tries:(int)tries {
  if (!item.inPictureInPicture || _floatItem == item) return;
  NSMutableSet<NSWindow*>* skip = [before mutableCopy] ?: [NSMutableSet set];
  if (_float) [skip addObjectsFromArray:@[ _float.videoWindow ?: (id)NSNull.null, _float.controlsWindow ?: (id)NSNull.null ]];
  NSWindow* pip = FindPictureInPictureWindow(NSApp.windows, skip);
  if (!pip) {  // Chromium shows its window a moment after the page's promise settles
    __weak MainWindowController* weakSelf = self;
    if (tries > 0)
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10), dispatch_get_main_queue(), ^{
        [weakSelf adoptVideoWindowOfItem:item before:before tries:tries - 1];
      });
    return;
  }
  [self endFloatControls];
  _float = [[FloatingVideo alloc] initWithVideoWindow:pip];
  _floatItem = item;
  _float.site = [NSURL URLWithString:item.url ?: @""].host ?: @"";
  _float.playing = item.mediaPlaying || !item.mediaPaused;
  _float.progress = item.mediaDuration > 0 ? item.mediaCurrentTime / item.mediaDuration : -1;
  __weak MainWindowController* weakSelf = self;
  _float.onAction = ^(NSString* action, double value) { [weakSelf floatingVideo:item action:action value:value]; };
  double savedWidth = SettingDouble(@"floatingVideoWidth");  // the size it was last resized to
  if (savedWidth > 0) _float.width = savedWidth;
  _float.onResized = ^(CGFloat width) { SettingSetObject(@"floatingVideoWidth", @(width)); };
  [_float placeOver:self.window];
  // While it floats, read the video's time often enough for the progress bar (this tab only).
  _floatPoll = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer*) { [weakSelf pollFloatingVideo]; }];
  [self updateMediaBar];
}

- (void)pollFloatingVideo {
  if (!_floatItem) return;
  if (!_float.videoWindow.isVisible) {  // Chromium closed its window (the page left PiP or went away)
    _floatItem.inPictureInPicture = NO;
    [self endFloatControls];
    [self updateMediaBar];
    return;
  }
  [self probeMediaInItem:_floatItem];
}

- (void)endFloatControls {
  [_floatPoll invalidate];
  _floatPoll = nil;
  [_float close];
  _float = nil;
  _floatItem = nil;
}

// The video leaves the float but keeps playing in its tab (Arc's close and minimize): the mini player takes over.
- (void)sendFloatToMiniPlayer:(ArcItem*)item {
  _pipGuardUntil = [NSDate dateWithTimeIntervalSinceNow:2];
  [self runJS:@"document.pictureInPictureElement&&document.exitPictureInPicture().catch(()=>{})" inItem:item];
  item.inPictureInPicture = NO;
  if (_floatItem == item) [self endFloatControls];
  [self updateMediaBar];
}

- (void)floatingVideo:(ArcItem*)item action:(NSString*)action value:(double)value {
  if ([action isEqualToString:@"back"]) {
    ArcSpace* owner = [self spaceOwningItem:item];
    if (owner && owner != _space) [self switchToSpace:owner];
    if (_shown != item) [self showItem:item];  // showing the tab puts the video back in the page
  } else if ([action isEqualToString:@"playpause"]) {
    [self togglePlayItem:item];
  } else if ([action isEqualToString:@"minimize"] || [action isEqualToString:@"close"]) {
    [self sendFloatToMiniPlayer:item];
  } else if ([action isEqualToString:@"seek"]) {
    [self runJS:[NSString stringWithFormat:@"(()=>{const v=document.pictureInPictureElement;"
                                           @"if(v&&isFinite(v.duration))v.currentTime=v.duration*%f;})()", value]
         inItem:item];
  }
}

- (void)showItem:(ArcItem*)item {
  if (!item.url.length) return;
  if (item != _shown && _shown.mediaPlaying && SettingBool(kSettingAutoPiP)) [self floatVideoOfItem:_shown];
  if (item.inPictureInPicture && item != _shown) {
    _pipGuardUntil = [NSDate dateWithTimeIntervalSinceNow:2];
    [self pictureInPicture:NO item:item done:nil];
    if (_floatItem == item) [self endFloatControls];
  }
  if (item != _shown && _shown) [self popPageCard];
  _shown.lastActiveAt = [NSDate date];  // the tab we leave was active until now
  BOOL switched = item != _shown;
  _shown = item;
  if (switched) [_statusBubble hideNow];  // the old page's link address doesn't stay over the new page
  ArcSpace* owner = [self spaceOwningItem:item];
  // The Space's last-shown tab (restored at launch) follows the main window only; other windows keep their own.
  if (item.itemID && [self isMainWindowController] && ![owner.shownItemID isEqualToString:item.itemID]) {
    owner.shownItemID = item.itemID;
    [self scheduleSave];
  }
  [self updateMediaBar];
  item.lastActiveAt = [NSDate date];
  if (item.liveUnread) {  // opening a new Live Folder entry marks it read (its dot and the folder's count go)
    item.liveUnread = NO;
    [_outline reloadItem:item];
    [_outline reloadItem:[self parentOfItem:item]];
    [self scheduleSave];
  }
  [self ensureBrowserForItem:item];
  [self layoutPanes];
  [self selectSidebarRowFor:item];
  [self updateToolbarAddress];
  if (![self isMainWindowController]) [MainWindowController saveWindowState];
  if (switched) [self noteTabVisit:item];  // Cycle Tab Backward / Forward (tab_cycle.mm)
  if (switched) {  // tab thumbnails (#65): only (re)arms a timer here; the copy itself is never on the switch path
    CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
    _showGeneration++;
    [self scheduleThumbnailOfShown];
    TabThumbnailNoteSwitch((CFAbsoluteTimeGetCurrent() - t0) * 1000);
  }
}

- (void)openTabsForSelfTest:(NSUInteger)count {
  NSUInteger opened = 0;
  for (ArcSpace* s in _spaces) {
    NSArray<ArcItem*>* tabs = s.allTabs;
    for (NSUInteger i = 0; i < MIN(count, tabs.count); ++i, ++opened) [self ensureBrowserForItem:tabs[i]];
  }
}

- (ArcItem*)itemForBrowser:(int)browserId {
  for (ArcSpace* s in _spaces)
    for (ArcItem* t in s.allTabs)
      if (t.browserId == browserId) return t;
  return nil;
}

static NSString* OriginKey(NSString* origin);
- (void)browser:(int)browserId title:(NSString*)title url:(NSString*)url {
  ArcItem* item = [self itemForBrowser:browserId];
  if (!item) return;
  if (title.length && ![title isEqualToString:item.liveTitle]) {
    item.liveTitle = title;
    if ([self sectionContaining:item] == _space.favorites) [self updateFavoritesGrid];
  }
  if (url.length && !item.pinnedURL.length && [self isPinnedItem:item]) item.pinnedURL = item.url ?: url;
  if (url.length) item.url = url;
  if (url.length && _mediaGrants[@(browserId)] && ![_mediaGrants[@(browserId)][@"origin"] isEqualToString:OriginKey(url)]) {
    NSDictionary* ended = _mediaGrants[@(browserId)];
    [_mediaGrants removeObjectForKey:@(browserId)];  // left the site: its camera / mic answer ends here
    BOOL stillOpen = NO;  // another tab of the same Space on that site keeps its grant
    for (NSDictionary* g in _mediaGrants.allValues) stillOpen |= [g[@"origin"] isEqualToString:ended[@"origin"]];
    if (!stillOpen) [self tellChromiumMedia:[ended[@"names"] allObjects] allowed:NO browser:browserId origin:ended[@"origin"]];
  }
  if (url.length && item == _shown) [self updateToolbarAddress];
  if (self.historyPath && !_history) _history = [[HistoryStore alloc] initWithPath:self.historyPath];
  if (url.length) [_history recordURL:url title:title space:[self spaceOwningItem:item].title];
  else if (title.length) [_history updateTitle:title forURL:item.url];
  ArcItem* parent = [self parentOfItem:item];
  [_outline reloadItem:parent.isSplit ? parent : item];
  // My Pull Requests: once its sign-in tab is back on github.com past the login pages, fill the folder.
  if (url.length && parent.liveSignInNeeded && LiveFolderIsGitHubSignedInLanding(url)) {
    parent.liveSignInNeeded = NO;
    [self refreshLiveFolder:parent done:nil];
  }
  [self scheduleSave];
}

- (NSArray<NSDictionary*>*)tabSnapshot {
  NSMutableArray* out = [NSMutableArray array];
  for (ArcSpace* s in _spaces)
    for (ArcItem* t in s.allTabs)
      if (t.browserId)
        [out addObject:@{@"space" : s.title, @"profile" : s.profileDirectory, @"title" : t.displayTitle,
                         @"url" : t.url ?: @""}];
  return out;
}

- (void)closeAllBrowsers {
  [self saveNoteNow];  // the last half second of typing in a note
  [_extensionPopup closeBecause:@"quit"];
  [MainWindowController prepareForQuit];
  _closing = YES;
  for (MainWindowController* w in [gWindows copy])
    if (w != self) [w.window close];  // their pages close too, before the quit check below
  for (LittleWindowController* lw in [_littleWindows copy]) [lw.window close];
  [_peek.window close];
  if (_client) _client->set_quit_when_empty(true);
  EaselCloseClipRenderers();
  if (_browsers.empty()) {
    [self.window close];
    return;
  }
  for (auto& kv : _browsers) kv.second->GetHost()->CloseBrowser(true);
}

#pragma mark NSOutlineView

- (NSArray<ArcItem*>*)childrenOf:(id)item {
  if (!item) {
    if (!_space) return @[];
    if (_incognito) return @[ _space.unpinned ];  // Arc: an incognito window has no Pinned tabs
    return @[ _space.pinned, _space.unpinned ];  // Favorites are the tile grid above, as in Arc
  }
  return ((ArcItem*)item).children;
}

- (NSInteger)outlineView:(NSOutlineView*)ov numberOfChildrenOfItem:(id)item {
  return [self childrenOf:item].count;
}

- (id)outlineView:(NSOutlineView*)ov child:(NSInteger)index ofItem:(id)item {
  return [self childrenOf:item][index];
}

- (BOOL)outlineView:(NSOutlineView*)ov isItemExpandable:(id)item {
  ArcItem* a = item;
  return a.isSection || a.isFolder;  // a split is a single row
}

- (BOOL)outlineView:(NSOutlineView*)ov isGroupItem:(id)item {
  return NO;  // Arc's section headers are plain rows, not floating group rows
}

- (CGFloat)outlineView:(NSOutlineView*)ov heightOfRowByItem:(id)item {
  if ([ov isKindOfClass:SidebarOutlineView.class] && [(SidebarOutlineView*)ov isGrowing:item]) return 1;  // V65: grows in
  ArcItem* a = item;
  if (a == _space.unpinned) return kNewTabHeaderHeight;
  if (a.isSection) return kPinnedHeaderHeight;
  return kRowPitch;
}

- (NSTableRowView*)outlineView:(NSOutlineView*)ov rowViewForItem:(id)item {
  SidebarRowView* rv = [ov makeViewWithIdentifier:@"row" owner:self];
  if (!rv) {
    rv = [SidebarRowView new];
    rv.identifier = @"row";
  }
  rv.hovered = NO;
  rv.pressed = NO;
  rv.multi = ov.selectedRowIndexes.count > 1;
  rv.shownRow = item && item == [self shownItem];
  rv.separatorAbove = item == _space.unpinned;  // Arc: always a hairline above "+ New Tab"
  rv.newTabRow = item == _space.unpinned;
  return rv;
}

- (NSString*)sidebarRowStyleForItem:(ArcItem*)item {
  NSInteger row = [_outline rowForItem:item];
  if (row < 0) return @"";
  SidebarRowView* rv = (SidebarRowView*)[_outline rowViewAtRow:row makeIfNecessary:YES];
  return [rv isKindOfClass:SidebarRowView.class] ? [rv styleDescription] : @"";
}
- (void)setSidebarHoverRow:(NSInteger)row {
  [_outline enumerateAvailableRowViewsUsingBlock:^(NSTableRowView* rv, NSInteger r) {
    if (![rv isKindOfClass:SidebarRowView.class]) return;
    SidebarRowView* s = (SidebarRowView*)rv;
    ArcItem* it = [self->_outline itemAtRow:r];
    BOOL h = r == row && (!it.isSection || it == self->_space.unpinned);
    if (s.hovered != h) { s.hovered = h; s.needsDisplay = YES; }
  }];
  BOOL todayHover = row >= 0 && [_outline itemAtRow:row] == _space.unpinned;
  if (todayHover != _todayHeaderHovered) {
    _todayHeaderHovered = todayHover;
    NSInteger hr = [_outline rowForItem:_space.unpinned];
    NSTableCellView* cell = hr >= 0 ? [_outline viewAtColumn:0 row:hr makeIfNecessary:NO] : nil;
    [cell viewWithTag:83].hidden = !todayHover || _space.unpinned.children.count == 0;
    [cell viewWithTag:85].hidden = [cell viewWithTag:83].hidden || !MaxFeatureOn(kSettingMaxTidyTabs);  // Tidy
  }
}
- (void)pressSidebarItem:(ArcItem*)item down:(BOOL)down {  // tests
  NSInteger row = [_outline rowForItem:item];
  SidebarRowView* rv = row >= 0 ? (SidebarRowView*)[_outline rowViewAtRow:row makeIfNecessary:YES] : nil;
  if ([rv isKindOfClass:SidebarRowView.class]) rv.pressed = down;
}
// Single click on a folder opens or closes it, as in Arc.
- (void)sidebarClicked:(id)sender {
  [self sidebarClickAtRow:_outline.clickedRow windowPoint:NSApp.currentEvent.locationInWindow clicks:1
                     mods:NSApp.currentEvent.modifierFlags];
}
- (void)sidebarClickAtRow:(NSInteger)row windowPoint:(NSPoint)windowPoint clicks:(NSInteger)clicks
                     mods:(NSEventModifierFlags)rawMods {
  ArcItem* a = row >= 0 ? [_outline itemAtRow:row] : nil;
  NSEventModifierFlags mods = rawMods & (NSEventModifierFlagCommand | NSEventModifierFlagOption |
                                         NSEventModifierFlagShift | NSEventModifierFlagControl);
  if (a.url.length && mods == (NSEventModifierFlagCommand | NSEventModifierFlagOption)) {  // Arc: Cmd+Opt+click = Little Arc
    [self openLittleWindow:[self itemCurrentURL:a] ?: a.url];
    return;
  }
  if (clicks >= 2) {  // Arc: "Double-click to rename" a tab
    if (a.url.length || a.noteID || a.easelID) [self beginInlineRenameOfItem:a];
    return;
  }
  if ([self pinnedItemIsAway:a]) {  // Arc: the icon of a pinned tab that left its URL goes back there
    NSTableCellView* cell = [_outline viewAtColumn:0 row:row makeIfNecessary:NO];
    NSPoint cp = cell ? [cell convertPoint:windowPoint fromView:nil] : NSMakePoint(-100, -100);
    if (NSPointInRect(cp, NSInsetRect(cell.imageView.frame, -4, -6))) {
      [self resetPinnedItem:a];
      return;
    }
  }
  if (a.isFolder) [self toggleFolder:a];
  if (a && a == _space.unpinned) {  // the "+ New Tab" row
    NSPoint p = [_outline convertPoint:windowPoint fromView:nil];
    NSRect rr = [_outline rectOfRow:row];
    if (p.y >= NSMaxY(rr) - kRowPitch) [self newTab:nil];
  }
}
// Tests: what a row shows (read from its views) and a click on it at a point of its cell.
- (NSDictionary*)sidebarRowFactsForItem:(ArcItem*)item {
  NSInteger row = [_outline rowForItem:item];
  NSTableCellView* cell = row >= 0 ? [_outline viewAtColumn:0 row:row makeIfNecessary:YES] : nil;
  NSView* slash = nil;
  for (NSView* v in cell.subviews)
    if ([v.identifier isEqual:@"pinnedSlash"]) slash = v;
  NSButton* close = [cell viewWithTag:81];
  NSInteger hr = [_outline rowForItem:_space.unpinned];
  NSTableCellView* header = hr >= 0 ? [_outline viewAtColumn:0 row:hr makeIfNecessary:YES] : nil;
  NSButton* clear = [header viewWithTag:83];
  return @{
    @"slash" : @(slash && !slash.hidden), @"iconTip" : cell.imageView.toolTip ?: @"", @"closeTip" : close.toolTip ?: @"",
    @"clearTip" : clear.toolTip ?: @"", @"title" : cell.textField.stringValue ?: @"",
    @"titleX" : @(cell.textField.frame.origin.x), @"titleRect" : [NSValue valueWithRect:cell.textField.frame],
    @"iconRect" : [NSValue valueWithRect:cell.imageView.frame],
    @"emoji" : [cell.imageView.identifier hasPrefix:@"emoji:"] ? [cell.imageView.identifier substringFromIndex:6] : @"",
    @"iconRectInOutline" : [NSValue valueWithRect:cell ? [cell convertRect:cell.imageView.frame toView:_outline] : NSZeroRect],
    @"rowRect" : [NSValue valueWithRect:row >= 0 ? [_outline rectOfRow:row] : NSZeroRect],
    @"rowShown" : @(row >= 0 && !cell.hidden && cell.alphaValue > 0.9 && NSHeight([_outline rectOfRow:row]) >= kRowHeight),
    @"selected" : @(row >= 0 && [_outline isRowSelected:row]),
    @"rowVisible" : @(row >= 0 && NSContainsRect(_outline.visibleRect, NSInsetRect([_outline rectOfRow:row], 0, 1)))
  };
}
- (void)clickSidebarItemForTest:(ArcItem*)item atCellPoint:(NSPoint)point clicks:(NSInteger)clicks {
  NSInteger row = [_outline rowForItem:item];
  NSTableCellView* cell = row >= 0 ? [_outline viewAtColumn:0 row:row makeIfNecessary:YES] : nil;
  if (!cell) return;
  [self sidebarClickAtRow:row windowPoint:[cell convertPoint:point toView:nil] clicks:clicks mods:0];
}
// The row field being edited: the window's field editor works for a text field inside the sidebar.
- (NSTextField*)sidebarEditingField {
  id fr = self.window.firstResponder;
  if (![fr isKindOfClass:NSTextView.class] || ![(NSTextView*)fr isFieldEditor]) return nil;
  id field = [(NSTextView*)fr delegate];
  return [field isKindOfClass:NSTextField.class] && [field isDescendantOf:_outline] ? field : nil;
}
- (NSString*)revealDebugForTest {
  return [NSString stringWithFormat:@"selectedRow=%ld shownRow=%ld shown=%@ editing=%d library=%d", (long)_outline.selectedRow,
                                    (long)[_outline rowForItem:_shown], _shown.url ?: @"-", _outline.currentEditor != nil,
                                    _libraryShown];
}
- (NSDragOperation)validateSidebarDropForTest:(id<NSDraggingInfo>)info parent:(ArcItem*)parent index:(NSInteger)index {
  return [self outlineView:_outline validateDrop:info proposedItem:parent proposedChildIndex:index];
}
- (NSDictionary*)sidebarDropFactsForTest {
  NSMutableDictionary* f = [@{
    @"gapStyle" : @(_outline.draggingDestinationFeedbackStyle == NSTableViewDraggingDestinationFeedbackStyleGap),
    @"dark" : @(IsDark(_outline)), @"line" : @NO, @"targetRowLit" : @NO
  } mutableCopy];
  for (NSInteger r = 0; r < _outline.numberOfRows; ++r) {
    NSTableRowView* rv = [_outline rowViewAtRow:r makeIfNecessary:NO];
    if ([rv isKindOfClass:SidebarRowView.class] && [(SidebarRowView*)rv dropHighlightShown]) f[@"targetRowLit"] = @YES;
  }
  f[@"dropOnRow"] = @([(SidebarOutlineView*)_outline dropOnRow]);
  SidebarDropLineView* line = ((SidebarOutlineView*)_outline).dropLine;
  if (line && !line.hidden && line.superview == _outline) {
    NSRect b = line.frame;
    f[@"line"] = @YES;
    f[@"lineRect"] = [NSValue valueWithRect:NSMakeRect(NSMinX(b), NSMidY(b) - 1, NSWidth(b), 2)];
    f[@"ringRect"] = [NSValue valueWithRect:NSMakeRect(NSMinX(b), NSMidY(b) - 3.5, 7, 7)];
    NSColor* c = [[SidebarDropLineView colorForDark:IsDark(_outline)] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    f[@"rgb"] = @[ @(lround(c.redComponent * 255)), @(lround(c.greenComponent * 255)), @(lround(c.blueComponent * 255)) ];
  }
  return f;
}
- (void)showSidebarDropLineForTest:(ArcItem*)parent index:(NSInteger)index {  // visual shots
  [self showSidebarDropFeedback:(SidebarOutlineView*)_outline parent:parent index:index];
}
- (NSPoint)sidebarWindowPointForItem:(ArcItem*)item fraction:(CGFloat)f {
  NSInteger row = [_outline rowForItem:item];
  if (row < 0) return NSZeroPoint;
  NSRect r = [_outline rectOfRow:row];
  return [_outline convertPoint:NSMakePoint(NSMidX(r), NSMinY(r) + f * NSHeight(r)) toView:nil];
}
- (void)endSidebarDropForTest {
  gSidebarDragLook = @""; [(SidebarOutlineView*)_outline hideDropFeedback]; }
- (void)setTodayHeaderHoveredForTest:(BOOL)hovered {
  _todayHeaderHovered = hovered;
  [_outline reloadItem:_space.unpinned];
}
- (NSDictionary*)todayHeaderFactsForTest {
  NSInteger hr = [_outline rowForItem:_space.unpinned];
  NSTableCellView* header = hr >= 0 ? [_outline viewAtColumn:0 row:hr makeIfNecessary:YES] : nil;
  NSButton* clear = [header viewWithTag:83];
  NSButton* tidy = [header viewWithTag:85];
  return @{
    @"clearShown" : @(clear && !clear.hidden), @"clearMinX" : @(NSMinX(clear.frame)),
    @"tidyShown" : @(tidy && !tidy.hidden), @"tidyTitle" : tidy.title ?: @"", @"tidyTip" : tidy.toolTip ?: @"",
    @"tidyMaxX" : @(NSMaxX(tidy.frame)), @"tidyAction" : tidy.action ? NSStringFromSelector(tidy.action) : @""
  };
}
- (ArcItem*)sidebarEditingItemForTest {
  NSTextField* field = [self sidebarEditingField];
  NSInteger row = field ? [_outline rowForView:field] : -1;
  return row >= 0 ? [_outline itemAtRow:row] : nil;
}
- (void)finishSidebarEditForTest:(NSString*)text {
  NSText* editor = [self sidebarEditingField] ? (NSText*)self.window.firstResponder : nil;
  if (!editor) return;
  if (text) {
    editor.string = text;
    [self.window makeFirstResponder:_outline];  // ends editing: the field sends its end-editing note
  } else {
    [(NSTextField*)editor.delegate abortEditing];
    [_outline reloadData];
  }
}
- (void)sidebarDoubleClicked:(id)sender {
  [self sidebarClickAtRow:_outline.clickedRow windowPoint:NSApp.currentEvent.locationInWindow clicks:2
                     mods:NSApp.currentEvent.modifierFlags];
}
static NSString* PinnedURLKey(NSString* u) {  // compare pinned URLs without the #fragment or a trailing slash
  NSRange r = [u rangeOfString:@"#"];
  if (r.location != NSNotFound) u = [u substringToIndex:r.location];
  return [u hasSuffix:@"/"] ? [u substringToIndex:u.length - 1] : u;
}
- (BOOL)pinnedItemIsAway:(ArcItem*)a {
  if (!a.url.length || !a.pinnedURL.length || a.isSplit) return NO;
  ArcItem* section = [self sectionContaining:a];
  if (!section || section == _space.unpinned || section == _space.favorites) return NO;
  return ![PinnedURLKey([self itemCurrentURL:a] ?: a.url) isEqualToString:PinnedURLKey(a.pinnedURL)];
}
// Arc renames a tab or folder in its row (double-click, or the row menu's Rename), never in a dialog.
- (void)beginInlineRenameOfItem:(ArcItem*)a {
  NSInteger row = [_outline rowForItem:a];
  NSTableCellView* cell = row >= 0 ? [_outline viewAtColumn:0 row:row makeIfNecessary:YES] : nil;
  if (!cell || a.isSection) return;
  cell.textField.editable = YES;
  cell.textField.delegate = self;
  cell.textField.stringValue = a.displayTitle ?: @"";
  [_outline editColumn:0 row:row withEvent:nil select:YES];
  if (![self sidebarEditingField]) [self.window makeFirstResponder:cell.textField];
  NSTextView* editor = (NSTextView*)[self sidebarEditingField].currentEditor;
  if (editor) {  // edit on the row itself: no black field box behind the name
    editor.drawsBackground = NO;
    editor.insertionPointColor = cell.textField.textColor;
    [editor selectAll:nil];
  }
}
- (void)toggleFolder:(ArcItem*)folder {
  if ([_outline isItemExpanded:folder]) [_outline collapseItem:folder];
  else [_outline expandItem:folder];
  [_outline reloadItem:folder];  // chevron direction
}
- (BOOL)folderExpanded:(ArcItem*)folder { return [_outline isItemExpanded:folder]; }
- (NSString*)folderChevronForItem:(ArcItem*)folder {  // tests: "right" / "down" / ""
  NSInteger row = [_outline rowForItem:folder];
  NSTableCellView* cell = row >= 0 ? [_outline viewAtColumn:0 row:row makeIfNecessary:YES] : nil;
  // Arc shows the folder's state with its own icon (open / closed folder) instead of a chevron.
  if (IsFolderGlyph(cell.imageView.image, YES)) return @"down";
  if (IsFolderGlyph(cell.imageView.image, NO)) return @"right";
  return @"";
}
- (BOOL)stockDisclosureShown { return !NSIsEmptyRect([_outline frameOfOutlineCellAtRow:0]); }  // tests
- (void)hoverSidebarItem:(ArcItem*)item { [self setSidebarHoverRow:item ? [_outline rowForItem:item] : -1]; }  // tests

- (BOOL)outlineView:(NSOutlineView*)ov shouldSelectItem:(id)item {
  return ((ArcItem*)item).url.length > 0 || ((ArcItem*)item).isSplit;
}

- (NSView*)outlineView:(NSOutlineView*)ov viewForTableColumn:(NSTableColumn*)col item:(id)item {
  ArcItem* a = item;
  NSTableCellView* cell = [ov makeViewWithIdentifier:@"cell" owner:self];
  if (!cell) {
    cell = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, col.width, kRowPitch)];
    cell.identifier = @"cell";
    NSImageView* icon = [[NSImageView alloc] initWithFrame:NSMakeRect(10, 12.5, 16, 16)];
    icon.imageScaling = NSImageScaleProportionallyUpOrDown;
    icon.autoresizingMask = NSViewMaxYMargin;  // pinned to the bottom 41 pt (the "+ New Tab" header is taller)
    [cell addSubview:icon];
    cell.imageView = icon;
    NSTextField* label = [NSTextField labelWithString:@""];
    label.lineBreakMode = NSLineBreakByTruncatingTail;  // Arc 1.169 ends long titles in "..." (Omar's screenshot)
    label.frame = NSMakeRect(34, 11.5, col.width - 42, 18);
    label.autoresizingMask = NSViewWidthSizable | NSViewMaxYMargin;
    [cell addSubview:label];
    cell.textField = label;
    NSImageView* chev = [[NSImageView alloc] initWithFrame:NSMakeRect(col.width - 24, 14.5, 12, 12)];
    chev.tag = 77;
    chev.autoresizingMask = NSViewMinXMargin | NSViewMaxYMargin;
    chev.contentTintColor = NSColor.tertiaryLabelColor;
    chev.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:9 weight:NSFontWeightSemibold];
    [cell addSubview:chev];
  }
  NSImageView* chev = [cell viewWithTag:77];
  chev.hidden = YES;  // Arc has no chevron: the folder's own icon opens and closes
  if (a.isFolder) {
    BOOL open = [ov isItemExpanded:a];
    chev.image = [NSImage imageWithSystemSymbolName:open ? @"chevron.down" : @"chevron.right"
                           accessibilityDescription:open ? @"Collapse" : @"Expand"];
  }
  // Live Folders (Arc: SidebarItemUnreadBadgeView): a dot on entries that came in since you last looked, and the
  // folder's row counts them. Opening the tab clears it.
  NSImageView* dot = [cell viewWithTag:79];
  if (!dot) {
    dot = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"circle.fill" accessibilityDescription:@"Unread"]];
    dot.tag = 79;
    dot.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:5 weight:NSFontWeightRegular];
    dot.frame = NSMakeRect(1, 17.5, 6, 6);
    dot.autoresizingMask = NSViewMaxXMargin | NSViewMaxYMargin;
    [cell addSubview:dot];
  }
  dot.hidden = !a.liveUnread;
  dot.contentTintColor = NSColor.controlAccentColor;
  NSTextField* count = [cell viewWithTag:80];
  if (!count) {
    count = [NSTextField labelWithString:@""];
    count.tag = 80;
    count.font = [NSFont systemFontOfSize:10 weight:NSFontWeightSemibold];
    count.alignment = NSTextAlignmentCenter;
    count.textColor = NSColor.whiteColor;
    count.wantsLayer = YES;
    count.layer.cornerRadius = 7;
    count.autoresizingMask = NSViewMinXMargin | NSViewMaxYMargin;
    [cell addSubview:count];
  }
  NSUInteger unread = a.liveKind ? [self liveUnreadCountOf:a] : 0;
  count.hidden = unread == 0;
  CGFloat countWidth = 0;
  if (unread) {
    count.stringValue = unread > 99 ? @"99+" : [NSString stringWithFormat:@"%lu", (unsigned long)unread];
    countWidth = MAX(16, ceil(count.attributedStringValue.size.width) + 8);
    count.frame = NSMakeRect(cell.bounds.size.width - 28 - countWidth, 13.5, countWidth, 14);
    count.layer.backgroundColor = NSColor.controlAccentColor.CGColor;
  }
  NSString* title = a.displayTitle;
  if (a.isSplit) {
    NSMutableArray* names = [NSMutableArray array];
    for (ArcItem* pane in a.children) [names addObject:pane.displayTitle];
    title = [names componentsJoinedByString:@" | "];
  }
  BOOL newTab = a == _space.unpinned;
  BOOL dark = IsDark(ov);
  BOOL indigo = [self usingDefaultTheme];
  // Arc: tab titles 14 pt medium (lavender on the default dark theme); the "+ New Tab" row is dimmer.
  cell.textField.stringValue = newTab ? @"New Tab" : (a.isSection ? @"" : title);
  cell.textField.editable = a.isFolder;
  cell.textField.delegate = a.isFolder ? self : nil;
  // Arc: folder names are bold.
  // Arc 1.177: tab titles and "New Tab" 14 pt regular (rendered and diffed against shots/arc/3/tab-row-*).
  cell.textField.font = [NSFont systemFontOfSize:14 weight:a.isFolder && !newTab ? NSFontWeightSemibold : NSFontWeightRegular];
  cell.textField.textColor = newTab ? SidebarInk(0.5)  // Arc: ~50%
                                    : (indigo ? ArcDefaultTabText() : NSColor.labelColor);
  // Cells fill the row; the header row's "+ New Tab" sits in its bottom 41 pt.
  // Arc: a pinned tab that left its pinned URL shows a slash between its icon and its title; its icon goes back
  // there ("Back to Pinned URL").
  BOOL away = [self pinnedItemIsAway:a];
  NSView* pslash = nil;
  for (NSView* v in cell.subviews)
    if ([v.identifier isEqual:@"pinnedSlash"]) pslash = v;
  if (away && !pslash) {
    pslash = [[SplitSlashView alloc] initWithFrame:NSMakeRect(30, 11.5, 8, 18)];
    pslash.identifier = @"pinnedSlash";
    pslash.autoresizingMask = NSViewMaxXMargin | NSViewMaxYMargin;
    [cell addSubview:pslash];
  }
  pslash.hidden = !away;
  cell.imageView.toolTip = away ? @"Back to Pinned URL" : nil;
  NSRect lf = cell.textField.frame;
  // Arc 1.177: titles' text starts at x 44 (its "httpbin" ink at 45, less "h"'s 1.18 side bearing; the label draws 2 pt
  // in), on a whole point so the cell's autoresizing can't round it; "New Tab" from x 45; past the pinned slash, 7 more.
  lf.origin.x = newTab ? 35 : away ? 41 : 34;
  lf.origin.y = 11.5;
  // Arc 1.177 (shots/arc/3/media-*): a tab playing sound (or muted) has its speaker right after the favicon and its
  // title 26 pt further right.
  BOOL audibleRow = !a.isSection && !a.isFolder && !newTab && !a.crashed && !a.isSplit && (a.mediaPlaying || a.audioMuted);
  if (audibleRow) lf.origin.x += kRowSpeakerShift;
  lf.size.width = cell.bounds.size.width - lf.origin.x - 8 - (countWidth ? countWidth + 26 : 0);
  cell.textField.frame = lf;
  NSRect icf = cell.imageView.frame;
  icf.origin.y = 12.5;
  cell.imageView.frame = icf;
  cell.textField.hidden = a.isSection && !newTab;
  RowCloseButton* close = [cell viewWithTag:81];
  if (!close) {
    close = [RowCloseButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"xmark" accessibilityDescription:@"Close Tab"]
                                     target:self action:@selector(rowCloseClicked:)];
    close.tag = 81;
    close.bordered = NO;
    close.imagePosition = NSImageOnly;
    close.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:kRowCrossPoints weight:kRowCrossWeight];
    close.frame = NSMakeRect(cell.bounds.size.width - 30.5, 8.5, 24, 24);  // Arc: centred 18.5 pt from the pill's end
    close.autoresizingMask = NSViewMinXMargin | NSViewMaxYMargin;
    close.toolTip = @"Close Tab";
    [cell addSubview:close];
  }
  close.applies = !a.isSection && !a.isFolder && !newTab && (a.url.length || a.isSplit || a.noteID || a.easelID);
  if (close.applies) {  // Arc's tooltips: what the button does in this section
    ArcItem* section = [self sectionContaining:a];
    close.toolTip = section == _space.unpinned ? @"Archive this tab"
                    : section == _space.pinned ? @"Close and Keep Pinned" : @"Close Tab";
  }
  close.contentTintColor = SidebarInk(0.57);
  close.hidden = YES;
  // Arc keeps the site icon on a tab that plays sound and puts a speaker button right after it; a click mutes it.
  NSButton* speaker = [cell viewWithTag:84];
  BOOL audible = audibleRow || (a.isSplit && !a.crashed && (a.mediaPlaying || a.audioMuted));
  if (audible && !speaker) {
    speaker = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"speaker.wave.2.fill" accessibilityDescription:@"Mute Tab"]
                                 target:self action:@selector(rowSpeakerClicked:)];
    speaker.tag = 84;
    speaker.bordered = NO;
    speaker.imagePosition = NSImageOnly;
    speaker.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:11 weight:NSFontWeightMedium];
    speaker.frame = NSMakeRect(31, 8.5, 24, 24);  // Arc: ink x 44-62 of the window, centred 43 pt into the cell
    speaker.autoresizingMask = NSViewMaxXMargin | NSViewMaxYMargin;
    [cell addSubview:speaker];
  }
  if (speaker) {
    speaker.hidden = !audible;
    // A split row keeps its panes side by side: its speaker stays at the row's right.
    speaker.frame = a.isSplit ? NSMakeRect(cell.bounds.size.width - 34, 8.5, 24, 24) : NSMakeRect(31, 8.5, 24, 24);
    speaker.autoresizingMask = (a.isSplit ? NSViewMinXMargin : NSViewMaxXMargin) | NSViewMaxYMargin;
    speaker.identifier = a.audioMuted ? @"speaker.slash.fill" : @"speaker.wave.2.fill";
    speaker.image = [NSImage imageWithSystemSymbolName:speaker.identifier
                              accessibilityDescription:a.audioMuted ? @"Unmute Tab" : @"Mute Tab"];
    speaker.toolTip = a.audioMuted ? @"Unmute Tab" : @"Mute Tab";
    speaker.contentTintColor = indigo ? [ArcDefaultTabText() colorWithAlphaComponent:0.7] : NSColor.secondaryLabelColor;
  }
  if ([cell.superview isKindOfClass:SidebarRowView.class]) [(SidebarRowView*)cell.superview syncCloseButton];
  // Arc's split row: each pane's icon and title side by side, split by a thin slash; the pane on screen is brighter.
  NSView* segs = nil;
  for (NSView* v in cell.subviews)
    if ([v.identifier isEqual:@"splitSegments"]) segs = v;
  if (a.isSplit && a.children.count) {
    if (!segs) {
      segs = [[NSView alloc] initWithFrame:NSZeroRect];
      segs.identifier = @"splitSegments";
      segs.autoresizingMask = NSViewMaxYMargin;
      [cell addSubview:segs];
    }
    for (NSView* v in [segs.subviews copy]) [v removeFromSuperview];
    CGFloat x0 = 10, W = cell.bounds.size.width - x0 - 8, n = a.children.count;
    segs.frame = NSMakeRect(x0, 4, W, 33);
    CGFloat slash = 12, segW = (W - slash * (n - 1)) / n;
    BOOL anyShown = [a.children containsObject:_shown];
    NSColor* text = indigo ? ArcDefaultTabText() : NSColor.labelColor;
    for (NSUInteger k = 0; k < n; ++k) {
      ArcItem* pane = a.children[k];
      CGFloat sx = k * (segW + slash);
      CGFloat alpha = !anyShown || pane == _shown ? 1 : 0.55;
      NSImageView* ic = [NSImageView imageViewWithImage:[self iconImageForItem:pane]];
      ic.imageScaling = NSImageScaleProportionallyUpOrDown;
      ic.frame = NSMakeRect(sx, 8.5, 16, 16);
      ic.alphaValue = alpha;
      [segs addSubview:ic];
      NSTextField* l = [NSTextField labelWithString:pane.displayTitle ?: @""];
      l.font = [NSFont systemFontOfSize:14 weight:NSFontWeightRegular];  // as a tab row's title
      l.textColor = text;
      l.lineBreakMode = NSLineBreakByTruncatingTail;
      l.frame = NSMakeRect(sx + 25, 7.5, MAX(10, segW - 27), 18);
      l.alphaValue = alpha;
      [segs addSubview:l];
      if (k + 1 < n) {  // Arc: TabCellSlash, white (black) 30%
        SplitSlashView* s = [[SplitSlashView alloc] initWithFrame:NSMakeRect(sx + segW + 2, 6, slash - 4, 21)];
        [segs addSubview:s];
      }
    }
    segs.hidden = NO;
    cell.textField.hidden = YES;
    cell.imageView.hidden = YES;
  } else {
    segs.hidden = YES;
  }
  // Other windows: "Move to main window" sits at the right of the Today header (Arc: moveToMainWindow).
  NSButton* toMain = [cell viewWithTag:78];
  if (newTab && !toMain) {
    toMain = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"macwindow.and.cursorarrow"
                                                 accessibilityDescription:@"Move to main window"]
                                target:self action:@selector(moveShownToMainWindow:)];
    toMain.tag = 78;
    toMain.bordered = NO;
    toMain.toolTip = @"Move to main window";
    toMain.frame = NSMakeRect(cell.bounds.size.width - 28, 10, 22, 22);
    toMain.autoresizingMask = NSViewMinXMargin | NSViewMaxYMargin;
    [cell addSubview:toMain];
  }
  toMain.hidden = !newTab || [self isMainWindowController];
  // Arc: hovering the Today divider shows a small "Clear" at its right that archives the Today tabs.
  // Arc 1.177 (shots/arc/3/clear-hover-*): plain "Clear", its right end 18 pt in from the sidebar's edge.
  TodayTextButton* clear = [cell viewWithTag:83];
  if (newTab && !clear) {
    clear = [[TodayTextButton alloc] initWithFrame:NSZeroRect];
    clear.title = @"Clear";
    clear.target = self;
    clear.action = @selector(clearToday:);
    clear.tag = 83;
    clear.bordered = NO;
    clear.toolTip = @"Clear Today tabs";  // Arc's tooltip
    clear.autoresizingMask = NSViewMinXMargin | NSViewMinYMargin;
    [cell addSubview:clear];
  }
  if (clear) {
    clear.darkInk = dark;
    CGFloat cw = [clear textWidth] + 6;  // a little room to click left of the text
    clear.frame = NSMakeRect(cell.bounds.size.width - 10 - cw, cell.bounds.size.height - 10 - 8 - 1, cw, 16);
    clear.hidden = !newTab || !_todayHeaderHovered || _space.unpinned.children.count == 0;
    if (clear.hidden) clear.mouseInside = NO;
    clear.needsDisplay = YES;
    [cell.superview setNeedsDisplay:YES];
  }
  // Arc: "Tidy" (tooltip "Organize Today Tabs") sits left of Clear while Tidy Tabs is on.
  NSButton* tidy = [cell viewWithTag:85];
  if (newTab && clear && !tidy) {
    tidy = [NSButton buttonWithTitle:@"Tidy" target:self action:NSSelectorFromString(@"tidyTodayTabs:")];
    tidy.tag = 85;
    tidy.bordered = NO;
    tidy.image = [NSImage imageWithSystemSymbolName:@"wand.and.stars" accessibilityDescription:nil];
    tidy.imagePosition = NSImageLeading;
    tidy.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:9 weight:NSFontWeightSemibold];
    tidy.toolTip = @"Organize Today Tabs";  // Arc's tooltip
    tidy.autoresizingMask = NSViewMinXMargin | NSViewMinYMargin;
    [cell addSubview:tidy];
  }
  if (tidy) {
    NSColor* dim = SidebarInk(0.45);
    tidy.contentTintColor = dim;
    tidy.attributedTitle = [[NSAttributedString alloc]
        initWithString:@"Tidy"
            attributes:@{NSForegroundColorAttributeName : dim, NSFontAttributeName : [NSFont systemFontOfSize:11 weight:NSFontWeightMedium]}];
    [tidy sizeToFit];
    NSRect tf = tidy.frame;
    tf.origin = NSMakePoint(NSMaxX(clear.frame) - [clear textWidth] - 6 - tf.size.width, NSMinY(clear.frame));
    tidy.frame = tf;
    tidy.hidden = clear.hidden || !MaxFeatureOn(kSettingMaxTidyTabs);
  }
  if (!toMain.hidden) toMain.contentTintColor = SidebarInk(0.45);
  NSImage* image = nil;
  if (newTab) {
    image = [NSImage imageWithSystemSymbolName:@"plus" accessibilityDescription:@"New Tab"];
    cell.imageView.contentTintColor = SidebarInk(0.5);
  } else if (!a.isSection) {
    NSString* symbol = a.isFolder ? (a.liveKind ? @"dot.radiowaves.up.forward" : nil)
                                  : (a.noteID ? @"note.text" : (a.easelID ? @"scribble.variable" : nil));
    if (a.isSplit) symbol = a.splitHorizontal ? @"rectangle.split.1x2" : @"rectangle.split.2x1";
    if (a.crashed) symbol = @"exclamationmark.triangle";
    image = symbol ? [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil] : [self iconImageForItem:a];
    cell.imageView.contentTintColor = indigo ? [ArcDefaultTabText() colorWithAlphaComponent:0.85] : NSColor.secondaryLabelColor;
    if (a.isFolder && !a.liveKind) {
      BOOL open = [ov isItemExpanded:a];
      NSColor* accent = FolderAccent(_space.themeColors.count ? ColorFromHex(_space.themeColors.firstObject) : nil);
      NSColor* white = NSColor.whiteColor;
      image = dark ? FolderGlyphTinted(open, [accent blendedColorWithFraction:0.45 ofColor:white], accent)
                   : FolderGlyphTinted(open, [accent blendedColorWithFraction:0.2 ofColor:white],
                                       [accent blendedColorWithFraction:0.9 ofColor:white]);
      cell.imageView.contentTintColor = nil;
    }
  }
  if (a.iconEmoji.length && !a.isSection && !newTab) image = EmojiImage(a.iconEmoji, 16);  // Change Icon…
  cell.imageView.image = image;
  cell.imageView.identifier = a.iconEmoji.length && !a.isSection && !newTab ? [@"emoji:" stringByAppendingString:a.iconEmoji] : nil;
  NSProgressIndicator* spin = nil;
  for (NSView* v in cell.subviews)
    if ([v.identifier isEqual:@"spinner"]) spin = (NSProgressIndicator*)v;
  BOOL loading = NO;  // Arc 1.177 keeps the tab's icon while it loads; the bar above the card shows it instead
  if (loading && !spin) {
    spin = [[NSProgressIndicator alloc] initWithFrame:cell.imageView.frame];
    spin.style = NSProgressIndicatorStyleSpinning;
    spin.controlSize = NSControlSizeSmall;
    spin.displayedWhenStopped = NO;
    spin.identifier = @"spinner";
    spin.autoresizingMask = NSViewMaxYMargin;
    [cell addSubview:spin];
  }
  spin.frame = cell.imageView.frame;
  spin.hidden = !loading;
  cell.imageView.hidden = loading;
  if (loading) [spin startAnimation:nil];
  else [spin stopAnimation:nil];
  return cell;
}

#pragma mark Site icons

// Chromium's saved icons: this Space's own profile first, then (read-only) the same profile in Arc.
- (NSArray<NSString*>*)faviconDatabasesForSpace:(ArcSpace*)space {
  if (!space.profileDirectory.length) return @[];
  NSString* support = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject
      stringByAppendingPathComponent:@"NotArc"];
  NSString* prefix = self.selfTestProfiles ? @"SelfTest Space " : @"Space ";
  NSString* mine = [[support stringByAppendingPathComponent:[prefix stringByAppendingString:space.profileDirectory]]
      stringByAppendingPathComponent:@"Favicons"];
  NSString* arc = [[[ArcDataDirectory() stringByAppendingPathComponent:@"User Data"]
      stringByAppendingPathComponent:space.profileDirectory] stringByAppendingPathComponent:@"Favicons"];
  return @[ mine, arc ];
}

- (NSImage*)iconImageForItem:(ArcItem*)item {
  NSString* url = item.url.length ? item.url : item.pinnedURL;
  if (item.isSplit) url = item.children.firstObject.url;
  if (NSImage* page = NotArcChromePageIcon(url)) return page;  // Arc: History's blue clock, Chromium's own favicon
  ArcSpace* space = [self spaceOwningItem:item] ?: _space;
  __weak MainWindowController* weakSelf = self;
  NSImage* img = [[FaviconStore shared] iconForURL:url databases:[self faviconDatabasesForSpace:space]
                                            loaded:^{ [weakSelf queueIconRefresh]; }];
  if (img) return img;
  NSImage* globe = [NSImage imageWithSystemSymbolName:@"globe" accessibilityDescription:nil];
  [globe setTemplate:YES];
  return globe;
}

// A Favorite's site colours (open / hovered tile border and tint). nil while they're worked out in the background;
// the grid redraws when they're ready.
- (FaviconColors*)faviconColorsForItem:(ArcItem*)item {
  NSString* url = item.url.length ? item.url : item.pinnedURL;
  __weak MainWindowController* weakSelf = self;
  return [[FaviconColorStore shared] colorsForIcon:[self iconImageForItem:item] site:FaviconSiteKey(url)
                                             ready:^{ weakSelf.favoritesGridView.needsDisplay = YES; }];
}
- (NSView*)favoritesGridView { return _favGrid; }
// Favorites only: the page's <meta name="theme-color">, the fallback colour for icons with none (GitHub's black cat).
- (void)probeThemeColorInBrowser:(int)browserId url:(NSString*)url {
  ArcItem* item = [self itemForBrowser:browserId];
  ArcSpace* space = item ? [self spaceOwningItem:item] : nil;
  if (!item || ![url hasPrefix:@"http"] || ![space.favorites.children containsObject:item]) return;
  auto it = _browsers.find(browserId);
  if (it != _browsers.end()) it->second->GetMainFrame()->ExecuteJavaScript(kFaviconThemeColorJS.UTF8String, "", 0);
}
- (void)browser:(int)browserId themeColor:(NSString*)css {
  ArcItem* item = [self itemForBrowser:browserId];
  NSString* site = FaviconSiteKey([self itemCurrentURL:item]);
  if (site && [[FaviconColorStore shared] setThemeColor:css forSite:site]) _favGrid.needsDisplay = YES;
}

- (void)queueIconRefresh {
  if (_iconRefreshQueued) return;
  _iconRefreshQueued = YES;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10), dispatch_get_main_queue(), ^{
    self->_iconRefreshQueued = NO;
    NSInteger rows = self->_outline.numberOfRows;
    if (rows > 0)
      [self->_outline reloadDataForRowIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, (NSUInteger)rows)]
                                columnIndexes:[NSIndexSet indexSetWithIndex:0]];
    self->_favGrid.needsDisplay = YES;
  });
}

- (void)browser:(int)browserId faviconURL:(NSString*)iconURL {
  auto it = _browsers.find(browserId);
  ArcItem* item = [self itemForBrowserId:browserId];
  if (it == _browsers.end() || !item || !iconURL.length) return;
  NSString* page = [self itemCurrentURL:item];
  __weak MainWindowController* weakSelf = self;
  class Done : public CefDownloadImageCallback {
   public:
    explicit Done(void (^cb)(NSData*)) : cb_([cb copy]) {}
    void OnDownloadImageFinished(const CefString&, int, CefRefPtr<CefImage> image) override {
      NSData* png = nil;
      if (image && !image->IsEmpty()) {
        int w = 0, h = 0;
        CefRefPtr<CefBinaryValue> v = image->GetAsPNG(2.0f, true, w, h);
        if (!v) v = image->GetAsPNG(1.0f, true, w, h);
        if (v && v->GetSize()) {
          NSMutableData* d = [NSMutableData dataWithLength:v->GetSize()];
          v->GetData(d.mutableBytes, v->GetSize(), 0);
          png = d;
        }
      }
      void (^cb)(NSData*) = cb_;
      dispatch_async(dispatch_get_main_queue(), ^{ cb(png); });
    }
   private:
    void (^cb_)(NSData*);
    IMPLEMENT_REFCOUNTING(Done);
  };
  it->second->GetHost()->DownloadImage(iconURL.UTF8String, true, 32, false, new Done(^(NSData* png) {
    if (!png) return;
    [[FaviconStore shared] setIconData:png forURL:page];
    if (item.url.length && ![FaviconSiteKey(item.url) isEqualToString:FaviconSiteKey(page)])
      [[FaviconStore shared] setIconData:png forURL:item.url];
    [weakSelf queueIconRefresh];
  }));
}

#pragma mark Favorites grid

- (void)favoriteClicked:(ArcItem*)item {
  if (item.url.length) [self showItem:item];
  _favGrid.needsDisplay = YES;
}
- (BOOL)canDropFavorite:(id<NSDraggingInfo>)info {
  ArcItem* dragged = [self draggedItem:info];
  return dragged && _space.favorites && !dragged.isFolder && !dragged.isSplit && dragged.url.length;
}
// A drop on the grid: slot is the drop spot's place among the other tiles (the dragged one left out). A tab from the
// list keeps its address as the Favorite's home, like Move to Favorites; a Favorite moved within the grid keeps its own.
- (BOOL)acceptFavoriteDrop:(id<NSDraggingInfo>)info index:(NSUInteger)slot {
  if (![self canDropFavorite:info]) return NO;
  ArcItem* dragged = [self draggedItem:info];
  ArcItem* fav = _space.favorites;
  NSMutableArray<ArcItem*>* others = [_favGrid.items mutableCopy];
  [others removeObject:dragged];
  NSUInteger index = slot < others.count ? [fav.children indexOfObject:others[slot]]
                     : others.count      ? [fav.children indexOfObject:others.lastObject] + 1
                                         : fav.children.count;
  if (index == NSNotFound || index > fav.children.count) index = fav.children.count;
  BOOL fromFavorites = [self sectionContaining:dragged] == fav;
  if ([self parentOfItem:dragged].isSplit) [self detachFromSplit:dragged keep:YES];
  BOOL moved = [self moveItem:dragged toParent:fav index:(NSInteger)index];
  if (moved && !fromFavorites) [self markPinnedURLs:dragged];
  [self updateFavoritesGrid];
  if (moved) ReorderHaptic();  // Arc: haptic feedback when reordering
  return moved;
}
- (void)favoritesGridNeedsLayout { [self layoutSidebar]; }
- (void)favoritesGridDragEnded { [self updateFavoritesGrid]; }
- (NSArray<NSString*>*)favoriteTileTitles {  // tests
  NSMutableArray* out = [NSMutableArray array];
  for (ArcItem* f in _favGrid.items) [out addObject:f.displayTitle ?: @""];
  return out;
}
- (NSRect)favoritesGridFrame { return _favGrid.hidden ? NSZeroRect : [_favGrid convertRect:_favGrid.bounds toView:nil]; }  // tests
- (void)favoritesGridMouseForTest:(NSEventType)type tile:(NSUInteger)tile dx:(CGFloat)dx dy:(CGFloat)dy {
  NSPoint p = [_favGrid convertPoint:NSMakePoint(NSMidX([_favGrid tileRect:tile]) + dx, NSMidY([_favGrid tileRect:tile]) + dy) toView:nil];
  NSEvent* e = [NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                              windowNumber:self.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
  if (type == NSEventTypeLeftMouseDown) [_favGrid mouseDown:e];
  else if (type == NSEventTypeLeftMouseDragged) [_favGrid mouseDragged:e];
  else [_favGrid mouseUp:e];
}
- (BOOL)favoritesDragActiveForTest { return _favGrid.ownDrag; }
- (NSDragOperation)favoritesGridDragForTest:(id<NSDraggingInfo>)info phase:(NSInteger)phase {
  if (phase == 0) return [_favGrid draggingEntered:info];
  if (phase == 1) return [_favGrid draggingUpdated:info];
  if (phase == 2) { [_favGrid draggingExited:info]; return NSDragOperationNone; }
  return [_favGrid performDragOperation:info] ? NSDragOperationMove : NSDragOperationNone;
}
- (void)favoritesDragEndForTest:(NSDragOperation)operation { [_favGrid endDrag]; }  // AppKit ends drops and cancels alike
- (NSPoint)favoritesSlotPointForTest:(NSUInteger)slot count:(NSUInteger)count {
  NSRect r = [_favGrid tileRect:slot count:count];
  return [_favGrid convertPoint:NSMakePoint(NSMidX(r), NSMidY(r)) toView:nil];
}
- (NSInteger)favoritesDropIndexForTest { return _favGrid.dropIndex; }
- (NSString*)favoritesGridStateForTest {
  return [NSString stringWithFormat:@"slots=%lu spot=%d drop=%ld dragging=%d animating=%d height=%.0f", (unsigned long)_favGrid.slots.count,
                                    _favGrid.dropIndex >= 0, (long)_favGrid.dropIndex, _favGrid.dragItem != nil, _favGrid.animating,
                                    NSHeight(_favGrid.frame)];
}
- (NSRect)favoriteShownRectForTest:(ArcItem*)item { return item.itemID ? [_favGrid shownRectForKey:item.itemID] : NSZeroRect; }
- (NSRect)favoriteTargetRectForTest:(ArcItem*)item { return item.itemID ? [_favGrid targetRectForKey:item.itemID] : NSZeroRect; }
- (NSInteger)favoriteTileIndexForTest:(ArcItem*)item {
  NSUInteger i = [_favGrid.items indexOfObject:item];
  return i == NSNotFound ? -1 : (NSInteger)i;
}
// Favorite colours (tests): the grid drawn into a bitmap (flipped: row 0 is the top), in light or dark.
- (NSBitmapImageRep*)favoritesGridSnapshotForTest:(BOOL)dark {
  NSAppearance* was = _favGrid.appearance;
  _favGrid.appearance = [NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
  NSBitmapImageRep* grid = [_favGrid bitmapImageRepForCachingDisplayInRect:_favGrid.bounds];
  [_favGrid cacheDisplayInRect:_favGrid.bounds toBitmapImageRep:grid];
  _favGrid.appearance = was;
  // Over a sidebar-like backdrop (Arc's default dark indigo, or a light lilac), as it's seen.
  NSBitmapImageRep* rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:grid.pixelsWide
      pixelsHigh:grid.pixelsHigh bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
      colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
  rep = [rep bitmapImageRepByRetaggingWithColorSpace:NSColorSpace.sRGBColorSpace];
  [NSGraphicsContext saveGraphicsState];
  NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
  NSRect all = NSMakeRect(0, 0, grid.pixelsWide, grid.pixelsHigh);
  [(dark ? [NSColor colorWithSRGBRed:0.09 green:0.06 blue:0.25 alpha:1] : [NSColor colorWithSRGBRed:0.88 green:0.86 blue:0.93 alpha:1]) setFill];
  NSRectFill(all);
  [grid drawInRect:all fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:NO hints:nil];
  [NSGraphicsContext restoreGraphicsState];
  return rep;
}
- (NSRect)favoriteTileRectForTest:(ArcItem*)item {
  NSInteger i = [self favoriteTileIndexForTest:item];
  return i < 0 ? NSZeroRect : [_favGrid tileRect:(NSUInteger)i];
}
- (void)favoritesGridHoverForTest:(ArcItem*)item {
  _favGrid.hovered = item ? [self favoriteTileIndexForTest:item] : -1;
  _favGrid.needsDisplay = YES;
}
- (NSUInteger)favoritesGridDrawCountForTest { return _favGrid.drawCount; }
- (BOOL)favoritesGlowAnimatingForTest { return _favGrid.glowAnimating; }
- (void)favoritesGridDisplayForTest { [_favGrid displayIfNeeded]; }
- (void)favoritesHoldDragForShots:(NSUInteger)tile slot:(NSInteger)slot {
  [self favoritesGridMouseForTest:NSEventTypeLeftMouseDown tile:tile dx:0 dy:0];
  [self favoritesGridMouseForTest:NSEventTypeLeftMouseDragged tile:tile dx:14 dy:6];
  ArcItem* it = _favGrid.dragItem;
  if (!it) return;
  if (slot < 0) [_favGrid leaveDrag];
  else [_favGrid changeSlots:^{ self->_favGrid.dropIndex = slot; } landing:nil];
}
- (NSImage*)favoriteLiftedImageForTest:(NSUInteger)tile {
  return tile < _favGrid.items.count ? [_favGrid liftedImageFor:_favGrid.items[tile] size:[_favGrid tileRect:tile].size] : nil;
}
- (BOOL)sidebarDropForTest:(id<NSDraggingInfo>)info parent:(ArcItem*)parent index:(NSInteger)index {
  if ([self outlineView:_outline validateDrop:info proposedItem:parent proposedChildIndex:index] == NSDragOperationNone) return NO;
  return [self outlineView:_outline acceptDrop:info item:parent childIndex:index];
}
- (NSRect)spaceHeaderFrame { return [_spaceHeader convertRect:_spaceHeader.bounds toView:nil]; }  // tests
- (BOOL)defaultThemeShown { return !_themeView.hidden && [self usingDefaultTheme]; }  // tests

#pragma mark Media

static NSString* const kMediaProbeJS =
    @"(function(){var m=[].slice.call(document.querySelectorAll('video,audio'));"
     "var on=m.some(function(e){return !e.paused&&!e.ended&&e.readyState>2&&!e.muted&&e.volume>0;});"
     "var held=m.some(function(e){return e.__notarcPaused;});"
     "var s=navigator.mediaSession,md=s&&s.metadata,h=window.__notarcMSActions||{},art='';"
     "if(md&&md.artwork&&md.artwork.length)art=md.artwork[md.artwork.length-1].src||'';"
     "var pe=document.pictureInPictureElement,pm=pe||m.find(function(e){return !e.paused;})||"
     "m.find(function(e){return e.currentTime>0;})||m[0];"
     "var meta=JSON.stringify({t:md?md.title:'',a:md?(md.artist||md.album||''):'',art:art,"
     "prev:!!h.previoustrack,next:!!h.nexttrack,pip:!!pe,"
     "vid:m.some(function(e){return e.tagName=='VIDEO'&&e.videoWidth>0;}),"
     "ct:pm?pm.currentTime:0,dur:pm&&isFinite(pm.duration)?pm.duration:0});"
     "console.log('__notarc_media__:'+(on?'playing':(held?'paused':'none'))+'|'+m.map(function(e){"
     "return [e.paused,e.ended,e.readyState,e.muted,e.volume,e.error&&e.error.code].join(',');}).join(';')+'|'+meta);})()";
// Remembers which media actions the page handles (previous / next track), so the mini player can offer them.
static NSString* const kMediaSessionHookJS =
    @"(()=>{const s=navigator.mediaSession;if(!s||window.__notarcMSHook)return;window.__notarcMSHook=1;"
    @"window.__notarcMSActions={};const o=s.setActionHandler.bind(s);"
    @"s.setActionHandler=(n,f)=>{window.__notarcMSActions[n]=f;return o(n,f);};})()";
// Runs the page's own previous / next track handler; a page without one skips 10 s back or forward instead.
static NSString* MediaActionJS(NSString* action) {
  int seek = [action isEqual:@"nexttrack"] ? 10 : -10;
  return [NSString stringWithFormat:@"(()=>{const f=(window.__notarcMSActions||{})['%@'];if(f){f({action:'%@'});return;}"
                                    @"for(const e of document.querySelectorAll('video,audio'))if(!e.paused)"
                                    @"e.currentTime=Math.max(0,e.currentTime+(%d));})()",
                                    action, action, seek];
}
static NSString* const kMediaPauseJS =
    @"(function(){[].slice.call(document.querySelectorAll('video,audio')).forEach(function(e){"
     "if(!e.paused){e.__notarcPaused=true;e.pause();}});})()";
static NSString* const kMediaResumeJS =
    @"(function(){[].slice.call(document.querySelectorAll('video,audio')).forEach(function(e){"
     "if(e.__notarcPaused){e.__notarcPaused=false;e.play();}});})()";

- (ArcItem*)itemForBrowserId:(int)browserId {
  for (ArcSpace* sp in _spaces)
    for (ArcItem* t in sp.allTabs)
      if (t.browserId == browserId) return t;
  return nil;
}

// Remembers the camera/mic streams a page asks for, so the sidebar's call buttons can turn them off.
static NSString* const kCallHookJS =
    @"(()=>{if(window.__notarcHook)return;window.__notarcHook=1;window.__notarcStreams=[];"
    @"const md=navigator.mediaDevices;if(!md||!md.getUserMedia)return;const g=md.getUserMedia.bind(md);"
    @"md.getUserMedia=c=>g(c).then(s=>{window.__notarcStreams.push(s);return s;});})()";

- (void)installCallHookInBrowser:(int)browserId {
  auto it = _browsers.find(browserId);
  if (it == _browsers.end()) return;
  CefRefPtr<CefFrame> f = it->second->GetMainFrame();
  f->ExecuteJavaScript(kCallHookJS.UTF8String, f->GetURL(), 0);
  f->ExecuteJavaScript(kMediaSessionHookJS.UTF8String, f->GetURL(), 0);
}

- (void)runJS:(NSString*)js inItem:(ArcItem*)item {  // also used by the self-test
  auto it = _browsers.find(item.browserId);
  if (it == _browsers.end()) return;
  CefRefPtr<CefFrame> f = it->second->GetMainFrame();
  f->ExecuteJavaScript(js.UTF8String, f->GetURL(), 0);
}

- (void)probeMediaInItem:(ArcItem*)item { [self runJS:kMediaProbeJS inItem:item]; }

- (void)pollMediaNow {
  for (auto& kv : _browsers) {
    CefRefPtr<CefFrame> f = kv.second->GetMainFrame();
    if (f) f->ExecuteJavaScript(kMediaProbeJS.UTF8String, f->GetURL(), 0);
  }
}

- (void)browser:(int)browserId mediaState:(NSString*)state info:(NSString*)info {
  ArcItem* item = [self itemForBrowserId:browserId];
  if (!item) return;
  BOOL playing = [state isEqualToString:@"playing"], paused = [state isEqualToString:@"paused"];
  NSRange j = [info rangeOfString:@"|{"];
  NSDictionary* meta = j.location == NSNotFound ? nil
      : [NSJSONSerialization JSONObjectWithData:[[info substringFromIndex:j.location + 1] dataUsingEncoding:NSUTF8StringEncoding]
                                        options:0 error:nil];
  if ([meta isKindOfClass:NSDictionary.class]) {
    NSString* (^str)(NSString*) = ^NSString*(NSString* k) {
      id v = meta[k];
      return [v isKindOfClass:NSString.class] && [v length] ? v : nil;
    };
    BOOL changed = ![str(@"t") ?: @"" isEqual:item.mediaTitle ?: @""] || ![str(@"a") ?: @"" isEqual:item.mediaArtist ?: @""] ||
                   ![str(@"art") ?: @"" isEqual:item.mediaArtworkURL ?: @""] || [meta[@"prev"] boolValue] != item.mediaCanPrevious ||
                   [meta[@"next"] boolValue] != item.mediaCanNext;
    item.mediaTitle = str(@"t");
    item.mediaArtist = str(@"a");
    item.mediaArtworkURL = str(@"art");
    item.mediaCanPrevious = [meta[@"prev"] boolValue];
    item.mediaCanNext = [meta[@"next"] boolValue];
    BOOL hadVideo = item.mediaHasVideo;
    item.mediaHasVideo = [meta[@"vid"] boolValue];
    item.mediaCurrentTime = [meta[@"ct"] doubleValue];
    item.mediaDuration = [meta[@"dur"] doubleValue];
    changed |= hadVideo != item.mediaHasVideo;
    // The page's own picture-in-picture state (it may start or end PiP itself), except just after NotArc changed it.
    if (meta[@"pip"] && (!_pipGuardUntil || _pipGuardUntil.timeIntervalSinceNow < 0)) {
      BOOL pip = [meta[@"pip"] boolValue];
      if (pip != item.inPictureInPicture) {
        item.inPictureInPicture = pip;
        if (!pip && _floatItem == item) [self endFloatControls];
        if (pip && !_floatItem) [self adoptVideoWindowOfItem:item before:nil tries:10];
        changed = YES;
      }
    }
    if (_floatItem == item) {
      _float.progress = item.mediaDuration > 0 ? item.mediaCurrentTime / item.mediaDuration : -1;
      if (playing || paused) _float.playing = playing;
    }
    if (changed) [self updateMediaBar];
  }
  if (playing && item.mediaDismissed) {  // it plays again: the mini player may show it again
    item.mediaDismissed = NO;
    [self updateMediaBar];
  }
  if (playing == item.mediaPlaying && paused == item.mediaPaused) return;
  item.mediaPlaying = playing;
  item.mediaPaused = paused;
  if ([_outline rowForItem:item] >= 0) [_outline reloadItem:item];
  [self updateMediaBar];
}

// The page's camera / microphone use changed (CEF reports it); a call tab gets call controls in the sidebar bar.
- (void)browser:(int)browserId captureVideo:(BOOL)video audio:(BOOL)audio {
  ArcItem* item = [self itemForBrowserId:browserId];
  if (!item) return;
  item.usingCamera = video;
  item.usingMic = audio;
  if (!audio) item.micMuted = NO;
  if (!video) item.cameraOff = NO;
  [self updateMediaBar];
}

- (ArcItem*)callItem {
  for (ArcSpace* s in _spaces)
    for (ArcItem* t in s.allTabs)
      if (t.browserId && (t.usingMic || t.usingCamera)) return t;
  return nil;
}

// Turns the page's own tracks on or off, like the mute buttons in Meet or Zoom: the call keeps the devices,
// the other side gets silence / a black frame. Streams are the ones the page asked for (see kCallHookJS).
- (void)setCallTrack:(NSString*)kind enabled:(BOOL)enabled inItem:(ArcItem*)item {
  [self runJS:[NSString stringWithFormat:@"(()=>{for(const s of window.__notarcStreams||[])for(const t of s.get%@Tracks())"
                                          @"t.enabled=%@;})()", kind, enabled ? @"true" : @"false"]
       inItem:item];
}

- (void)toggleCallMic:(ArcItem*)item {
  if (!item.usingMic) return;
  item.micMuted = !item.micMuted;
  [self setCallTrack:@"Audio" enabled:!item.micMuted inItem:item];
  [self updateMediaBar];
}

- (void)toggleCallCamera:(ArcItem*)item {
  if (!item.usingCamera) return;
  item.cameraOff = !item.cameraOff;
  [self setCallTrack:@"Video" enabled:!item.cameraOff inItem:item];
  [self updateMediaBar];
}

#pragma mark Calendar (#56)

// Refreshes once a minute while "Show next meeting" is on. The bar shows from 10 minutes before a meeting until it
// ends (Arc's lead time isn't in its data; 10 minutes is NotArc's call), with Join when the event has a call link.
- (void)applyCalendarSetting {
  BOOL on = SettingBool(kSettingCalendar);
  [_meetingTimer invalidate];
  _meetingTimer = nil;
  if (!on) {
    _todayEvents = nil;
    [self updateMeetingBar];
    return;
  }
  __weak MainWindowController* weakSelf = self;
  void (^refresh)(void) = ^{
    if (weakSelf.selfTestProfiles) return;  // tests feed events directly; never ask macOS for Calendar access
    CalendarLoadToday(^(NSArray<CalendarEvent*>* events, BOOL allowed) {
      MainWindowController* me = weakSelf;
      if (!me) return;
      me->_todayEvents = events;
      [me updateMeetingBar];
    });
  };
  refresh();
  _meetingTimer = [NSTimer scheduledTimerWithTimeInterval:60 repeats:YES block:^(NSTimer*) { refresh(); }];
}
- (void)showMeetingForVisualShots {  // --visual-shots only (memory-only settings)
  NSDate* now = [NSDate date];
  CalendarEvent* e = [CalendarEvent new];
  e.title = @"Design review";
  e.start = [now dateByAddingTimeInterval:300];
  e.end = [now dateByAddingTimeInterval:1800];
  e.meetingURL = @"https://meet.google.com/abc-defg-hij";
  SettingSetBool(kSettingCalendar, YES);
  [self setCalendarEventsForTest:@[ e ] now:now];
}
- (void)setCalendarEventsForTest:(NSArray<CalendarEvent*>*)events now:(NSDate*)now {
  _todayEvents = events;
  _calendarTestNow = now;
  [self updateMeetingBar];
}
- (void)updateMeetingBar {
  NSDate* now = _calendarTestNow ?: NSDate.date;
  CalendarEvent* e = SettingBool(kSettingCalendar) ? NextMeeting(_todayEvents, now, 10 * 60) : nil;
  _meeting = e;
  if (e) {
    _meetingTitle.stringValue = [NSString stringWithFormat:@"%@ \u00B7 %@", e.title, MeetingTimeLabel(e, now)];
    _meetingTitle.toolTip = e.title;
    _meetingJoin.hidden = !e.meetingURL.length;
  }
  if (_meetingBar.hidden == !e) return;
  _meetingBar.hidden = !e;
  [self layoutSidebar];
}
- (void)updateReady:(NSNotification*)n {
  NSString* version = n.userInfo[@"version"];
  ((NSTextField*)[_updateBanner viewWithTag:1]).stringValue = [NSString stringWithFormat:@"NotArc %@ is ready", version ?: @""];
  _updateBanner.hidden = NO;
  [self layoutSidebar];
}
- (void)hideUpdateBannerForTest {
  _updateBanner.hidden = YES;
  _restartToUpdateClicks = 0;
  [self layoutSidebar];
}
- (IBAction)restartToUpdate:(id)sender {
  if (self.selfTestProfiles) {  // tests count the click; they never quit
    ++_restartToUpdateClicks;
    return;
  }
  [[Updater shared] installReadyUpdate];
}
- (NSString*)updateBannerState {  // tests (V27)
  NSRect sb = _sidebarScroll.frame;
  return [NSString stringWithFormat:@"shown=%d text=%@ button=%@ belowTabs=%d clicks=%ld", !_updateBanner.hidden,
                                    ((NSTextField*)[_updateBanner viewWithTag:1]).stringValue,
                                    ((NSButton*)[_updateBanner viewWithTag:2]).title,
                                    _updateBanner.hidden || NSMaxY(_updateBanner.frame) <= NSMinY(sb), (long)_restartToUpdateClicks];
}
- (NSString*)meetingBarText { return _meetingBar.hidden ? nil : _meetingTitle.stringValue; }  // tests
- (BOOL)meetingJoinShown { return !_meetingBar.hidden && !_meetingJoin.hidden; }
- (IBAction)joinMeeting:(id)sender {
  NSString* url = _meeting.meetingURL;
  if (!url.length) return;
  // Zoom, Teams and FaceTime links hand over to their apps (the site asks first); Meet and the rest open as a tab.
  [self openInNewTab:url];
}
- (IBAction)toggleCalendar:(id)sender {
  SettingSetBool(kSettingCalendar, !SettingBool(kSettingCalendar));
  [self applyCalendarSetting];
}
- (NSArray<CalendarEvent*>*)todayEvents { return _todayEvents; }

#pragma mark Favorite previews (#57)

// Arc showed a preview when you hovered some Favorites. NotArc does it for Gmail (newest unread emails, from Gmail's
// own feed with the Space's sign-in; click one to open it in a Peek) and for calendar sites (today's events from
// the Mac's Calendar, when that's turned on). Other Favorites just get the unread badge (#20).
NSString* FavoritePreviewKind(NSString* url) {
  NSURL* u = [NSURL URLWithString:url ?: @""];
  NSString* host = u.host.lowercaseString ?: @"", *path = u.path.lowercaseString ?: @"";
  if ([host isEqualToString:@"mail.google.com"]) return @"gmail";
  if ([host isEqualToString:@"calendar.google.com"] || [host isEqualToString:@"calendar.proton.me"] ||
      [host hasSuffix:@"cal.com"] || (([host hasPrefix:@"outlook."] || [host hasSuffix:@".icloud.com"] ||
                                        [host isEqualToString:@"www.icloud.com"]) && [path containsString:@"calendar"]))
    return @"calendar";
  return nil;
}
- (void)dismissFavoritesHint {  // Arc: the x closes the empty-Favorites box in every window, for good
  SettingSetBool(kSettingFavoritesHintDismissed, YES);
  for (MainWindowController* w in gWindows) [w updateFavoritesGrid];
}
- (BOOL)favoritesHintShownForTest { return [_favGrid hintShown] && !_favGrid.hidden && NSHeight(_favGrid.frame) == kFavHintHeight; }
- (NSRect)favoritesHintFrameForTest {  // in the sidebar, y = points from its top
  NSRect r = [_favGrid convertRect:_favGrid.bounds toView:_sidebar];
  if (!_sidebar.isFlipped) r.origin.y = NSHeight(_sidebar.bounds) - NSMaxY(r);
  return r;
}
- (void)clickFavoritesHintCloseForTest {
  NSRect r = [_favGrid hintCloseRect];
  NSPoint p = [_favGrid convertPoint:NSMakePoint(NSMidX(r), NSMidY(r)) toView:nil];
  for (NSEventType t : {NSEventTypeLeftMouseDown, NSEventTypeLeftMouseUp}) {
    NSEvent* e = [NSEvent mouseEventWithType:t location:p modifierFlags:0 timestamp:0 windowNumber:self.window.windowNumber
                                     context:nil eventNumber:0 clickCount:1 pressure:1];
    if (t == NSEventTypeLeftMouseDown) [_favGrid mouseDown:e]; else [_favGrid mouseUp:e];
  }
}
- (void)favoriteHovered:(ArcItem*)item rect:(NSRect)rect {
  if (item == _favPreviewItem) return;
  _favPreviewItem = item;
  [_favPreviewTimer invalidate];
  [_favPreview close];
  _favPreview = nil;
  NSString* kind = FavoritePreviewKind([self itemCurrentURL:item]);
  if (!kind) return;
  __weak MainWindowController* weakSelf = self;
  _favPreviewTimer = [NSTimer scheduledTimerWithTimeInterval:0.6 repeats:NO block:^(NSTimer*) {
    [weakSelf loadFavoritePreview:item kind:kind rect:rect];
  }];
}
- (void)loadFavoritePreview:(ArcItem*)item kind:(NSString*)kind rect:(NSRect)rect {
  __weak MainWindowController* weakSelf = self;
  if ([kind isEqualToString:@"gmail"]) {
    SpaceFetch([self contextForSpace:_space], kGmailFeedURL, nil, ^(NSInteger status, NSData* body, NSString*) {
      MainWindowController* me = weakSelf;
      if (!me || me->_favPreviewItem != item) return;
      [me showFavoritePreviewRows:[me gmailPreviewRows:status body:body] title:@"Gmail" rect:rect];
    });
    return;
  }
  NSArray* rows = SettingBool(kSettingCalendar) ? [self calendarPreviewRows:_todayEvents now:NSDate.date]
                                                : @[ @{@"text" : @"Turn on \u201CShow my next meeting from Calendar\u201D in Settings to see today\u2019s events here."} ];
  [self showFavoritePreviewRows:rows title:@"Today" rect:rect];
}
- (NSArray<NSDictionary*>*)gmailPreviewRows:(NSInteger)status body:(NSData*)body {
  if (status != 200 || ![[[NSString alloc] initWithData:body ?: NSData.data encoding:NSUTF8StringEncoding] containsString:@"<feed"])
    return @[ @{@"text" : @"Sign in to Gmail in this Space to see your unread email here."} ];
  NSArray* entries = GmailFeedEntries(body);
  if (!entries.count) return @[ @{@"text" : @"No unread email."} ];
  NSMutableArray* rows = [NSMutableArray array];
  for (NSDictionary* e in [entries subarrayWithRange:NSMakeRange(0, MIN(entries.count, (NSUInteger)6))])
    [rows addObject:@{@"text" : [NSString stringWithFormat:@"%@ \u2014 %@", e[@"name"] ?: e[@"email"] ?: @"", e[@"title"] ?: @""],
                      @"url" : e[@"link"] ?: @""}];
  return rows;
}
- (NSArray<NSDictionary*>*)calendarPreviewRows:(NSArray<CalendarEvent*>*)events now:(NSDate*)now {
  NSMutableArray* rows = [NSMutableArray array];
  NSDateFormatter* f = [NSDateFormatter new];
  f.timeStyle = NSDateFormatterShortStyle;
  for (CalendarEvent* e in events) {
    if ([e.end compare:now] != NSOrderedDescending) continue;
    NSString* when = e.allDay ? @"All day" : [f stringFromDate:e.start];
    [rows addObject:@{@"text" : [NSString stringWithFormat:@"%@  %@", when, e.title], @"url" : e.meetingURL ?: @""}];
    if (rows.count == 6) break;
  }
  return rows.count ? rows : @[ @{@"text" : @"Nothing else today."} ];
}
- (void)showFavoritePreviewRows:(NSArray<NSDictionary*>*)rows title:(NSString*)title rect:(NSRect)rect {
  _lastFavoritePreview = rows;
  if (self.selfTestProfiles && !self.window.isVisible) return;
  NSStackView* stack = [NSStackView new];
  stack.orientation = NSUserInterfaceLayoutOrientationVertical;
  stack.alignment = NSLayoutAttributeLeading;
  stack.spacing = 4;
  stack.edgeInsets = NSEdgeInsetsMake(10, 12, 10, 12);
  NSTextField* head = [NSTextField labelWithString:title];
  head.font = [NSFont boldSystemFontOfSize:13];
  [stack addArrangedSubview:head];
  for (NSDictionary* r in rows) {
    NSButton* b = [NSButton buttonWithTitle:r[@"text"] target:self action:@selector(favoritePreviewRowClicked:)];
    b.bordered = NO;
    b.alignment = NSTextAlignmentLeft;
    b.font = [NSFont systemFontOfSize:12];
    b.lineBreakMode = NSLineBreakByTruncatingTail;
    b.toolTip = r[@"text"];
    b.identifier = r[@"url"];
    b.enabled = [r[@"url"] length] > 0;
    [b.widthAnchor constraintLessThanOrEqualToConstant:300].active = YES;
    [stack addArrangedSubview:b];
  }
  NSViewController* vc = [NSViewController new];
  vc.view = stack;
  stack.frame = NSMakeRect(0, 0, 324, stack.fittingSize.height);
  _favPreview = [NSPopover new];
  _favPreview.contentViewController = vc;
  _favPreview.behavior = NSPopoverBehaviorTransient;
  _favPreview.animates = NO;
  [_favPreview showRelativeToRect:rect ofView:_favGrid preferredEdge:NSRectEdgeMaxX];
}
- (void)favoritePreviewRowClicked:(NSButton*)sender {
  [_favPreview close];
  if (sender.identifier.length) [self openPeek:sender.identifier];
}
- (NSArray<NSDictionary*>*)lastFavoritePreview { return _lastFavoritePreview; }  // tests

- (BOOL)callControlsShown { return !_mediaBar.hidden && (!_callMic.hidden || !_callCam.hidden); }

- (IBAction)callBarMic:(id)sender { [self toggleCallMic:[self callItem]]; }
- (IBAction)callBarCamera:(id)sender { [self toggleCallCamera:[self callItem]]; }

- (void)updateMediaBar {
  ArcItem* call = [self callItem];
  _callMic.hidden = !call || !call.usingMic;
  _callCam.hidden = !call || !call.usingCamera;
  // Any Space (and so any profile) of this window: the sound keeps playing in the background when you switch (V80).
  // Not while it floats (the float has its own controls), and not after its X until it plays again.
  ArcItem* pick = nil;
  auto eligible = [&](ArcItem* t) {
    return t != _shown && t.browserId && _browsers.count(t.browserId) && (t.mediaPlaying || t.mediaPaused) &&
           !t.inPictureInPicture && !t.mediaDismissed;
  };
  if (!call) {
    for (ArcSpace* sp in _spaces)
      for (ArcItem* t in sp.allTabs)
        if (eligible(t) && (!pick || (t.mediaPlaying && !pick.mediaPlaying))) pick = t;
    // The bar keeps the tab it shows (paused or not) unless another tab is playing and this one isn't.
    if (_mediaItem && _mediaItem != pick && eligible(_mediaItem) && (_mediaItem.mediaPlaying || !pick.mediaPlaying))
      pick = _mediaItem;
  }
  ArcItem* item = call ?: pick;
  _mediaItem = item;
  BOOL show = item != nil;
  if (show) {
    // Arc's bar: site icon, back, play/pause, forward and the speaker, spread evenly; a call swaps in mic and camera.
    _mediaPlay.hidden = _mediaPrev.hidden = _mediaNext.hidden = _mediaMute.hidden = call != nil;
    if (call) {
      _callMic.image = [NSImage imageWithSystemSymbolName:call.micMuted ? @"mic.slash.fill" : @"mic.fill" accessibilityDescription:nil];
      _callMic.contentTintColor = call.micMuted ? NSColor.systemRedColor : nil;
      _callCam.image = [NSImage imageWithSystemSymbolName:call.cameraOff ? @"video.slash.fill" : @"video.fill" accessibilityDescription:nil];
      _callCam.contentTintColor = call.cameraOff ? NSColor.systemRedColor : nil;
      _callMic.toolTip = call.micMuted ? @"Unmute microphone" : @"Mute microphone";
      _callCam.toolTip = call.cameraOff ? @"Turn camera on" : @"Turn camera off";
    } else {
      _mediaPlay.image = [NSImage imageWithSystemSymbolName:item.mediaPlaying ? @"pause.fill" : @"play.fill"
                                   accessibilityDescription:item.mediaPlaying ? @"Pause" : @"Play"];
      _mediaPlay.toolTip = item.mediaPlaying ? @"Pause" : @"Play";
      // Arc dims back and forward when the page has no previous / next track handler (shots/arc/3/media-away-*).
      _mediaPrev.enabled = item.mediaCanPrevious;
      _mediaNext.enabled = item.mediaCanNext;
      double vol = item.mediaVolume > 0 ? item.mediaVolume : 1;
      _mediaMute.image = [NSImage imageWithSystemSymbolName:item.audioMuted ? @"speaker.slash.fill"
                                                            : vol < 0.5      ? @"speaker.wave.1.fill"
                                                                             : @"speaker.wave.3.fill"
                                   accessibilityDescription:nil];
    }
    NSString* host = [NSURL URLWithString:item.url ?: @""].host ?: @"";
    if ([host hasPrefix:@"www."]) host = [host substringFromIndex:4];
    _mediaTitle.stringValue = (!call && item.mediaTitle.length) ? item.mediaTitle : MediaBarTitle(item.displayTitle);
    _mediaHoverTitle.stringValue = _mediaTitle.stringValue;
    _mediaSubtitle.stringValue = (!call && item.mediaArtist.length) ? item.mediaArtist : host;
    // Arc shows no text in the bar; what's playing is the icon's tooltip.
    _mediaArt.toolTip = _mediaSubtitle.stringValue.length
                            ? [NSString stringWithFormat:@"%@ — %@", _mediaTitle.stringValue, _mediaSubtitle.stringValue]
                            : _mediaTitle.stringValue;
    [self updateMediaArtworkFor:item];
    [self layoutMediaCard];
  }
  if (_mediaBar.hidden == !show) return;
  _mediaBar.hidden = !show;
  [self layoutSidebar];
}

// Arc (Omar's screenshot, 1x): the bar is black ~60% over the Space colour, 8 pt corners; the site icon (16 pt) sits
// 14 pt in and the four controls follow at even 53 pt steps, the speaker last, all in white ~65%.
- (void)layoutMediaCard {
  BOOL dark = IsDark(_sidebar);
  // Arc 1.177 (shots/arc/3/media-away-*): nearly opaque, 253,253,255 over a 208,221,235 sidebar; dark 4,6,39 over 17,16,46.
  _mediaBar.layer.backgroundColor = (dark ? [NSColor colorWithWhite:0 alpha:0.75] : [NSColor colorWithWhite:1 alpha:0.97]).CGColor;
  NSColor* fg = dark ? [NSColor colorWithSRGBRed:0.667 green:0.667 blue:0.702 alpha:1] : [NSColor colorWithWhite:0 alpha:0.6];
  _mediaTitle.hidden = _mediaSubtitle.hidden = YES;
  // V79: under the pointer the card grows up to 64 pt: the title, Open Picture in Picture (videos only) and Close
  // Mini Player on a row of their own above the controls (Omar's Arc screenshot, 1x). A call keeps the slim bar.
  BOOL hover = ((MediaCardView*)_mediaBar).inside && _callMic.hidden && _callCam.hidden && _mediaItem;
  NSRect card = _mediaBar.frame;
  card.size.height = hover ? 2 * kMediaCardHeight : kMediaCardHeight;
  if (!NSEqualRects(card, _mediaBar.frame)) {
    _mediaBar.frame = card;
    [self layoutSidebar];  // the list above makes room for the taller card
  }
  CGFloat W = NSWidth(_mediaBar.bounds), first = 21.5, step = (W - 22 - first) / 4;
  _mediaHoverTitle.hidden = _mediaClose.hidden = !hover;
  _mediaReopen.hidden = !hover || !_mediaItem.mediaHasVideo;
  if (hover) {
    CGFloat row = kMediaCardHeight;
    _mediaClose.frame = NSMakeRect(round(W - 17 - 12), row + (kMediaCardHeight - 24) / 2, 24, 24);
    _mediaReopen.frame = NSMakeRect(round(W - 49 - 12), row + (kMediaCardHeight - 24) / 2, 24, 24);
    CGFloat right = (_mediaReopen.hidden ? NSMinX(_mediaClose.frame) : NSMinX(_mediaReopen.frame)) - 6;
    _mediaHoverTitle.frame = NSMakeRect(first - 8, row + (kMediaCardHeight - 17) / 2, right - (first - 8), 17);
    _mediaHoverTitle.textColor = dark ? [NSColor colorWithWhite:1 alpha:0.92] : [NSColor colorWithWhite:0 alpha:0.85];
    _mediaClose.contentTintColor = _mediaReopen.contentTintColor = fg;
  }
  _mediaArt.frame = NSMakeRect(first - 8, (kMediaCardHeight - 16) / 2, 16, 16);
  NSArray<NSButton*>* slots = _callMic.hidden && _callCam.hidden ? @[ _mediaPrev, _mediaPlay, _mediaNext, _mediaMute ]
                                                                 : @[ _callMic, _callCam ];
  NSUInteger i = 1;
  for (NSButton* b in slots) {
    if (b.hidden) continue;
    CGFloat cx = slots.count == 4 ? first + step * i : W - 22 - step * (slots.count - i);
    b.frame = NSMakeRect(round(cx - 12), (kMediaCardHeight - 24) / 2, 24, 24);
    if (b != _callMic && b != _callCam) b.contentTintColor = b.enabled ? fg : [fg colorWithAlphaComponent:fg.alphaComponent * 0.35];
    ++i;
  }
}

// Artwork pages give for a track (tests only: Arc's mini player never shows it, so NotArc no longer downloads it).
static NSCache<NSString*, NSImage*>* MediaArtworkCache() {
  static NSCache<NSString*, NSImage*>* cache = [NSCache new];
  return cache;
}
// Arc's mini player shows the site's icon, not the track's artwork (Omar's Arc screenshots, V78).
- (void)updateMediaArtworkFor:(ArcItem*)item {
  _mediaArt.image = [self iconImageForItem:item];
  _mediaArt.imageScaling = NSImageScaleProportionallyUpOrDown;
  _mediaArt.layer.cornerRadius = 0;
}

- (NSString*)mediaCardDescription {  // tests (visual parity V3)
  return [NSString stringWithFormat:@"h=%.0f title=%@ subtitle=%@ prev=%d play=%d next=%d mute=%d art=%d tip=%@ text=%d",
                                    NSHeight(_mediaBar.frame), _mediaTitle.stringValue, _mediaSubtitle.stringValue,
                                    !_mediaPrev.hidden, !_mediaPlay.hidden, !_mediaNext.hidden, !_mediaMute.hidden,
                                    _mediaArt.image != nil, _mediaArt.toolTip, !_mediaTitle.hidden];
}
- (NSString*)mediaCardLookForTest {  // tests (MINIPLAYERLOOK)
  NSColor* c = [NSColor colorWithCGColor:_mediaBar.layer.backgroundColor];
  c = [c colorUsingColorSpace:NSColorSpace.genericGrayColorSpace] ?: c;
  return [NSString stringWithFormat:@"dark=%d fill=%.2f,%.2f prevOn=%d nextOn=%d", IsDark(_sidebar), c.whiteComponent,
                                    c.alphaComponent, _mediaPrev.enabled, _mediaNext.enabled];
}
- (void)setMediaCardHoveredForTest:(BOOL)hovered {
  ((MediaCardView*)_mediaBar).inside = hovered;
  [self updateMediaBar];
}

- (ArcItem*)mediaBarItem { return _mediaBar.hidden ? nil : _mediaItem; }

// Floating video and mini player (V75-V80).
- (ArcItem*)floatingVideoItem { return _float.videoWindow.isVisible ? _floatItem : nil; }
- (NSWindow*)floatingVideoWindow { return _float.videoWindow.isVisible ? _float.videoWindow : nil; }
- (CGFloat)floatingVideoCornerRadius { return _float.cornerRadius; }
- (NSRect)floatingVideoFrame { return _float ? _float.visibleFrame : NSZeroRect; }
- (BOOL)floatingVideoHidesChromiumBar { return _float.hidesChromiumBar; }
- (void)setFloatingControlsHoveredForTest:(BOOL)hovered { _float.hovered = hovered; }
- (NSString*)floatingControlsState { return _float ? _float.stateDescription : @"none"; }
- (void)pressFloatingControl:(NSString*)name { [_float press:name]; }

- (NSString*)miniPlayerState {
  NSImage* art = _mediaItem.mediaArtworkURL.length ? [MediaArtworkCache() objectForKey:_mediaItem.mediaArtworkURL] : nil;
  return [NSString stringWithFormat:@"h=%.0f title=%@| favicon=%d reopen=%d close=%d", NSHeight(_mediaBar.frame),
                                    _mediaHoverTitle.hidden ? @"" : _mediaHoverTitle.stringValue,
                                    _mediaItem && _mediaArt.image && _mediaArt.image != art, !_mediaReopen.hidden,
                                    !_mediaClose.hidden];
}
- (void)pressMiniPlayerControl:(NSString*)name {
  if ([name isEqualToString:@"reopen"]) [self mediaBarReopen:nil];
  else if ([name isEqualToString:@"close"]) [self mediaBarClose:nil];
}
// Tests: the press goes to the view the window hit-tested. A control in a titled window that isn't key (hidden test
// windows never are) ignores mouseDown:, so it gets the tracking AppKit runs for a click in the key window.
static void PressViewForTest(NSView* hit, NSEvent* down) {
  if ([hit isKindOfClass:NSControl.class] && ((NSControl*)hit).cell && ((NSControl*)hit).enabled) {
    NSControl* c = (NSControl*)hit;
    [c.cell trackMouse:down inRect:c.bounds ofView:c untilMouseUp:YES];  // sends the action on the release inside
  } else {
    [hit mouseDown:down];
  }
}

- (NSString*)clickMiniPlayerControl:(NSString*)name {
  NSButton* b = [name isEqualToString:@"reopen"] ? _mediaReopen : [name isEqualToString:@"close"] ? _mediaClose : nil;
  NSWindow* win = self.window;
  if (!b || b.hidden || b.window != win) return @"hidden";
  NSPoint p = [b convertPoint:NSMakePoint(NSMidX(b.bounds), NSMidY(b.bounds)) toView:nil];
  NSView* frameView = win.contentView.superview ?: win.contentView;  // the window hit-tests from its frame view
  NSView* hit = [frameView hitTest:p];
  NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
  NSEvent* (^event)(NSEventType) = ^NSEvent*(NSEventType type) {
    return [NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:now windowNumber:win.windowNumber
                               context:nil eventNumber:0 clickCount:1 pressure:type == NSEventTypeLeftMouseDown ? 1 : 0];
  };
  [NSApp postEvent:event(NSEventTypeLeftMouseUp) atStart:NO];  // the press's tracking loop reads the release
  PressViewForTest(hit, event(NSEventTypeLeftMouseDown));
  while ([NSApp nextEventMatchingMask:NSEventMaskLeftMouseUp untilDate:nil inMode:NSDefaultRunLoopMode dequeue:YES]) {
  }  // a view that didn't track the press leaves the release behind
  return hit == b ? @"button" : hit ? NSStringFromClass(hit.class) : @"nothing";
}

- (NSString*)dragInWindowForTest:(NSWindow*)win fromScreen:(NSPoint)from toScreen:(NSPoint)to {
  if (!win) return @"nowindow";
  NSEvent* (^event)(NSEventType, NSPoint) = ^NSEvent*(NSEventType type, NSPoint screen) {
    return [NSEvent mouseEventWithType:type location:[win convertPointFromScreen:screen] modifierFlags:0
                             timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:win.windowNumber context:nil
                           eventNumber:0 clickCount:1 pressure:type == NSEventTypeLeftMouseUp ? 0 : 1];
  };
  NSView* frameView = win.contentView.superview ?: win.contentView;
  NSView* hit = [frameView hitTest:[win convertPointFromScreen:from]];
  if (!hit) return @"nothing";
  [NSApp postEvent:event(NSEventTypeLeftMouseUp, to) atStart:NO];  // for a view that tracks the press in a loop
  [hit mouseDown:event(NSEventTypeLeftMouseDown, from)];
  for (int i = 1; i <= 8; ++i) {  // each move is placed against the window as it is now (it may resize)
    NSPoint p = NSMakePoint(from.x + (to.x - from.x) * i / 8, from.y + (to.y - from.y) * i / 8);
    [hit mouseDragged:event(NSEventTypeLeftMouseDragged, p)];
  }
  [hit mouseUp:event(NSEventTypeLeftMouseUp, to)];
  while ([NSApp nextEventMatchingMask:NSEventMaskLeftMouseUp untilDate:nil inMode:NSDefaultRunLoopMode dequeue:YES]) {
  }
  return NSStringFromClass(hit.class);
}

- (NSWindow*)floatingControlsWindow { return _float.controlsWindow; }

- (NSWindow*)topWindowAtScreenPointForTest:(NSPoint)point {
  for (NSNumber* n in [NSWindow windowNumbersWithOptions:0]) {  // front to back
    NSWindow* win = [NSApp windowWithWindowNumber:n.integerValue];
    if (win.isVisible && NSPointInRect(point, win.frame)) return win;
  }
  return nil;
}
- (NSString*)clickAtScreenForTest:(NSPoint)point {
  NSWindow* win = [self topWindowAtScreenPointForTest:point];
  if (!win) return @"nowindow";
  NSPoint p = [win convertPointFromScreen:point];
  NSView* frameView = win.contentView.superview ?: win.contentView;
  NSView* hit = [frameView hitTest:p];
  if (!hit) return [NSStringFromClass(win.class) stringByAppendingString:@":nothing"];
  NSEvent* (^event)(NSEventType) = ^NSEvent*(NSEventType type) {
    return [NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                          windowNumber:win.windowNumber context:nil eventNumber:0 clickCount:1
                              pressure:type == NSEventTypeLeftMouseDown ? 1 : 0];
  };
  [NSApp postEvent:event(NSEventTypeLeftMouseUp) atStart:NO];
  PressViewForTest(hit, event(NSEventTypeLeftMouseDown));
  while ([NSApp nextEventMatchingMask:NSEventMaskLeftMouseUp untilDate:nil inMode:NSDefaultRunLoopMode dequeue:YES]) {
  }
  return [NSString stringWithFormat:@"%@:%@", NSStringFromClass(win.class), NSStringFromClass(hit.class)];
}
- (NSButton*)sidebarToggleButton {
  for (NSView* v in _sidebarNav.subviews)
    if ([v isKindOfClass:NSButton.class] && ((NSButton*)v).action == @selector(toggleSidebar:)) return (NSButton*)v;
  return nil;
}
- (NSPoint)sidebarToggleScreenPoint {
  NSButton* b = [self sidebarToggleButton];
  if (!b.window) return NSMakePoint(-99999, -99999);
  return [b.window convertPointToScreen:[b convertPoint:NSMakePoint(NSMidX(b.bounds), NSMidY(b.bounds)) toView:nil]];
}
- (NSWindow*)sidebarToggleWindow { return [self sidebarToggleButton].window; }
- (CGFloat)pageCardCornerRadius { return _content.layer.cornerRadius; }
- (void)setSitePromptRememberForTest:(BOOL)on { _sitePromptRemember.state = on ? NSControlStateValueOn : NSControlStateValueOff; }
- (NSPoint)sitePromptButtonScreenPoint:(BOOL)allow {
  NSMutableArray<NSView*>* todo = [NSMutableArray arrayWithObject:_siteAlert.contentViewController.view ?: [NSView new]];
  while (todo.count) {
    NSView* v = todo.lastObject;
    [todo removeLastObject];
    if ([v isKindOfClass:NSButton.class] && ((NSButton*)v).action == @selector(sitePromptButton:) && v.tag == (allow ? 1 : 0) && v.window)
      return [v.window convertPointToScreen:[v convertPoint:NSMakePoint(NSMidX(v.bounds), NSMidY(v.bounds)) toView:nil]];
    [todo addObjectsFromArray:v.subviews];
  }
  return NSMakePoint(-99999, -99999);
}

- (CGFloat)sidebarWidth { return NSWidth(_sidebar.frame); }
// Arc's sidebar resize: the sidebar and everything in it take the new width, and the page card moves over.
- (CGFloat)maxSidebarWidth {  // Arc's limit, but always leaving the page some room in a narrow window
  return MAX(kSidebarMinWidth, MIN(kSidebarMaxWidth, NSWidth(self.window.contentView.bounds) - 360));
}
- (void)setSidebarWidth:(CGFloat)width {
  width = round(MIN([self maxSidebarWidth], MAX(kSidebarMinWidth, width)));
  if (width == _sidebarWidth && NSWidth(_sidebar.frame) == width) return;
  _sidebarWidth = width;
  NSRect f = _sidebar.frame;
  f.size.width = width;
  _sidebar.frame = f;  // the bars and cards follow (autoresizing); the list, header and favorites in layoutSidebar
  [self layoutSidebar];
  [self layoutMediaCard];
  [self layoutPillButtons];
  [self layoutNavButtons];
  [self layoutContentArea];
  [self positionWindowButtons];
}
// The sidebar's top row, as Arc 1.177 lays it out (shots/arc/2/window-buttons-*, shots/arc/3/sidebar-width-min-*): the
// toggle 81 pt in, back / forward / reload at the right end, 34 pt apart. When the sidebar is too narrow for the toggle
// and back not to touch, the toggle and reload go into a "..." button: back, forward and "..." at the right end.
- (void)layoutNavButtons {
  if (!_sidebarNav) return;
  CGFloat W = _sidebarWidth > 0 ? _sidebarWidth : NSWidth(_sidebar.frame);
  BOOL compact = W < kNavCompactBelow;
  BOOL lean = _toolbar && !_toolbar.hidden;  // Arc: the toolbar has back / forward / reload instead
  _navToggle.hidden = compact && !lean;
  _navReload.hidden = compact || lean;
  _navBack.hidden = _navForward.hidden = lean;
  _navMore.hidden = !compact || lean;
  // Arc: 32 x 32 buttons 7 pt from the window's top; the toggle at 77, back / forward / reload at W - 106 / 72 / 38.
  _navToggle.frame = NSMakeRect(77, 0, 32, 32);
  if (compact) {
    _navBack.frame = NSMakeRect(W - 87, 4, 24, 24);  // Arc's centres: W - 75, W - 50, W - 18
    _navForward.frame = NSMakeRect(W - 62, 4, 24, 24);
    _navMore.frame = NSMakeRect(W - 30, 4, 24, 24);
    _navReload.frame = NSMakeRect(W - 38, 0, 32, 32);  // hidden, but kept inside the sidebar
  } else {
    _navBack.frame = NSMakeRect(W - 106, 0, 32, 32);
    _navForward.frame = NSMakeRect(W - 72, 0, 32, 32);
    _navReload.frame = NSMakeRect(W - 38, 0, 32, 32);
  }
}
- (IBAction)showNavOverflowMenu:(id)sender {
  NSMenu* m = [[NSMenu alloc] initWithTitle:@""];
  BOOL loading = _shown.loading;
  [m addItemWithTitle:self.sidebarHidden ? @"Show Sidebar" : @"Hide Sidebar" action:@selector(toggleSidebar:) keyEquivalent:@""];
  [m addItemWithTitle:loading ? @"Stop" : @"Reload This Page" action:loading ? @selector(stopLoadingPage:) : @selector(reloadPage:)
        keyEquivalent:@""];
  for (NSMenuItem* i in m.itemArray) i.target = self;
  NSButton* b = (NSButton*)sender;
  [m popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSHeight(b.bounds) + 4) inView:b];
}
// The width is kept per window: the main window's in the settings (the next launch opens at it, and so do new
// windows), the others' in Windows.json.
- (CGFloat)savedSidebarWidth { return _libraryShown && _widthBeforeLibrary > 0 ? _widthBeforeLibrary : _sidebarWidth; }
- (void)saveSidebarWidth {
  if ([self isMainWindowController]) SettingSetObject(@"sidebarWidth", @([self savedSidebarWidth]));
  else [MainWindowController saveWindowState];
}
- (NSString*)sidebarEdgeState {
  NSWindow* win = self.window;
  NSPoint p = NSMakePoint(_sidebarWidth - 1, NSHeight(win.contentView.bounds) / 2);
  NSView* frameView = win.contentView.superview ?: win.contentView;
  BOOL handle = _sidebarEdge.superview && !_sidebarEdge.hidden && [frameView hitTest:p] == _sidebarEdge;
  return [NSString stringWithFormat:@"handle=%d cursor=%d", handle,
                                    handle && _sidebarEdge.cursor == NSCursor.resizeLeftRightCursor];
}

// Tests: everything in the sidebar fits its width at the current size (tabs, pinned, the pill, the mini player,
// the bottom bar, the top icons), and the page card starts after it.
- (NSString*)sidebarLayoutState {
  CGFloat W = NSWidth(_sidebar.frame), inner = W - 16;
  NSMutableArray* bad = [NSMutableArray array];
  auto check = [&](NSString* name, NSView* v, BOOL fullWidth) {
    if (!v) return;
    NSRect f = [v convertRect:v.bounds toView:_sidebar];
    if (NSMinX(f) < -0.5 || NSMaxX(f) > W + 0.5 || (fullWidth && fabs(NSWidth(f) - inner) > 1)) [bad addObject:name];
  };
  check(@"pill", _addressPill, YES);
  check(@"tabs", _sidebarScroll, YES);
  check(@"miniPlayer", _mediaBar, YES);
  check(@"bottomBar", _spaceBar, NO);  // Arc's bottom row spans the sidebar (its buttons 8 pt in); its icons are checked below
  check(@"header", _spaceHeader, YES);
  check(@"meeting", _meetingBar, YES);
  check(@"update", _updateBanner, YES);
  for (NSView* v in _spaceBar.subviews) check(@"bottomBarIcon", v, NO);
  for (NSView* v in _sidebarNav.subviews) check(@"navIcon", v, NO);
  for (NSView* v in _mediaBar.subviews) if (!v.hidden) check(@"miniPlayerControl", v, NO);
  for (NSView* v in _addressPill.subviews) if (!v.hidden) check(@"pillPart", v, NO);
  if (!_favGrid.hidden) check(@"pinned", _favGrid, YES);
  // Each tab row's content (title, close button) inside the list's visible width.
  CGFloat listRight = NSMaxX(_sidebarScroll.frame);
  if (fabs(NSWidth(_sidebarScroll.contentView.bounds) - inner) > 1) [bad addObject:@"listWidth"];
  for (NSInteger r = 0; r < _outline.numberOfRows; ++r) {
    NSView* cell = [_outline viewAtColumn:0 row:r makeIfNecessary:NO];
    if (!cell || cell.hidden || NSWidth(cell.frame) <= 0) continue;
    NSRect f = [cell convertRect:cell.bounds toView:_sidebar];
    if (NSMaxX(f) > listRight + 1) { [bad addObject:[NSString stringWithFormat:@"row%ld(%.0f>%.0f)", (long)r, NSMaxX(f), listRight]]; break; }
  }
  NSView* back = _navBack;  // Arc keeps back / forward / reload at the right end
  CGFloat backRight = _navMore.hidden ? W - 74 : W - 63;  // Arc's narrow row: back, forward, "..." (layoutNavButtons)
  if (back && fabs(NSMaxX([back convertRect:back.bounds toView:_sidebar]) - backRight) > 1.5) [bad addObject:@"navRight"];
  if (!_sidebar.hidden && NSMinX(_content.frame) < W - 0.5) [bad addObject:@"card"];
  return [NSString stringWithFormat:@"fits=%d width=%.0f bad=%@", bad.count == 0, W, [bad componentsJoinedByString:@","]];
}
- (void)setMediaArtworkForTest:(NSImage*)image url:(NSString*)url {
  if (image && url.length) [MediaArtworkCache() setObject:image forKey:url];
  [self updateMediaBar];
}

// Open Picture in Picture (V79): the video floats again (a user click, so the page lets it).
- (void)mediaBarReopen:(id)sender {
  ArcItem* item = _mediaItem;
  if (!item || !item.mediaHasVideo) return;
  [self floatVideoOfItem:item];
}

// Close Mini Player (V79): the sound stops and the player goes until that tab plays again.
- (void)mediaBarClose:(id)sender {
  ArcItem* item = _mediaItem;
  if (!item) return;
  [self runJS:@"(function(){[].slice.call(document.querySelectorAll('video,audio')).forEach(function(e){"
              @"e.__notarcPaused=false;if(!e.paused)e.pause();});})()"
       inItem:item];
  item.mediaDismissed = YES;
  item.mediaPlaying = item.mediaPaused = NO;
  if ([_outline rowForItem:item] >= 0) [_outline reloadItem:item];
  [self updateMediaBar];
}

// Arc's Adjust Tab Volume (V78): the speaker opens a small slider for the page's sound.
- (void)setMediaVolume:(double)volume forItem:(ArcItem*)item {
  if (!item) return;
  volume = MIN(1, MAX(0.05, volume));
  item.mediaVolume = volume;
  [self runJS:[NSString stringWithFormat:@"(function(){[].slice.call(document.querySelectorAll('video,audio'))"
                                         @".forEach(function(e){e.volume=%.2f;});})()", volume]
       inItem:item];
  if (item == _mediaItem) [self updateMediaBar];
}
- (void)mediaBarVolume:(NSButton*)sender {
  ArcItem* item = _mediaItem;
  if (!item) return;
  if (_volumePopover.shown) { [_volumePopover close]; return; }
  NSSlider* slider = [NSSlider sliderWithValue:item.mediaVolume > 0 ? item.mediaVolume : 1 minValue:0.05 maxValue:1
                                        target:self action:@selector(mediaVolumeSlid:)];
  slider.frame = NSMakeRect(12, 8, 140, 20);
  slider.continuous = YES;
  NSViewController* vc = [NSViewController new];
  vc.view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 164, 36)];
  [vc.view addSubview:slider];
  _volumePopover = [NSPopover new];
  _volumePopover.behavior = NSPopoverBehaviorTransient;
  _volumePopover.contentViewController = vc;
  [_volumePopover showRelativeToRect:sender.bounds ofView:sender preferredEdge:NSRectEdgeMaxY];
}
- (void)mediaVolumeSlid:(NSSlider*)slider { [self setMediaVolume:slider.doubleValue forItem:_mediaItem]; }

- (void)toggleMuteItem:(ArcItem*)item {
  auto it = _browsers.find(item.browserId);
  if (it == _browsers.end()) return;
  item.audioMuted = !item.audioMuted;
  it->second->GetHost()->SetAudioMuted(item.audioMuted);
  if ([_outline rowForItem:item] >= 0) [_outline reloadItem:item];
  [self updateMediaBar];
}

- (void)togglePlayItem:(ArcItem*)item {
  [self runJS:item.mediaPlaying ? kMediaPauseJS : kMediaResumeJS inItem:item];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ [self pollMediaNow]; });
}

- (IBAction)toggleMuteCurrentTab:(id)sender { if (_shown) [self toggleMuteItem:_shown]; }
- (void)rowSpeakerClicked:(NSButton*)sender {
  NSInteger row = [_outline rowForView:sender];
  ArcItem* item = row >= 0 ? [_outline itemAtRow:row] : nil;
  if (item) [self toggleMuteItem:item];
}
- (NSString*)speakerStateForItem:(ArcItem*)item {  // tests (V26)
  NSInteger row = [_outline rowForItem:item];
  NSTableCellView* cell = row >= 0 ? [_outline viewAtColumn:0 row:row makeIfNecessary:YES] : nil;
  NSButton* s = [cell viewWithTag:84];
  return [NSString stringWithFormat:@"speaker=%d muted=%d", s && !s.hidden, [s.toolTip isEqual:@"Unmute Tab"]];
}
- (NSDictionary*)speakerLayoutForItem:(ArcItem*)item {  // tests (ROWSPEAKER)
  NSInteger row = [_outline rowForItem:item];
  NSTableCellView* cell = row >= 0 ? [_outline viewAtColumn:0 row:row makeIfNecessary:YES] : nil;
  NSButton* s = [cell viewWithTag:84];
  return @{
    @"speakerMidX" : @(s && !s.hidden ? NSMidX(s.frame) : -1), @"iconMaxX" : @(NSMaxX(cell.imageView.frame)),
    @"titleX" : @(cell.textField.frame.origin.x), @"symbol" : s.identifier ?: @""
  };
}
- (void)mediaBarPlay:(id)sender { if (_mediaItem) [self togglePlayItem:_mediaItem]; }
- (void)mediaBarPrevious:(id)sender { if (_mediaItem) [self runJS:MediaActionJS(@"previoustrack") inItem:_mediaItem]; }
- (void)mediaBarNext:(id)sender { if (_mediaItem) [self runJS:MediaActionJS(@"nexttrack") inItem:_mediaItem]; }
- (void)mediaBarShowTab:(id)sender {  // Arc's Back to Tab, in whichever Space it is
  ArcItem* item = _mediaItem;
  if (!item) return;
  ArcSpace* owner = [self spaceOwningItem:item];
  if (owner && owner != _space) [self switchToSpace:owner];
  [self showItem:item];
}
- (void)menuToggleMute:(NSMenuItem*)sender { [self toggleMuteItem:sender.representedObject]; }
- (void)menuTogglePlay:(NSMenuItem*)sender { [self togglePlayItem:sender.representedObject]; }

#pragma mark Crashed and frozen pages

// The view standing for a page in NotArc's layout: the page's own view, or a Chrome-style page's placeholder.
- (NSView*)pageViewForBrowser:(CefRefPtr<CefBrowser>)browser {
  if (!browser) return nil;
  ChromePageHost* host = _chromePages[@(browser->GetIdentifier())];
  if (host) return host.placeholder;
  return CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(browser->GetHost()->GetWindowHandle());
}

- (NSView*)webViewForItem:(ArcItem*)item {
  auto it = _browsers.find(item.browserId);
  return it == _browsers.end() ? nil : [self pageViewForBrowser:it->second];
}

- (void)browser:(int)browserId rendererEvent:(int)kind status:(int)status {
  ArcItem* item = [self itemForBrowserId:browserId];
  if (!item) return;
  if (kind == 1) {
    [self showHungSheetFor:item];
    return;
  }
  if (item == _hungItem) [self dismissHungSheet];
  if (kind == 0) [self showCrashedViewFor:item status:status];
}

// ---- Site prompts ---------------------------------------------------------------------------------
static NSArray<NSArray*>* PermissionNames() {
  return @[
    @[ @(BrowserClient::kScreenSharePermission), @"screen", @"share your screen" ],  // asked every time, like Chrome
    @[ @(CEF_PERMISSION_TYPE_CAMERA_STREAM), @"camera", @"use your camera" ],
    @[ @(CEF_PERMISSION_TYPE_MIC_STREAM), @"microphone", @"use your microphone" ],
    @[ @(CEF_PERMISSION_TYPE_GEOLOCATION), @"location", @"know your location" ],
    @[ @(CEF_PERMISSION_TYPE_NOTIFICATIONS), @"notifications", @"show notifications" ],
    @[ @(CEF_PERMISSION_TYPE_CLIPBOARD), @"clipboard", @"see text and images you copy" ],
    @[ @(CEF_PERMISSION_TYPE_MIDI_SYSEX), @"midi", @"control your MIDI devices" ],
    @[ @(CEF_PERMISSION_TYPE_MULTIPLE_DOWNLOADS), @"downloads", @"download multiple files" ],
    @[ @(CEF_PERMISSION_TYPE_WINDOW_MANAGEMENT), @"windows", @"manage windows on your displays" ],
    @[ @(CEF_PERMISSION_TYPE_LOCAL_FONTS), @"fonts", @"use the fonts on your Mac" ],
    @[ @(CEF_PERMISSION_TYPE_IDLE_DETECTION), @"idle", @"know when you're using your Mac" ],
    @[ @(CEF_PERMISSION_TYPE_STORAGE_ACCESS), @"storage", @"use its cookies on other sites" ],
    @[ @(CEF_PERMISSION_TYPE_TOP_LEVEL_STORAGE_ACCESS), @"storage", @"use its cookies on other sites" ],
    @[ @(CEF_PERMISSION_TYPE_PROTECTED_MEDIA_IDENTIFIER), @"drm", @"play protected content" ],
    @[ @(CEF_PERMISSION_TYPE_KEYBOARD_LOCK), @"keyboard", @"capture keyboard shortcuts" ],
    @[ @(CEF_PERMISSION_TYPE_POINTER_LOCK), @"pointer", @"lock your pointer" ],
    @[ @(CEF_PERMISSION_TYPE_LOCAL_NETWORK), @"network", @"reach devices on your local network" ],
    @[ @(CEF_PERMISSION_TYPE_LOCAL_NETWORK_ACCESS_DEPRECATED), @"network", @"reach devices on your local network" ],
    // Chrome 142+ asks this when a site talks to an app on this Mac over 127.0.0.1 / localhost (Beyond Identity's
    // sign-in page reaching its Authenticator app). NotArc used to refuse it silently as unknown (Omar, Nov 19).
    @[ @(CEF_PERMISSION_TYPE_LOOPBACK_NETWORK), @"loopback", @"access other apps and services on this device" ],
    @[ @(CEF_PERMISSION_TYPE_SENSORS), @"sensors", @"use motion sensors" ],
  ];
}

static NSString* OriginKey(NSString* origin) {
  NSURL* u = [NSURL URLWithString:origin];
  if (!u.host.length) return origin ?: @"";
  return u.port ? [NSString stringWithFormat:@"%@://%@:%@", u.scheme, u.host, u.port] : [NSString stringWithFormat:@"%@://%@", u.scheme, u.host];
}

- (NSDictionary*)sitePermissionsForOrigin:(NSString*)origin {
  return SettingObject(kSettingSitePermissions)[OriginKey(origin)] ?: @{};
}

- (void)rememberSite:(NSString*)origin names:(NSArray<NSString*>*)names allow:(BOOL)allow {
  NSMutableDictionary* all = [SettingObject(kSettingSitePermissions) mutableCopy] ?: [NSMutableDictionary dictionary];
  NSMutableDictionary* site = [all[OriginKey(origin)] mutableCopy] ?: [NSMutableDictionary dictionary];
  for (NSString* n in names)
    if (![n isEqualToString:@"screen"]) site[n] = @(allow);  // screen sharing is never remembered
  all[OriginKey(origin)] = site;
  SettingSetObject(kSettingSitePermissions, all);
}

- (void)browser:(int)browserId permissionRequest:(int)requestId origin:(NSString*)origin bits:(uint32_t)bits {
  NSMutableArray* names = [NSMutableArray array], *phrases = [NSMutableArray array];
  for (NSArray* p in PermissionNames())
    if ((bits & [p[0] unsignedIntValue]) && ![names containsObject:p[1]]) {
      [names addObject:p[1]];
      [phrases addObject:p[2]];
    }
  if (!names.count) {  // something we don't know how to describe: refuse quietly, like Chrome's default
    _client->ResolvePermission(requestId, false);
    return;
  }
  if ([self mediaGrantCovers:names browser:browserId origin:origin]) {
    _client->ResolvePermission(requestId, true);
    return;
  }
  // Remembered answers: any remembered "no" refuses, all remembered "yes" allows.
  NSDictionary* saved = [self sitePermissionsForOrigin:origin];
  BOOL allKnown = YES;
  for (NSString* n in names) {
    if ([n isEqualToString:@"screen"]) {  // never remembered: always ask
      allKnown = NO;
      continue;
    }
    if (saved[n] && ![saved[n] boolValue]) {
      _client->ResolvePermission(requestId, false);
      return;
    }
    if (!saved[n]) allKnown = NO;
  }
  if (allKnown) {
    [self grantMedia:names browser:browserId origin:origin];  // remembered yes: Chromium must know it too (see tellChromiumMedia)
    _client->ResolvePermission(requestId, true);
    return;
  }
  NSString* list = phrases.count == 1 ? phrases[0]
                 : [[[phrases subarrayWithRange:NSMakeRange(0, phrases.count - 1)] componentsJoinedByString:@", "]
                       stringByAppendingFormat:@" and %@", phrases.lastObject];
  [self queueSitePrompt:@{ @"type" : @"permission", @"id" : @(requestId), @"browser" : @(browserId), @"origin" : origin ?: @"", @"names" : names,
                           @"title" : [NSString stringWithFormat:@"%@ wants to %@", [NSURL URLWithString:origin].host ?: origin, list],
                           @"allow" : @"Allow", @"deny" : @"Don't Allow" }];
}

// Camera and microphone only: those are what Chrome keeps for the visit after one Allow.
- (BOOL)mediaGrantCovers:(NSArray<NSString*>*)names browser:(int)browserId origin:(NSString*)origin {
  NSDictionary* g = _mediaGrants[@(browserId)];
  if (!g || !names.count || ![g[@"origin"] isEqualToString:OriginKey(origin)]) return NO;
  for (NSString* n in names)
    if (![g[@"names"] containsObject:n]) return NO;
  return YES;
}

- (void)grantMedia:(NSArray<NSString*>*)names browser:(int)browserId origin:(NSString*)origin {
  NSMutableSet* media = [NSMutableSet setWithArray:names];
  [media intersectSet:[NSSet setWithArray:@[ @"camera", @"microphone" ]]];
  if (!media.count) return;
  if (!_mediaGrants) _mediaGrants = [NSMutableDictionary dictionary];
  NSDictionary* old = _mediaGrants[@(browserId)];
  if ([old[@"origin"] isEqualToString:OriginKey(origin)]) [media unionSet:old[@"names"]];
  _mediaGrants[@(browserId)] = @{ @"origin" : OriginKey(origin), @"names" : media };
  [self tellChromiumMedia:media.allObjects allowed:YES browser:browserId origin:origin];
}

// Chrome-style pages read camera/mic permission from the Space profile's content settings, not from NotArc's answer:
// without an ALLOW there, getUserMedia worked but enumerateDevices hid every device (no ids, no names) and
// permissions.query said "prompt", so Meet showed "Camera not found" / "Mic not found" and stopped its preview
// (Omar, Nov 19). Chrome stores the grant the same way. allowed=NO puts it back to "ask" (a one-time Allow ending).
- (void)tellChromiumMedia:(NSArray<NSString*>*)names allowed:(BOOL)allowed browser:(int)browserId origin:(NSString*)origin {
  auto it = _browsers.find(browserId);
  if (it == _browsers.end() || !origin.length) return;
  CefRefPtr<CefRequestContext> ctx = it->second->GetHost()->GetRequestContext();
  CefString o([OriginKey(origin) stringByAppendingString:@"/"].UTF8String);
  for (NSString* n in names) {
    cef_content_setting_types_t type = [n isEqualToString:@"camera"]       ? CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_CAMERA
                                       : [n isEqualToString:@"microphone"] ? CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_MIC
                                                                           : CEF_CONTENT_SETTING_TYPE_NUM_VALUES;
    if (type == CEF_CONTENT_SETTING_TYPE_NUM_VALUES) continue;
    if (!allowed && [[self sitePermissionsForOrigin:origin][n] boolValue]) continue;  // remembered yes: keep it
    ctx->SetContentSetting(o, o, type, allowed ? CEF_CONTENT_SETTING_VALUE_ALLOW : CEF_CONTENT_SETTING_VALUE_DEFAULT);
  }
}

- (NSString*)chromiumMediaSettingForTest:(ArcItem*)item origin:(NSString*)origin {
  auto it = _browsers.find(item.browserId);
  if (it == _browsers.end()) return @"none";
  CefRefPtr<CefRequestContext> ctx = it->second->GetHost()->GetRequestContext();
  CefString o([OriginKey(origin) stringByAppendingString:@"/"].UTF8String);
  return [NSString stringWithFormat:@"cam=%d mic=%d", ctx->GetContentSetting(o, o, CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_CAMERA),
                                    ctx->GetContentSetting(o, o, CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_MIC)];
}

- (NSString*)mediaGrantForTest:(ArcItem*)item {
  NSDictionary* g = _mediaGrants[@(item.browserId)];
  return g ? [NSString stringWithFormat:@"%@:%@", g[@"origin"], [[g[@"names"] allObjects] sortedArrayUsingSelector:@selector(compare:)]] : nil;
}

// macOS has the camera or microphone off for NotArc (System Settings > Privacy & Security): say so on the page's card,
// with a button that opens that switch. Chrome shows the same kind of notice.
- (void)browser:(int)browserId macOSBlockedAudio:(BOOL)audio video:(BOOL)video {
  NSString* what = audio && video ? @"camera and microphone" : audio ? @"microphone" : @"camera";
  NSString* pane = audio ? @"Privacy_Microphone" : @"Privacy_Camera";
  for (NSDictionary* p in _sitePrompts)
    if ([p[@"type"] isEqualToString:@"system"]) return;  // one notice at a time
  [self queueSitePrompt:@{ @"type" : @"system", @"names" : @[], @"origin" : @"",
                           @"url" : [@"x-apple.systempreferences:com.apple.preference.security?" stringByAppendingString:pane],
                           @"title" : [NSString stringWithFormat:@"macOS has the %@ turned off for NotArc", what],
                           @"detail" : [NSString stringWithFormat:@"Turn NotArc on in System Settings > Privacy & Security > %@, then reload the page.",
                                                                  audio ? @"Microphone" : @"Camera"],
                           @"allow" : @"Open System Settings", @"deny" : @"Not Now" }];
}

- (void)browser:(int)browserId externalURL:(NSString*)url {
  NSURL* u = [NSURL URLWithString:url];
  NSURL* app = u ? [NSWorkspace.sharedWorkspace URLForApplicationToOpenURL:u] : nil;
  if (!app) return;  // nothing on this Mac opens it; Chromium shows nothing either
  ArcItem* item = [self itemForBrowserId:browserId];
  NSString* origin = item.url.length ? OriginKey(item.url) : @"";
  NSString* name = [@"open:" stringByAppendingString:u.scheme.lowercaseString ?: @""];
  NSNumber* saved = [self sitePermissionsForOrigin:origin][name];
  if (saved) {
    if (saved.boolValue) [self openExternalURL:u];
    return;
  }
  NSString* appName = [NSFileManager.defaultManager displayNameAtPath:app.path].stringByDeletingPathExtension;
  NSString* host = [NSURL URLWithString:origin].host;
  [self queueSitePrompt:@{ @"type" : @"external", @"url" : url, @"origin" : origin, @"names" : @[ name ],
                           @"title" : [NSString stringWithFormat:@"Open %@?", appName],
                           @"detail" : host.length ? [NSString stringWithFormat:@"%@ wants to open this link in %@.", host, appName]
                                                   : [NSString stringWithFormat:@"This link opens in %@.", appName],
                           @"allow" : [@"Open " stringByAppendingString:appName], @"deny" : @"Cancel" }];
}

- (void)queueSitePrompt:(NSDictionary*)prompt {
  if (!_sitePrompts) _sitePrompts = [NSMutableArray array];
  [_sitePrompts addObject:prompt];
  if (_sitePrompts.count == 1) [self showNextSitePrompt];
}

- (void)showNextSitePrompt {
  NSDictionary* p = _sitePrompts.firstObject;
  if (!p || _siteAlert) return;
  if (_hungAlert || self.window.attachedSheet || ArcAlertShownOn(self.window)) {  // wait for the other sheet
    __weak MainWindowController* weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ [weakSelf showNextSitePrompt]; });
    return;
  }
  // Arc: site requests drop down from the address pill as a small card, not a window sheet.
  const CGFloat W = 300;
  NSTextField* title = [NSTextField wrappingLabelWithString:p[@"title"]];
  title.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
  title.preferredMaxLayoutWidth = W - 32;
  NSMutableArray* views = [NSMutableArray arrayWithObject:title];
  if (p[@"detail"]) {
    NSTextField* detail = [NSTextField wrappingLabelWithString:p[@"detail"]];
    detail.font = [NSFont systemFontOfSize:12];
    detail.textColor = NSColor.secondaryLabelColor;
    detail.preferredMaxLayoutWidth = W - 32;
    [views addObject:detail];
  }
  _sitePromptChoice = nil;
  if ([p[@"choices"] count]) {
    NSPopUpButton* choice = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [choice addItemsWithTitles:p[@"choices"]];
    [choice.widthAnchor constraintEqualToConstant:W - 32].active = YES;
    [views addObject:choice];
    _sitePromptChoice = choice;
  }
  NSButton* remember = [NSButton checkboxWithTitle:@"Remember for this site" target:nil action:nil];
  remember.font = [NSFont systemFontOfSize:12];
  if ([p[@"names"] count]) [views addObject:remember];  // a macOS notice has nothing to remember
  NSButton* deny = [NSButton buttonWithTitle:p[@"deny"] target:self action:@selector(sitePromptButton:)];
  deny.tag = 0;
  NSButton* allow = [NSButton buttonWithTitle:p[@"allow"] target:self action:@selector(sitePromptButton:)];
  allow.tag = 1;
  allow.keyEquivalent = @"\r";
  allow.bezelColor = NSColor.controlAccentColor;
  NSView* spacer = [NSView new];
  [spacer setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  NSStackView* buttons = [NSStackView stackViewWithViews:@[ spacer, deny, allow ]];
  [buttons.widthAnchor constraintEqualToConstant:W - 32].active = YES;
  [views addObject:buttons];
  NSStackView* stack = [NSStackView stackViewWithViews:views];
  stack.orientation = NSUserInterfaceLayoutOrientationVertical;
  stack.alignment = NSLayoutAttributeLeading;
  stack.spacing = 10;
  stack.edgeInsets = NSEdgeInsetsMake(14, 16, 12, 16);
  NSViewController* vc = [NSViewController new];
  vc.view = stack;
  stack.frame = NSMakeRect(0, 0, W, stack.fittingSize.height);
  NSPopover* pop = [NSPopover new];
  pop.contentViewController = vc;
  pop.behavior = NSPopoverBehaviorApplicationDefined;  // stays until answered, like Arc's request bubble
  pop.appearance = self.window.effectiveAppearance;
  pop.animates = !self.selfTestProfiles;
  _siteAlert = pop;
  _sitePromptRemember = remember;
  BOOL pill = !_addressPill.hidden && _addressPill.window && ![self sidebarCollapsed];
  NSView* anchor = pill ? _addressPill : _content;
  NSRect r = pill ? NSMakeRect(14, 0, 24, _addressPill.bounds.size.height) : NSMakeRect(12, NSMaxY(_content.bounds) - 2, 1, 1);
  [pop showRelativeToRect:r ofView:anchor preferredEdge:pill ? NSRectEdgeMinY : NSRectEdgeMinY];
}
- (void)sitePromptButton:(NSButton*)sender {
  if (!_siteAlert) return;
  BOOL remember = _sitePromptRemember.state == NSControlStateValueOn;
  [_siteAlert close];
  [self finishSitePrompt:sender.tag == 1 remember:remember];
}
- (NSString*)sitePromptStyle {  // tests (V51): a popover from the pill, never a sheet
  return [NSString stringWithFormat:@"popover=%d sheet=%d fromPill=%d", _siteAlert.isShown, self.window.attachedSheet != nil,
                                    _siteAlert.positioningRect.size.width == 24];
}

- (void)finishSitePrompt:(BOOL)allow remember:(BOOL)remember {
  NSDictionary* p = _sitePrompts.firstObject;
  _siteAlert = nil;
  if (!p) return;
  [_sitePrompts removeObjectAtIndex:0];
  if (remember && [p[@"names"] count]) [self rememberSite:p[@"origin"] names:p[@"names"] allow:allow];
  if ([p[@"type"] isEqualToString:@"permission"]) {
    int browserId = [p[@"browser"] intValue];
    if (allow) [self grantMedia:p[@"names"] browser:browserId origin:p[@"origin"]];
    _client->ResolvePermission([p[@"id"] intValue], allow);
    // Requests from the same tab and site that queued up behind this card (Meet asks for camera+mic, mic and camera
    // at once) are covered by this Allow: answer them now instead of showing more cards.
    for (NSDictionary* q in [_sitePrompts copy])
      if ([q[@"type"] isEqualToString:@"permission"] && [q[@"browser"] intValue] == browserId &&
          [self mediaGrantCovers:q[@"names"] browser:browserId origin:q[@"origin"]]) {
        [_sitePrompts removeObject:q];
        _client->ResolvePermission([q[@"id"] intValue], true);
      }
  } else if ([p[@"type"] isEqualToString:@"certificate"]) {
    _client->ResolveCertificate([p[@"id"] intValue], allow ? (int)_sitePromptChoice.indexOfSelectedItem : -1);
  } else if (allow && [p[@"type"] isEqualToString:@"external"]) [self openExternalURL:[NSURL URLWithString:p[@"url"]]];
  else if (allow) [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:p[@"url"]]];
  _sitePromptChoice = nil;
  [self showNextSitePrompt];
}

// An app link the person allowed (mailto:, zoommtg:, beyond-identity-endpoint:). Test runs record it instead, so no
// real app ever opens from a self-test.
- (void)openExternalURL:(NSURL*)u {
  if (!u) return;
  if (self.selfTestProfiles) {
    _externalOpenedForTest = u.absoluteString;
    return;
  }
  [NSWorkspace.sharedWorkspace openURL:u];
}
- (NSString*)externalOpenedForTest { return _externalOpenedForTest; }

// A site asks for a client certificate and the Mac has some it accepts: Chrome's chooser, as a site card with the list
// ("Select a certificate"); Cancel continues without one. Never remembered (Chrome asks again next time too).
- (void)browser:(int)browserId certificateRequest:(int)requestId host:(NSString*)host port:(int)port names:(NSArray<NSString*>*)names {
  NSString* origin = port && port != 443 ? [NSString stringWithFormat:@"https://%@:%d", host, port] : [@"https://" stringByAppendingString:host ?: @""];
  [self queueSitePrompt:@{ @"type" : @"certificate", @"id" : @(requestId), @"browser" : @(browserId), @"origin" : origin, @"names" : @[],
                           @"choices" : names ?: @[], @"title" : @"Select a certificate",
                           @"detail" : [NSString stringWithFormat:@"%@ wants a certificate to sign you in.", host ?: @"This site"],
                           @"allow" : @"OK", @"deny" : @"Cancel" }];
}
- (void)startCertificatePickerForTest:(ArcItem*)item host:(NSString*)host names:(NSArray<NSString*>*)names {
  std::vector<std::string> list;
  for (NSString* n in names) list.push_back(n.UTF8String);
  _client->StartCertificatePickerForTest(item.browserId, host.UTF8String, list);
}
- (NSArray<NSString*>*)sitePromptChoicesForTest { return _sitePromptChoice.itemTitles ?: @[]; }
- (NSNumber*)sitePromptChoiceForTest { return @(_sitePromptChoice.indexOfSelectedItem); }
- (void)setSitePromptChoiceForTest:(NSNumber*)index { [_sitePromptChoice selectItemAtIndex:index.integerValue]; }
- (NSNumber*)lastCertificateChoiceForTest { return @(_client->last_certificate_choice_for_test()); }

- (NSString*)pendingSitePrompt {
  NSDictionary* p = _siteAlert ? _sitePrompts.firstObject : nil;
  if ([p[@"type"] isEqualToString:@"certificate"]) return [@"certificate:" stringByAppendingString:p[@"origin"]];
  return p ? [NSString stringWithFormat:@"%@:%@", [p[@"names"] componentsJoinedByString:@","], p[@"origin"]] : nil;
}

- (void)answerSitePrompt:(BOOL)allow remember:(BOOL)remember {
  if (!_siteAlert) return;
  [_siteAlert close];
  [self finishSitePrompt:allow remember:remember];
}

- (IBAction)resetSitePermissions:(id)sender {
  // item.url is the committed address (a pending mailto:/app link never replaces it).
  NSString* origin = _shown.url.length ? OriginKey(_shown.url) : nil;
  if (!origin.length) return;
  NSMutableDictionary* all = [SettingObject(kSettingSitePermissions) mutableCopy];
  [all removeObjectForKey:origin];
  SettingSetObject(kSettingSitePermissions, all ?: @{});
  // Chromium also keeps its own copy of granted permissions in the Space's profile; clear that too.
  auto it = _browsers.find(_shown.browserId);
  if (it == _browsers.end()) return;
  CefRefPtr<CefRequestContext> ctx = it->second->GetHost()->GetRequestContext();
  CefString o([origin stringByAppendingString:@"/"].UTF8String);
  for (cef_content_setting_types_t type :
       {CEF_CONTENT_SETTING_TYPE_NOTIFICATIONS, CEF_CONTENT_SETTING_TYPE_GEOLOCATION, CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_MIC,
        CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_CAMERA, CEF_CONTENT_SETTING_TYPE_CLIPBOARD_READ_WRITE})
    ctx->SetContentSetting(o, o, type, CEF_CONTENT_SETTING_VALUE_DEFAULT);
}

static NSArray<NSArray*>* SiteSettingRows() {
  return @[
    @[ @"camera", @"Camera", @(CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_CAMERA) ],
    @[ @"microphone", @"Microphone", @(CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_MIC) ],
    @[ @"location", @"Location", @(CEF_CONTENT_SETTING_TYPE_GEOLOCATION) ],
    @[ @"notifications", @"Notifications", @(CEF_CONTENT_SETTING_TYPE_NOTIFICATIONS) ],
    @[ @"clipboard", @"Clipboard", @(CEF_CONTENT_SETTING_TYPE_CLIPBOARD_READ_WRITE) ],
  ];
}

- (void)setSitePermission:(NSString*)name value:(NSNumber*)allow forOrigin:(NSString*)origin {
  NSString* key = OriginKey(origin);
  NSMutableDictionary* all = [SettingObject(kSettingSitePermissions) mutableCopy] ?: [NSMutableDictionary dictionary];
  NSMutableDictionary* site = [all[key] mutableCopy] ?: [NSMutableDictionary dictionary];
  if (allow) site[name] = allow;
  else [site removeObjectForKey:name];
  if (site.count) all[key] = site;
  else [all removeObjectForKey:key];
  SettingSetObject(kSettingSitePermissions, all);
  // Keep Chromium's own stored answer in step, so an earlier grant can't bypass a new Block.
  auto it = _browsers.find(_shown.browserId);
  if (it == _browsers.end()) return;
  for (NSArray* r in SiteSettingRows())
    if ([r[0] isEqualToString:name]) {
      CefString o([key stringByAppendingString:@"/"].UTF8String);
      it->second->GetHost()->GetRequestContext()->SetContentSetting(
          o, o, (cef_content_setting_types_t)[r[2] intValue],
          !allow ? CEF_CONTENT_SETTING_VALUE_DEFAULT : (allow.boolValue ? CEF_CONTENT_SETTING_VALUE_ALLOW : CEF_CONTENT_SETTING_VALUE_BLOCK));
    }
}

- (BOOL)siteSettingsShown { return _sitePopover.isShown; }

- (NSArray<NSString*>*)siteSettingsRows {
  if (!_siteSettingsOrigin) return @[];
  NSDictionary* saved = [self sitePermissionsForOrigin:_siteSettingsOrigin];
  NSMutableArray* out = [NSMutableArray array];
  for (NSArray* r in SiteSettingRows()) {
    NSNumber* v = saved[r[0]];
    [out addObject:[NSString stringWithFormat:@"%@=%@", r[0], !v ? @"ask" : (v.boolValue ? @"allow" : @"block")]];
  }
  [out addObject:[NSString stringWithFormat:@"secure=%d", [_siteSettingsOrigin hasPrefix:@"https://"]]];
  return out;
}

- (IBAction)showSiteSettings:(id)sender {
  if (_sitePopover.isShown) {
    [_sitePopover close];
    return;
  }
  NSString* url = _shown.url;
  NSURL* u = url.length ? [NSURL URLWithString:url] : nil;
  if (!u.host.length) {
    NSBeep();
    return;
  }
  _siteSettingsOrigin = OriginKey(url);
  BOOL secure = [u.scheme isEqualToString:@"https"];
  // Arc 1.177's site control center (shots/arc/3/pill-site-control-center-*): no title; four square bordered buttons
  // (Share, Copy Link, Screenshot, Capture), "Extensions" with the profile's extensions and a + tile, "Settings" rows
  // (a round icon, a bold name and its state), a hairline, then a "Secure" chip and a round ... button with the rest.
  const CGFloat W = 236, inner = W - 24;
  BOOL darkPop = [self.window.effectiveAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] ==
                 NSAppearanceNameDarkAqua;
  NSMutableArray* views = [NSMutableArray array];
  NSMutableArray* actions = [NSMutableArray array];
  for (NSArray* a in @[ @[ @"square.and.arrow.up", @"siteShare:", @"Share" ], @[ @"link", @"copyCurrentURL:", @"Copy Link" ],
                        @[ @"camera", @"captureArea:", @"Capture a portion of this page" ],
                        @[ @"text.viewfinder", @"captureFullPage:", @"Capture the full page" ] ]) {
    NSButton* b = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:a[0] accessibilityDescription:a[2]]
                                     target:self action:NSSelectorFromString(a[1])];
    b.bordered = NO;
    b.toolTip = a[2];
    b.identifier = @"siteAction";
    b.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:14 weight:NSFontWeightRegular];
    b.contentTintColor = NSColor.labelColor;
    b.wantsLayer = YES;
    b.layer.cornerRadius = 8;
    b.layer.borderWidth = 1;
    b.layer.borderColor = [NSColor colorWithWhite:darkPop ? 1 : 0 alpha:darkPop ? 0.10 : 0.12].CGColor;
    b.layer.backgroundColor = darkPop ? [NSColor colorWithWhite:0.145 alpha:1].CGColor : [NSColor colorWithWhite:0.996 alpha:1].CGColor;
    [b.widthAnchor constraintEqualToConstant:49].active = YES;
    [b.heightAnchor constraintEqualToConstant:34].active = YES;
    [actions addObject:b];
  }
  NSStackView* actionRow = [NSStackView stackViewWithViews:actions];
  actionRow.spacing = 5;
  [views addObject:actionRow];
  NSColor* blue = darkPop ? [NSColor colorWithSRGBRed:237 / 255.0 green:237 / 255.0 blue:1 alpha:1]
                          : [NSColor colorWithSRGBRed:31 / 255.0 green:42 / 255.0 blue:1 alpha:1];
  auto row = ^NSView*(NSString* symbol, NSString* title, NSString* subtitle, NSView* accessory, BOOL on) {
    NSImageView* icon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil]];
    icon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightSemibold];
    icon.contentTintColor = on ? (darkPop ? [NSColor colorWithSRGBRed:9 / 255.0 green:12 / 255.0 blue:79 / 255.0 alpha:1] : NSColor.whiteColor)
                               : NSColor.whiteColor;
    NSView* tile = [NSView new];  // Arc: a 32 pt disc, solid blue when the setting is on, pale when it's off
    tile.wantsLayer = YES;
    tile.layer.cornerRadius = 16;
    tile.layer.backgroundColor = (on ? blue : [blue colorWithAlphaComponent:darkPop ? 0.25 : 0.30]).CGColor;
    tile.identifier = on ? @"siteIconOn" : @"siteIconOff";
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    [tile addSubview:icon];
    [NSLayoutConstraint activateConstraints:@[
      [tile.widthAnchor constraintEqualToConstant:32], [tile.heightAnchor constraintEqualToConstant:32],
      [icon.centerXAnchor constraintEqualToAnchor:tile.centerXAnchor], [icon.centerYAnchor constraintEqualToAnchor:tile.centerYAnchor]
    ]];
    NSTextField* t = [NSTextField labelWithString:title];
    t.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    t.lineBreakMode = NSLineBreakByTruncatingTail;
    [t setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSTextField* st = [NSTextField labelWithString:subtitle ?: @""];
    st.font = [NSFont systemFontOfSize:12];
    st.textColor = NSColor.secondaryLabelColor;
    st.identifier = @"siteSubtitle";
    NSStackView* text = [NSStackView stackViewWithViews:subtitle ? @[ t, st ] : @[ t ]];
    text.orientation = NSUserInterfaceLayoutOrientationVertical;
    text.alignment = NSLayoutAttributeLeading;
    text.spacing = 0;
    [text setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSMutableArray* parts = [NSMutableArray arrayWithObjects:tile, text, nil];
    NSView* spacer = [NSView new];
    [spacer setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [parts addObject:spacer];
    if (accessory) [parts addObject:accessory];
    NSStackView* r = [NSStackView stackViewWithViews:parts];
    r.spacing = 8;
    r.identifier = @"siteRow";
    [r.widthAnchor constraintEqualToConstant:inner].active = YES;
    return r;
  };
  auto header = ^NSTextField*(NSString* s) {  // Arc: 13 pt semibold, the label colour
    NSTextField* h = [NSTextField labelWithString:s];
    h.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    h.textColor = NSColor.labelColor;
    h.identifier = @"siteSection";
    return h;
  };
  NSColor* chipFill = [NSColor colorWithWhite:darkPop ? 1 : 0 alpha:darkPop ? 0.08 : 0.06];
  // Extensions: this profile's extensions (each with a pin), then Arc's + tile (Add Extension).
  [views addObject:header(@"Extensions")];
  NSArray<NotArcExtension*>* exts = [self installedExtensions];
  for (NotArcExtension* x in exts) {
    BOOL pinned = [self extensionIsPinned:x.extensionID];
    NSButton* pin = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:pinned ? @"pin.fill" : @"pin"
                                                        accessibilityDescription:pinned ? @"Unpin" : @"Pin"]
                                       target:self action:@selector(siteSettingsTogglePin:)];
    pin.bordered = NO;
    pin.identifier = @"sitePin";
    pin.toolTip = pinned ? @"Unpin from the address bar" : @"Pin to the address bar";
    pin.contentTintColor = pinned ? NSColor.labelColor : NSColor.tertiaryLabelColor;
    pin.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:11 weight:NSFontWeightMedium];
    objc_setAssociatedObject(pin, &kSiteExtensionKey, x, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSView* r = row(@"puzzlepiece.extension.fill", x.name ?: x.extensionID, x.enabled ? nil : @"Off", pin, x.enabled);
    r.identifier = @"siteExtension";
    NSImage* own = x.iconPath ? [[NSImage alloc] initWithContentsOfFile:x.iconPath] : nil;
    NSView* tile = ((NSStackView*)r).views.firstObject;
    NSImageView* iv = (NSImageView*)tile.subviews.firstObject;
    if (own && [iv isKindOfClass:NSImageView.class]) {
      own.size = NSMakeSize(18, 18);
      iv.image = own;
      iv.contentTintColor = nil;
      tile.layer.backgroundColor = chipFill.CGColor;
    }
    if (x.popupPage.length && x.enabled) {  // clicking the row opens the extension, like its toolbar button
      NSClickGestureRecognizer* g = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(siteSettingsOpenExtension:)];
      [r addGestureRecognizer:g];
      objc_setAssociatedObject(g, &kSiteExtensionKey, x, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [views addObject:r];
  }
  NSButton* addExt = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"plus" accessibilityDescription:@"Add Extension"]
                                        target:self action:@selector(siteSettingsAddExtension:)];
  addExt.bordered = NO;
  addExt.toolTip = @"Add Extension";
  addExt.identifier = @"siteAddExtension";
  addExt.contentTintColor = NSColor.labelColor;
  addExt.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightMedium];
  addExt.wantsLayer = YES;
  addExt.layer.cornerRadius = 8;
  addExt.layer.backgroundColor = chipFill.CGColor;
  [addExt.widthAnchor constraintEqualToConstant:48].active = YES;
  [addExt.heightAnchor constraintEqualToConstant:32].active = YES;
  [views addObject:addExt];
  // Settings: this site's permissions (Ask / Allow / Block), Boost, ad blocking, Developer Mode, Picture-in-Picture.
  [views addObject:header(@"Settings")];
  NSDictionary* saved = [self sitePermissionsForOrigin:_siteSettingsOrigin];
  NSDictionary* symbols = @{ @"camera" : @"video.fill", @"microphone" : @"mic.fill", @"location" : @"location.fill",
                             @"notifications" : @"bell.fill", @"clipboard" : @"doc.on.clipboard.fill" };
  for (NSArray* r in SiteSettingRows()) {
    NSPopUpButton* pop = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [pop addItemsWithTitles:@[ @"Ask", @"Allow", @"Block" ]];
    NSNumber* v = saved[r[0]];
    [pop selectItemAtIndex:!v ? 0 : (v.boolValue ? 1 : 2)];
    pop.identifier = r[0];
    pop.target = self;
    pop.action = @selector(sitePermissionChosen:);
    pop.controlSize = NSControlSizeSmall;
    pop.bordered = NO;
    pop.font = [NSFont systemFontOfSize:12];
    NSString* sub = !v ? @"Ask" : (v.boolValue ? @"Allowed" : @"Blocked");
    [views addObject:row(symbols[r[0]] ?: @"gearshape.fill", r[1], sub, pop, v.boolValue)];
  }
  Boost* boost = [self boostForURL:url];
  if (boost) {
    NSSwitch* sw = [NSSwitch new];
    sw.controlSize = NSControlSizeSmall;
    sw.state = boost.enabled ? NSControlStateValueOn : NSControlStateValueOff;
    sw.target = self;
    sw.action = @selector(toggleBoost:);
    [views addObject:row(@"paintbrush.pointed.fill", @"Boost", boost.enabled ? @"On" : @"Off", sw, boost.enabled)];
  }
  if (SettingBool(kSettingBlockAds)) {
    NSSwitch* ads = [NSSwitch new];
    ads.controlSize = NSControlSizeSmall;
    BOOL on = [self adBlockingOnForHost:u.host];
    ads.state = on ? NSControlStateValueOn : NSControlStateValueOff;
    ads.target = self;
    ads.action = @selector(siteAdBlockToggled:);
    [views addObject:row(@"shield.lefthalf.filled", @"Block Ads & Trackers", on ? @"On" : @"Off", ads, on)];
  }
  if ([u.scheme isEqualToString:@"http"] || [u.scheme isEqualToString:@"https"]) {
    NSSwitch* dev = [NSSwitch new];
    dev.controlSize = NSControlSizeSmall;
    BOOL on = DeveloperModeOnForHost(u.host);
    dev.state = on ? NSControlStateValueOn : NSControlStateValueOff;
    dev.target = self;
    dev.action = @selector(siteDeveloperModeToggled:);
    dev.toolTip = @"Full address with port in the sidebar, never archived, Developer Tools in the address pill";
    [views addObject:row(@"hammer.fill", @"Developer Mode", on ? @"On" : @"Off", dev, on)];
  }
  {  // Arc: "Automatic Picture-In-Picture" (NotArc's setting covers every site)
    NSSwitch* pip = [NSSwitch new];
    pip.controlSize = NSControlSizeSmall;
    BOOL on = SettingBool(kSettingAutoPiP);
    pip.state = on ? NSControlStateValueOn : NSControlStateValueOff;
    pip.target = self;
    pip.action = @selector(siteAutoPiPToggled:);
    [views addObject:row(@"gearshape.fill", @"Automatic Picture-In-Picture", on ? @"Allowed" : @"Blocked", pip, on)];
  }
  NSBox* line = [[NSBox alloc] initWithFrame:NSMakeRect(0, 0, inner, 1)];
  line.boxType = NSBoxSeparator;
  [line.widthAnchor constraintEqualToConstant:inner].active = YES;
  [views addObject:line];
  // Footer: the connection as a chip ("Secure" with a lock), and a round ... button with Arc's footer menu (clear cache,
  // clear cookies, manage / add extensions, all site settings, manage / new Boost) plus NotArc's own.
  NSButton* chip = [NSButton buttonWithTitle:secure ? @"Secure" : @"Not Secure" target:nil action:nil];
  chip.image = [NSImage imageWithSystemSymbolName:secure ? @"lock.fill" : @"exclamationmark.triangle.fill" accessibilityDescription:nil];
  chip.imagePosition = NSImageLeading;
  chip.imageHugsTitle = YES;
  chip.bordered = NO;
  chip.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
  chip.contentTintColor = secure ? NSColor.labelColor : NSColor.systemOrangeColor;
  chip.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:11 weight:NSFontWeightSemibold];
  chip.identifier = @"siteFooter";
  chip.toolTip = secure ? @"Connection is secure" : @"Connection is not secure";
  chip.wantsLayer = YES;
  chip.layer.cornerRadius = 8;
  chip.layer.backgroundColor = chipFill.CGColor;
  [chip.widthAnchor constraintEqualToConstant:secure ? 82 : 104].active = YES;
  [chip.heightAnchor constraintEqualToConstant:32].active = YES;
  NSView* fspacer = [NSView new];
  [fspacer setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  NSButton* more = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"ellipsis" accessibilityDescription:@"More"]
                                      target:self action:@selector(siteSettingsFooterMenu:)];
  more.bordered = NO;
  more.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightBold];
  more.toolTip = @"More";
  more.identifier = @"siteFooterMenu";
  more.contentTintColor = NSColor.labelColor;
  more.wantsLayer = YES;
  more.layer.cornerRadius = 16;
  more.layer.backgroundColor = [NSColor colorWithWhite:darkPop ? 1 : 0 alpha:darkPop ? 0.14 : 0.10].CGColor;
  [more.widthAnchor constraintEqualToConstant:32].active = YES;
  [more.heightAnchor constraintEqualToConstant:32].active = YES;
  more.menu = [self siteControlsFooterMenu];
  NSStackView* foot = [NSStackView stackViewWithViews:@[ chip, fspacer, more ]];
  [foot.widthAnchor constraintEqualToConstant:inner].active = YES;
  [views addObject:foot];
  NSStackView* stack = [NSStackView stackViewWithViews:views];
  stack.orientation = NSUserInterfaceLayoutOrientationVertical;
  stack.alignment = NSLayoutAttributeLeading;
  stack.spacing = 10;
  stack.edgeInsets = NSEdgeInsetsMake(12, 12, 12, 12);
  [stack setCustomSpacing:14 afterView:actionRow];
  NSViewController* vc = [NSViewController new];
  vc.view = stack;
  stack.frame = NSMakeRect(0, 0, W, stack.fittingSize.height);
  _sitePopover = [NSPopover new];
  _sitePopover.appearance = self.window.effectiveAppearance;  // the Space's light / dark, not the app's
  _sitePopover.behavior = NSPopoverBehaviorTransient;
  _sitePopover.contentViewController = vc;
  // Anchor (Arc): the site control center button in the address pill, as Omar's screenshot showed it hanging from
  // the page's corner instead (Nov 11); the toolbar's address field in toolbar mode; else the top-left of the page.
  BOOL onPill = _toolbar.hidden && ![self sidebarCollapsed] && _siteControlsButton.window && !_siteControlsButton.isHiddenOrHasHiddenAncestor;
  if (onPill) {
    _sitePopoverAnchor = @"site";
    // NSButton isn't flipped, so MinY is its bottom edge: the popover hangs below the button.
    [_sitePopover showRelativeToRect:_siteControlsButton.bounds ofView:_siteControlsButton preferredEdge:NSRectEdgeMinY];
    return;
  }
  NSView* anchor = _content;
  if (!_toolbar.hidden)  // toolbar mode (Arc): it hangs from the toolbar's Site Controls button
    for (NSView* v in _toolbar.subviews)
      if ([v isKindOfClass:NSButton.class] && ((NSButton*)v).action == @selector(showSiteSettings:)) anchor = v;
  NSRect r = _toolbar.hidden ? NSMakeRect(8, NSMaxY(_content.bounds) - 4, 1, 1) : anchor.bounds;
  _sitePopoverAnchor = _toolbar.hidden ? @"page" : @"toolbar";
  [_sitePopover showRelativeToRect:r ofView:anchor preferredEdge:NSRectEdgeMinY];  // below (neither view is flipped)
}

- (NSMenu*)siteControlsFooterMenu {
  NSMenu* m = [[NSMenu alloc] initWithTitle:@"Site"];
  m.autoenablesItems = NO;
  for (NSArray* a in @[ @[ @"Clear Cache", @"siteSettingsClearCache:" ], @[ @"Clear Cookies", @"siteSettingsClearCookies:" ], @[ @"-" ],
                        @[ @"Manage Extensions", @"siteSettingsManageExtensions:" ], @[ @"Add Extension", @"siteSettingsAddExtension:" ],
                        @[ @"-" ], @[ @"All Site Settings", @"siteSettingsAll:" ], @[ @"Manage Boosts", @"siteSettingsManageBoosts:" ],
                        @[ @"New Boost", @"siteSettingsNewBoost:" ], @[ @"-" ], @[ @"Reset Permissions", @"siteSettingsReset:" ],
                        @[ @"Manage Ad Blockers...", @"showManageAdBlockers:" ] ]) {
    if ([a[0] isEqual:@"-"]) {
      [m addItem:NSMenuItem.separatorItem];
      continue;
    }
    if ([a[1] isEqual:@"showManageAdBlockers:"] && !SettingBool(kSettingBlockAds)) continue;
    NSMenuItem* mi = [m addItemWithTitle:a[0] action:NSSelectorFromString(a[1]) keyEquivalent:@""];
    mi.target = self;
    if ([a[1] isEqual:@"siteSettingsManageExtensions:"] || [a[1] isEqual:@"siteSettingsAll:"]) mi.enabled = ChromePagesEnabled();
  }
  return m;
}
- (void)siteSettingsFooterMenu:(NSButton*)sender {
  [sender.menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSHeight(sender.bounds) + 4) inView:sender];
}
- (void)siteSettingsClearCache:(id)sender {
  [_sitePopover close];
  CefRefPtr<CefBrowser> b = [self currentBrowser];
  NSURL* u = [NSURL URLWithString:_shown.url ?: @""];
  if (!b || !u.host.length) return;
  // This site's caches (Cache Storage, service workers, shader cache), then a reload that skips the HTTP cache.
  CefRefPtr<CefDictionaryValue> params = CefDictionaryValue::Create();
  NSString* origin = [NSString stringWithFormat:@"%@://%@%@", u.scheme, u.host, u.port ? [NSString stringWithFormat:@":%@", u.port] : @""];
  params->SetString("origin", origin.UTF8String);
  params->SetString("storageTypes", "cache_storage,service_workers,shader_cache");
  b->GetHost()->ExecuteDevToolsMethod(0, "Storage.clearDataForOrigin", params);
  b->ReloadIgnoreCache();
}
- (void)siteSettingsManageExtensions:(id)sender {
  [_sitePopover close];
  [self manageExtensions:sender];
}
- (void)siteSettingsAddExtension:(id)sender {
  [_sitePopover close];
  [self installExtension:sender];
}
- (void)siteSettingsAll:(id)sender {
  [_sitePopover close];
  [self openInNewTab:@"chrome://settings/content/all"];
}
- (void)siteSettingsManageBoosts:(id)sender {
  [_sitePopover close];
  [self showLibrary:sender];
}
- (void)siteSettingsNewBoost:(id)sender {
  [_sitePopover close];
  [self editBoost:sender];
}
- (void)siteSettingsTogglePin:(NSButton*)sender {
  NotArcExtension* x = objc_getAssociatedObject(sender, &kSiteExtensionKey);
  if (!x) return;
  BOOL pinned = ![self extensionIsPinned:x.extensionID];
  [self setExtension:x.extensionID pinned:pinned];
  sender.image = [NSImage imageWithSystemSymbolName:pinned ? @"pin.fill" : @"pin" accessibilityDescription:pinned ? @"Unpin" : @"Pin"];
  sender.contentTintColor = pinned ? NSColor.labelColor : NSColor.tertiaryLabelColor;
  sender.toolTip = pinned ? @"Unpin from the address bar" : @"Pin to the address bar";
}
- (void)siteSettingsOpenExtension:(NSClickGestureRecognizer*)g {
  NotArcExtension* x = objc_getAssociatedObject(g, &kSiteExtensionKey);
  [_sitePopover close];
  if (x) [self showPopupOfExtension:x];
}

- (IBAction)showManageAdBlockers:(id)sender {
  [_sitePopover close];
  [ManageAdBlockersWindowController.shared showWindow:sender];
}

// Cosmetic filter-list rules (#53): a style sheet that hides matching elements, injected on page load like Boosts.
static std::string JSStringLiteral(const std::string& s) {
  std::string out = "\"";
  out.reserve(s.size() + 16);
  for (char c : s) {
    switch (c) {
      case '\\': out += "\\\\"; break;
      case '"': out += "\\\""; break;
      case '\n': out += "\\n"; break;
      case '\r': out += "\\r"; break;
      case '<': out += "\\x3c"; break;
      default:
        if ((unsigned char)c < 0x20) out += ' ';
        else out += c;
    }
  }
  out += "\"";
  return out;
}

- (void)applyAdBlockCosmeticsToBrowser:(int)browserId url:(NSString*)url {
  auto it = _browsers.find(browserId);
  if (it == _browsers.end()) return;
  std::string css = content_blocker::CosmeticCSS(url.UTF8String ?: "");
  static NSMutableSet* styled;  // browsers whose page got a style sheet, so a turned-off list also cleans up
  if (!styled) styled = [NSMutableSet set];
  if (css.empty() && ![styled containsObject:@(browserId)]) return;
  if (css.empty()) [styled removeObject:@(browserId)];
  else [styled addObject:@(browserId)];
  std::string js = "(function(){var id='__notarc_adblock__';var s=document.getElementById(id);var css=" +
                   JSStringLiteral(css) +
                   ";if(!css){if(s)s.remove();return;}if(!s){s=document.createElement('style');s.id=id;"
                   "(document.head||document.documentElement).appendChild(s);}s.textContent=css;})();";
  CefRefPtr<CefFrame> f = it->second->GetMainFrame();
  f->ExecuteJavaScript(js, f->GetURL(), 0);
}

static NSString* AdBlockSiteKey(NSString* host) {
  NSString* h = host.lowercaseString;
  return [h hasPrefix:@"www."] ? [h substringFromIndex:4] : h;
}

- (BOOL)adBlockingOnForHost:(NSString*)host {
  if (!host.length) return SettingBool(kSettingBlockAds);
  NSString* key = AdBlockSiteKey(host);
  for (NSString* e in SettingObject(kSettingAdBlockExceptions))
    if ([key isEqualToString:e] || [key hasSuffix:[@"." stringByAppendingString:e]]) return NO;
  return SettingBool(kSettingBlockAds);
}

- (void)setAdBlocking:(BOOL)on forHost:(NSString*)host {
  if (!host.length) return;
  NSString* key = AdBlockSiteKey(host);
  NSMutableArray* list = [SettingObject(kSettingAdBlockExceptions) mutableCopy] ?: [NSMutableArray array];
  [list removeObject:key];
  if (!on) [list addObject:key];
  SettingSetObject(kSettingAdBlockExceptions, list);
  ApplyContentBlockerSettings();
}

- (void)siteAdBlockToggled:(NSButton*)sender {
  NSString* host = [NSURL URLWithString:_siteSettingsOrigin].host;
  [self setAdBlocking:sender.state == NSControlStateValueOn forHost:host];
  if (auto b = [self currentBrowser]) b->Reload();  // Arc reloaded so the change shows
}

- (void)siteAutoPiPToggled:(NSButton*)sender {
  SettingSetBool(kSettingAutoPiP, sender.state == NSControlStateValueOn);
  for (NSView* v in sender.superview.subviews)  // the row's state follows the switch
    if ([v isKindOfClass:NSStackView.class])
      for (NSView* x in v.subviews)
        if ([x.identifier isEqual:@"siteSubtitle"]) ((NSTextField*)x).stringValue = sender.state == NSControlStateValueOn ? @"Allowed" : @"Blocked";
}
- (void)siteDeveloperModeToggled:(NSButton*)sender {
  SetDeveloperMode(sender.state == NSControlStateValueOn, [NSURL URLWithString:_siteSettingsOrigin].host);
}

- (void)sitePermissionChosen:(NSPopUpButton*)pop {
  NSInteger i = pop.indexOfSelectedItem;
  [self setSitePermission:pop.identifier value:i == 0 ? nil : @(i == 1) forOrigin:_siteSettingsOrigin];
  for (NSView* v in pop.superview.subviews)  // the row's subtitle follows the choice
    if ([v isKindOfClass:NSStackView.class])
      for (NSView* x in v.subviews)
        if ([x.identifier isEqual:@"siteSubtitle"]) ((NSTextField*)x).stringValue = i == 0 ? @"Ask" : (i == 1 ? @"Allowed" : @"Blocked");
}
- (IBAction)siteShare:(NSButton*)sender {
  NSString* url = _shown ? [self itemCurrentURL:_shown] : nil;
  NSURL* u = url.length ? [NSURL URLWithString:url] : nil;
  if (!u) return;
  NSSharingServicePicker* picker = [[NSSharingServicePicker alloc] initWithItems:@[ u ]];
  [picker showRelativeToRect:sender.bounds ofView:sender preferredEdge:NSRectEdgeMinY];
}
- (NSString*)siteControlsStyle {  // tests (V49)
  NSView* root = _sitePopover.contentViewController.view;
  __block int actions = 0, rows = 0, sections = 0, footer = 0;
  __block void (^walk)(NSView*);
  void (^w)(NSView*) = ^(NSView* v) {
    if ([v.identifier isEqual:@"siteAction"]) ++actions;
    if ([v.identifier isEqual:@"siteRow"]) ++rows;
    if ([v.identifier isEqual:@"siteSection"]) ++sections;
    if ([v.identifier isEqual:@"siteFooter"]) ++footer;
    for (NSView* s in v.subviews) walk(s);
  };
  walk = w;
  if (root) walk(root);
  walk = nil;
  __block int extRows = 0, pins = 0, addExt = 0;
  __block NSString* footerMenu = @"-";
  __block void (^walk2)(NSView*);
  void (^w2)(NSView*) = ^(NSView* v) {
    if ([v.identifier isEqual:@"siteExtension"]) ++extRows;
    if ([v.identifier isEqual:@"sitePin"]) ++pins;
    if ([v.identifier isEqual:@"siteAddExtension"]) ++addExt;
    if ([v.identifier isEqual:@"siteFooterMenu"]) {
      NSMutableArray* t = [NSMutableArray array];
      for (NSMenuItem* mi in ((NSButton*)v).menu.itemArray) if (!mi.isSeparatorItem) [t addObject:mi.title];
      footerMenu = [t componentsJoinedByString:@"|"];
    }
    for (NSView* s in v.subviews) walk2(s);
  };
  walk2 = w2;
  if (root) walk2(root);
  walk2 = nil;
  return [NSString stringWithFormat:@"actions=%d rows=%d sections=%d footer=%d anchor=%@ extensions=%d pins=%d addExtension=%d footerMenu=%@ "
                                    @"width=%.0f",
                                    actions, rows, sections, footer, _sitePopoverAnchor ?: @"-", extRows, pins, addExt, footerMenu,
                                    NSWidth(root.frame)];
}

- (void)siteSettingsClearCookies:(id)sender {
  [_sitePopover close];
  [self clearCookiesAndRefresh:nil];
}

- (void)siteSettingsReset:(id)sender {
  [_sitePopover close];
  [self resetSitePermissions:nil];
}

- (void)showCrashedViewFor:(ArcItem*)item status:(int)status {
  item.crashed = YES;
  item.mediaPlaying = item.mediaPaused = NO;
  NSView* web = [self webViewForItem:item];
  if (!web) return;
  if (!_crashViews) _crashViews = [NSMutableDictionary dictionary];
  [_crashViews[@(item.browserId)] removeFromSuperview];
  // Arc's sad tab: the page card turns plain with one centred drawing, a single line, and "Reload" as a link in it.
  NSBox* v = [[NSBox alloc] initWithFrame:web.bounds];  // a box's fill follows light / dark as it changes
  v.boxType = NSBoxCustom;
  v.borderWidth = 0;
  v.contentViewMargins = NSZeroSize;
  v.fillColor = NSColor.textBackgroundColor;
  v.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  NSImageView* icon = [NSImageView imageViewWithImage:SadPageGlyph()];
  icon.contentTintColor = NSColor.tertiaryLabelColor;
  icon.identifier = @"sadGlyph";
  [icon.widthAnchor constraintEqualToConstant:72].active = YES;
  [icon.heightAnchor constraintEqualToConstant:80].active = YES;
  // 2 = killed, 3 = crashed, 4 = out of memory (cef_termination_status_t).
  NSString* why = status == 4 ? @"This page ran out of memory." : (status == 2 ? @"This page was stopped." : @"This page stopped working.");
  NSTextField* line = [NSTextField labelWithString:why];
  line.font = [NSFont systemFontOfSize:14 weight:NSFontWeightMedium];
  line.textColor = NSColor.secondaryLabelColor;
  line.identifier = @"sadLine";
  NSButton* reload = [NSButton buttonWithTitle:@"Reload" target:self action:@selector(crashReloadClicked:)];
  reload.bordered = NO;
  reload.attributedTitle = [[NSAttributedString alloc]
      initWithString:@"Reload"
          attributes:@{NSForegroundColorAttributeName : NSColor.linkColor,
                       NSFontAttributeName : [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold]}];
  reload.keyEquivalent = @"\r";
  reload.tag = item.browserId;
  reload.identifier = @"sadReload";
  NSStackView* row = [NSStackView stackViewWithViews:@[ line, reload ]];
  row.spacing = 4;
  NSStackView* stack = [NSStackView stackViewWithViews:@[ icon, row ]];
  stack.orientation = NSUserInterfaceLayoutOrientationVertical;
  stack.spacing = 18;
  stack.translatesAutoresizingMaskIntoConstraints = NO;
  [v.contentView addSubview:stack];
  [NSLayoutConstraint activateConstraints:@[
    [stack.centerXAnchor constraintEqualToAnchor:v.contentView.centerXAnchor],
    [stack.centerYAnchor constraintEqualToAnchor:v.contentView.centerYAnchor constant:-20]
  ]];
  [web addSubview:v positioned:NSWindowAbove relativeTo:nil];
  _crashViews[@(item.browserId)] = v;
  if ([_outline rowForItem:item] >= 0) [_outline reloadItem:item];
}

- (NSString*)crashViewStyleForItem:(ArcItem*)item {  // tests (V10)
  NSView* v = _crashViews[@(item.browserId)];
  if (!v) return @"none";
  __block int glyph = 0, line = 0, link = 0;
  __block void (^walk)(NSView*) = nil;
  void (^w)(NSView*) = ^(NSView* x) {
    if ([x.identifier isEqual:@"sadGlyph"]) glyph = 1;
    if ([x.identifier isEqual:@"sadLine"]) line = 1;
    if ([x.identifier isEqual:@"sadReload"] && !((NSButton*)x).bordered) link = 1;
    for (NSView* s in x.subviews) walk(s);
  };
  walk = w;
  walk(v);
  walk = nil;
  return [NSString stringWithFormat:@"glyph=%d line=%d link=%d", glyph, line, link];
}
- (void)crashReloadClicked:(NSButton*)sender {
  ArcItem* item = [self itemForBrowserId:(int)sender.tag];
  if (item) [self reloadCrashedItem:item];
}

- (void)reloadCrashedItem:(ArcItem*)item {
  auto it = _browsers.find(item.browserId);
  if (it == _browsers.end()) return;
  [_crashViews[@(item.browserId)] removeFromSuperview];
  [_crashViews removeObjectForKey:@(item.browserId)];
  item.crashed = NO;
  NSString* url = [self itemCurrentURL:item];
  it->second->GetMainFrame()->LoadURL((url.length ? url : item.url).UTF8String);
  if ([_outline rowForItem:item] >= 0) [_outline reloadItem:item];
}

- (void)loadURL:(NSString*)url inItem:(ArcItem*)item {
  auto it = _browsers.find(item.browserId);
  if (it != _browsers.end()) it->second->GetMainFrame()->LoadURL(url.UTF8String);
}

- (void)sendKeyToItem:(ArcItem*)item {
  auto it = _browsers.find(item.browserId);
  if (it == _browsers.end()) return;
  it->second->GetHost()->SetFocus(true);
  CefKeyEvent e;
  e.type = KEYEVENT_RAWKEYDOWN;
  e.windows_key_code = 0x41;
  e.native_key_code = 0;
  it->second->GetHost()->SendKeyEvent(e);
  e.type = KEYEVENT_CHAR;
  e.character = e.unmodified_character = 'a';
  it->second->GetHost()->SendKeyEvent(e);
  e.type = KEYEVENT_KEYUP;
  it->second->GetHost()->SendKeyEvent(e);
  // Key events need a focused window; clicks reach the page (and the hang monitor) without one.
  CefMouseEvent m;
  m.x = 40;
  m.y = 40;
  it->second->GetHost()->SendMouseClickEvent(m, MBT_LEFT, false, 1);
  it->second->GetHost()->SendMouseClickEvent(m, MBT_LEFT, true, 1);
}

- (void)clickPageForTest:(ArcItem*)item x:(int)x y:(int)y {
  [self clickPageForTest:item x:x y:y middle:NO command:NO];
}

- (void)clickPageForTest:(ArcItem*)item x:(int)x y:(int)y middle:(BOOL)middle command:(BOOL)command {
  auto it = _browsers.find(item.browserId);
  if (it == _browsers.end()) return;
  CefMouseEvent m;
  m.x = x;
  m.y = y;
  m.modifiers = (command ? EVENTFLAG_COMMAND_DOWN : 0) | (middle ? EVENTFLAG_MIDDLE_MOUSE_BUTTON : 0);
  cef_mouse_button_type_t b = middle ? MBT_MIDDLE : MBT_LEFT;
  it->second->GetHost()->SendMouseMoveEvent(m, false);
  it->second->GetHost()->SendMouseClickEvent(m, b, false, 1);
  it->second->GetHost()->SendMouseClickEvent(m, b, true, 1);
}

- (void)movePageMouseForTest:(ArcItem*)item x:(int)x y:(int)y {
  auto it = _browsers.find(item.browserId);
  if (it == _browsers.end()) return;
  CefMouseEvent m;
  m.x = x;
  m.y = y;
  it->second->GetHost()->SendMouseMoveEvent(m, false);
}

- (ArcItem*)hungItem { return _hungItem; }

- (void)showHungSheetFor:(ArcItem*)item {
  if (_hungAlert) return;
  _hungItem = item;
  ArcAlert* a = [ArcAlert new];
  a.messageText = @"Page Unresponsive";
  a.informativeText = [NSString stringWithFormat:@"\"%@\" isn't responding. You can wait for it or exit the page.",
                                                 item.displayTitle ?: item.url ?: @"This page"];
  [a addButtonWithTitle:@"Wait"];
  [a addButtonWithTitle:@"Exit Page"];
  _hungAlert = a;
  int browserId = item.browserId;
  __weak MainWindowController* weakSelf = self;
  [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
    MainWindowController* me = weakSelf;
    if (!me || me->_hungAlert != a) return;
    me->_hungAlert = nil;
    me->_hungItem = nil;
    if (r == NSAlertFirstButtonReturn || r == NSAlertSecondButtonReturn)
      me->_client->ResolveHung(browserId, r == NSAlertSecondButtonReturn);
  }];
}

- (void)dismissHungSheet {
  ArcAlert* a = _hungAlert;
  _hungAlert = nil;
  _hungItem = nil;
  if (a) [a dismissWithResponse:NSModalResponseAbort];
}

// Self-test hook: press a button of the open Wait/Exit sheet.
- (void)answerHungSheet:(BOOL)exitPage {
  if (!_hungAlert) return;
  ArcAlert* a = _hungAlert;
  [a dismissWithResponse:exitPage ? NSAlertSecondButtonReturn : NSAlertFirstButtonReturn];
}

#pragma mark Hover cards

- (void)mouseMoved:(NSEvent*)event {
  [self refreshThumbnailOfShownIfOlderThan:2];  // the Ctrl+Tab switcher may be next: keep the shown tab's picture fresh
  NSPoint p = [_outline convertPoint:event.locationInWindow fromView:nil];
  NSInteger row = [_outline rowAtPoint:p];
  [self setSidebarHoverRow:row];
  if (row >= 0 && [_outline itemAtRow:row] == _space.unpinned) {
    // Arc: over the Today line Clear shows, but only the pointer on "+ New Tab" itself lights its pill.
    SidebarRowView* rv = (SidebarRowView*)[_outline rowViewAtRow:row makeIfNecessary:NO];
    if ([rv isKindOfClass:SidebarRowView.class] &&
        !NSPointInRect([rv convertPoint:event.locationInWindow fromView:nil], [rv pillRect]) && rv.hovered) {
      rv.hovered = NO;
      rv.needsDisplay = YES;
    }
  }
  ArcItem* item = row >= 0 ? [_outline itemAtRow:row] : nil;
  if (!item.url.length || item.isSection) item = nil;
  if (item == _hoverItem) return;
  _hoverItem = item;
  [_hoverTimer invalidate];
  _hoverTimer = nil;
  if (_hoverCard.isVisible) [self hideHoverCard];
  if (!item) return;
  __weak MainWindowController* weakSelf = self;
  _hoverTimer = [NSTimer scheduledTimerWithTimeInterval:kHoverCardDelay repeats:NO block:^(NSTimer* t) {
    MainWindowController* me = weakSelf;
    if (me && me->_hoverItem == item) [me showHoverCardForItem:item];
  }];
}

- (void)mouseExited:(NSEvent*)event {
  [self setSidebarHoverRow:-1];
  _hoverItem = nil;
  [_hoverTimer invalidate];
  _hoverTimer = nil;
  [self hideHoverCard];
}

- (BOOL)hoverCardShown { return _hoverCard.isVisible; }
- (BOOL)hoverCardHasThumbnail { return NO; }  // Arc 1.177: a sidebar row's hover card is text only (no page picture)
- (NSString*)hoverCardStyle {  // tests: Arc's small tooltip card (two lines, no picture), its fill, where it sits
  HoverTipView* v = (HoverTipView*)_hoverCard.contentView;
  if (![v isKindOfClass:HoverTipView.class]) return @"-";
  return [NSString stringWithFormat:@"tip=1 picture=0 lines=%lu hint=%d size=%.0fx%.0f",
                                    (unsigned long)(v.subtitle.length ? 2 : 1), [v.subtitle isEqual:@"Double-click to rename"],
                                    NSWidth(_hoverCard.frame), NSHeight(_hoverCard.frame)];
}
- (NSColor*)hoverCardFillForTest { return [(HoverTipView*)_hoverCard.contentView fillForAppearance:_hoverCard.effectiveAppearance]; }
- (NSPoint)hoverCardOffsetForTest {  // the card's top-left from the pointer it was placed for, in screen points (y down)
  return NSMakePoint(NSMinX(_hoverCard.frame) - _hoverCardPointer.x, _hoverCardPointer.y - NSMaxY(_hoverCard.frame));
}

- (void)hideHoverCard {
  if (_hoverCard.parentWindow) [_hoverCard.parentWindow removeChildWindow:_hoverCard];
  [_hoverCard orderOut:nil];
}

// Arc 1.177 (shots/arc/3/tab-hover-card-*, probe-hover-*): resting on a sidebar row shows a small rounded card 12 pt right
// of and 6 pt under the pointer: the row's whole title in bold, then "Double-click to rename" in a dimmer line. Light: an
// indigo-tinted white card with indigo text; dark: a deep indigo card with lavender text. No page picture, no arrow.
- (NSArray<NSString*>*)showHoverCardForItem:(ArcItem*)item {
  [self hideHoverCard];
  NSInteger row = [_outline rowForItem:item];
  if (row < 0 || !item.url.length) return nil;
  NSString* url = [self itemCurrentURL:item];
  NSString* title = item.displayTitle.length ? item.displayTitle : url;
  NSArray<NSString*>* lines = @[ title ?: @"", @"Double-click to rename" ];
  if (!_hoverCard) {
    _hoverCard = [[UnconstrainedPanel alloc] initWithContentRect:NSMakeRect(0, 0, 10, 10)
                                                      styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                        backing:NSBackingStoreBuffered
                                                          defer:YES];
    _hoverCard.opaque = NO;
    _hoverCard.backgroundColor = NSColor.clearColor;
    _hoverCard.hasShadow = YES;
    _hoverCard.ignoresMouseEvents = YES;
    _hoverCard.hidesOnDeactivate = NO;
    _hoverCard.releasedWhenClosed = NO;
    _hoverCard.contentView = [HoverTipView new];
  }
  HoverTipView* tip = (HoverTipView*)_hoverCard.contentView;
  tip.title = lines[0];
  tip.subtitle = lines[1];
  _hoverCard.appearance = self.window.effectiveAppearance;
  _hoverCard.alphaValue = self.window.alphaValue < 0.05 ? self.window.alphaValue : 1;  // hidden test windows stay hidden
  NSSize size = [tip fittingSizeForTip];
  // The pointer, if it's over this row; else (tests, keyboard) the row's middle.
  NSRect rowScreen = [self.window convertRectToScreen:[_outline convertRect:[_outline rectOfRow:row] toView:nil]];
  NSPoint at = NSEvent.mouseLocation;
  if (!NSPointInRect(at, rowScreen)) at = NSMakePoint(NSMinX(rowScreen) + 74, NSMidY(rowScreen));
  at = NSMakePoint(round(at.x), round(at.y));  // windows sit on whole points: keep Arc's 12 / 6 offset exact
  _hoverCardPointer = at;
  [_hoverCard setFrame:NSMakeRect(at.x + 12, at.y - 6 - size.height, size.width, size.height) display:NO];
  [tip setNeedsDisplay:YES];
  [self.window addChildWindow:_hoverCard ordered:NSWindowAbove];
  [_hoverCard orderFront:nil];
  return lines;
}

- (void)outlineViewSelectionDidChange:(NSNotification*)notification {
  BOOL multi = _outline.selectedRowIndexes.count > 1;
  ArcItem* shownItem = [self shownItem];
  [_outline enumerateAvailableRowViewsUsingBlock:^(NSTableRowView* rv, NSInteger r) {
    if (![rv isKindOfClass:SidebarRowView.class]) return;
    SidebarRowView* sr = (SidebarRowView*)rv;
    BOOL shown = shownItem && [self->_outline itemAtRow:r] == shownItem;
    if (sr.multi != multi || sr.shownRow != shown) {
      sr.multi = multi;
      sr.shownRow = shown;
      rv.needsDisplay = YES;
    }
  }];
  [self hideHoverCard];
  if (_syncingSidebar) return;  // redrawing for another window's change: never switch tabs here
  if (_outline.selectedRowIndexes.count > 1) return;  // multi-select only marks rows; it doesn't switch tabs
  ArcItem* item = [_outline itemAtRow:_outline.selectedRow];
  if (item.isSplit) {
    if ([item.children containsObject:_shown]) return;
    // Reopen the pane that was focused last.
    ArcItem* pane = item.children.firstObject;
    for (ArcItem* c in item.children)
      if (c.lastActiveAt && (!pane.lastActiveAt || [c.lastActiveAt compare:pane.lastActiveAt] == NSOrderedDescending))
        pane = c;
    if (pane) [self showItem:pane];
    return;
  }
  if (item && item != _shown) [self showItem:item];
}

- (void)selectSidebarRowFor:(ArcItem*)item {
  NSInteger row = [_outline rowForItem:item];
  ArcItem* parent = [self parentOfItem:item];
  if (row < 0 && parent.isSplit) row = [_outline rowForItem:parent];
  if (row >= 0 && row != _outline.selectedRow)
    [_outline selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
  if (row < 0 && _outline.selectedRow >= 0) [_outline deselectAll:nil];  // e.g. a Favorite is on screen
  _favGrid.needsDisplay = YES;
}

#pragma mark Persistence

// Coalesce bursts of changes (page titles arrive several times per load) into one write.
- (void)scheduleSave { [self scheduleSaveFrom:self]; }

- (void)scheduleSaveFrom:(MainWindowController*)origin {
  if (_incognito) return;  // its Space is its own and never saved
  if (gMainWindow && gMainWindow != self) {  // one writer: the main window saves the shared sidebar
    [gMainWindow scheduleSaveFrom:origin];
    return;
  }
  if (gWindows.count > 1) {
    if (!_sidebarDirtyFrom) _sidebarDirtyFrom = [NSHashTable weakObjectsHashTable];
    [_sidebarDirtyFrom addObject:origin];
    if (!_sidebarRefreshScheduled) {
      _sidebarRefreshScheduled = YES;
      __weak MainWindowController* weakMain = self;
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), dispatch_get_main_queue(), ^{
        [weakMain refreshOtherWindows];
      });
    }
  }
  if (!self.storePath || _saveScheduled) return;
  _saveScheduled = YES;
  __weak MainWindowController* weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    [weakSelf saveSidebarNow];
  });
}

// Another window changed the shared sidebar: redraw ours. A window that made the change already redrew itself.
- (void)refreshOtherWindows {
  _sidebarRefreshScheduled = NO;
  NSArray* origins = _sidebarDirtyFrom.allObjects;
  [_sidebarDirtyFrom removeAllObjects];
  for (MainWindowController* w in [gWindows copy]) {
    if (origins.count == 1 && origins.firstObject == w) continue;
    [w sidebarModelChanged];
  }
}

- (void)sidebarModelChanged {
  if (!_content) return;
  if (_space && ![_spaces containsObject:_space]) {  // our Space was deleted elsewhere
    _space = nil;
    _shown = nil;
    [self rebuildSpacePicker];
    if (_spaces.count) [self switchToSpace:_spaces.firstObject];
    return;
  }
  _syncingSidebar = YES;
  [self reloadSidebar];
  if (_spacePicker.numberOfItems != (NSInteger)_spaces.count) [self rebuildSpacePicker];
  [self selectSidebarRowFor:_shown];
  _syncingSidebar = NO;
}

- (BOOL)sidebarShowsItem:(ArcItem*)item { return item && [_outline rowForItem:item] >= 0; }  // tests

- (void)saveSidebarNow {
  if (_incognito) return;
  if (gMainWindow && gMainWindow != self) {
    [gMainWindow saveSidebarNow];
    return;
  }
  _saveScheduled = NO;
  if (!self.storePath) return;
  NSError* error = nil;
  if (!SidebarStoreSave(_spaces, _space.spaceID, self.storePath, &error))
    std::fprintf(stderr, "sidebar save failed: %s\n", error.localizedDescription.UTF8String);
}

#pragma mark Browser basics

- (CefRefPtr<CefBrowser>)currentBrowser {
  auto it = _browsers.find(_shown.browserId);
  return it == _browsers.end() ? nullptr : it->second;
}

- (IBAction)goBack:(id)sender { if (auto b = [self currentBrowser]) b->GoBack(); }
- (IBAction)goForward:(id)sender { if (auto b = [self currentBrowser]) b->GoForward(); }
- (IBAction)reloadPage:(id)sender { if (auto b = [self currentBrowser]) b->Reload(); }
- (IBAction)hardReload:(id)sender { if (auto b = [self currentBrowser]) b->ReloadIgnoreCache(); }
- (BOOL)hasLiveBrowser { return [self currentBrowser] != nullptr; }
- (void)startDownload:(NSString*)url {
  auto b = [self currentBrowser];
  if (b) b->GetHost()->StartDownload(url.UTF8String);
}

// Self-test (declared in main.mm, not main_window.h): downloads url from item's web view. NO (nothing started) while
// that tab has no page yet: Chromium drops a download asked of a web view that hasn't committed its first page.
- (BOOL)startDownload:(NSString*)url inItem:(ArcItem*)item {
  auto it = _browsers.find(item.browserId);
  CefRefPtr<CefBrowser> b = it == _browsers.end() ? nullptr : it->second;
  if (!b || b->IsLoading() || MainFrameURL(b).empty()) return NO;
  b->GetHost()->StartDownload(url.UTF8String);
  return YES;
}

- (BOOL)isLoading { auto b = [self currentBrowser]; return b && b->IsLoading(); }
- (BOOL)canGoBack { auto b = [self currentBrowser]; return b && b->CanGoBack(); }
- (NSString*)currentURL {
  auto b = [self currentBrowser];
  return b ? [NSString stringWithUTF8String:MainFrameURL(b).c_str()] : _shown.url;
}

// Chromium zoom levels: 0 = 100%, each step is a factor of 1.2.
- (void)stepZoom:(double)delta {
  auto b = [self currentBrowser];
  if (!b) return;
  double level = delta == 0 ? 0 : b->GetHost()->GetZoomLevel() + delta;
  b->GetHost()->SetZoomLevel(MAX(-7.6, MIN(9.0, level)));
}
- (IBAction)zoomIn:(id)sender { [self stepZoom:0.5]; }
- (IBAction)zoomOut:(id)sender { [self stepZoom:-0.5]; }
- (IBAction)actualSize:(id)sender { [self stepZoom:0]; }
- (double)currentZoomLevel { auto b = [self currentBrowser]; return b ? b->GetHost()->GetZoomLevel() : 0; }

// Arc's find bar: a small rounded floating bar at the page card's top-right: field, match count, up / down
// arrows and a close button.
- (IBAction)findInPage:(id)sender {
  if (!_findBar) {
    _findBar = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 360, 40)
                                          styleMask:NSWindowStyleMaskBorderless
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    _findBar.backgroundColor = NSColor.clearColor;
    _findBar.opaque = NO;
    _findBar.hasShadow = YES;
    NSView* card = [[CommandCardView alloc] initWithFrame:NSMakeRect(0, 0, 360, 40)];
    card.wantsLayer = YES;
    card.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [_findBar.contentView addSubview:card];
    NSImageView* glass = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"magnifyingglass" accessibilityDescription:nil]];
    glass.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:12 weight:NSFontWeightMedium];
    glass.contentTintColor = NSColor.secondaryLabelColor;
    glass.frame = NSMakeRect(12, 12, 16, 16);
    [_findBar.contentView addSubview:glass];
    _findField = [[NSSearchField alloc] initWithFrame:NSMakeRect(32, 10, 188, 20)];
    _findField.placeholderString = @"Find in page";
    _findField.delegate = (id<NSSearchFieldDelegate>)self;
    _findField.sendsSearchStringImmediately = YES;
    _findField.bezeled = NO;
    _findField.drawsBackground = NO;
    _findField.focusRingType = NSFocusRingTypeNone;
    _findField.font = [NSFont systemFontOfSize:13];
    ((NSSearchFieldCell*)_findField.cell).searchButtonCell = nil;  // NotArc draws its own glass; the bar has its own X
    ((NSSearchFieldCell*)_findField.cell).cancelButtonCell = nil;
    [_findBar.contentView addSubview:_findField];
    _findLabel = [NSTextField labelWithString:@""];
    _findLabel.frame = NSMakeRect(222, 12, 66, 16);
    _findLabel.alignment = NSTextAlignmentRight;
    _findLabel.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
    _findLabel.textColor = NSColor.secondaryLabelColor;
    [_findBar.contentView addSubview:_findLabel];
    CGFloat x = 292;
    for (NSArray* d in @[ @[ @"chevron.up", @"findPrevious:", @"Previous" ], @[ @"chevron.down", @"findNext:", @"Next" ],
                          @[ @"xmark", @"closeFindBar:", @"Close" ] ]) {
      NSButton* b = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:d[0] accessibilityDescription:d[2]]
                                       target:self action:NSSelectorFromString(d[1])];
      b.bordered = NO;
      b.toolTip = d[2];
      b.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:11 weight:NSFontWeightSemibold];
      b.contentTintColor = NSColor.secondaryLabelColor;
      b.frame = NSMakeRect(x, 8, 22, 24);
      b.tag = 91;
      [_findBar.contentView addSubview:b];
      x += 22;
    }
  }
  NSRect card = [self.window convertRectToScreen:[_content convertRect:_content.bounds toView:nil]];
  [_findBar setFrameOrigin:NSMakePoint(NSMaxX(card) - 360 - 10, NSMaxY(card) - 40 - 10)];
  [self.window addChildWindow:_findBar ordered:NSWindowAbove];
  [_findBar makeKeyAndOrderFront:nil];
  if (_findSeed.length) {  // Use Selection to Find
    _findField.stringValue = _findSeed;
    _findSeed = nil;
  }
  [_findBar makeFirstResponder:_findField];
}
- (IBAction)closeFindBar:(id)sender { [self hideFindBar]; }
- (NSString*)findBarStyle {  // tests (V35)
  NSUInteger buttons = 0;
  for (NSView* v in _findBar.contentView.subviews)
    if (v.tag == 91) ++buttons;
  NSRect card = [self.window convertRectToScreen:[_content convertRect:_content.bounds toView:nil]];
  BOOL corner = fabs(NSMaxX(_findBar.frame) - (NSMaxX(card) - 10)) <= 1 && fabs(NSMaxY(_findBar.frame) - (NSMaxY(card) - 10)) <= 1;
  return [NSString stringWithFormat:@"buttons=%lu card=%d corner=%d", (unsigned long)buttons,
                                    [_findBar.contentView.subviews.firstObject isKindOfClass:CommandCardView.class], corner];
}

- (void)hideFindBar {
  if (auto b = [self currentBrowser]) b->GetHost()->StopFinding(true);
  [self.window removeChildWindow:_findBar];
  [_findBar orderOut:nil];
  [self.window makeKeyWindow];
}

- (void)findText:(NSString*)text forward:(BOOL)forward {
  auto b = [self currentBrowser];
  if (!b) return;
  if (!text.length) {
    b->GetHost()->StopFinding(true);
    _findLabel.stringValue = @"";
    return;
  }
  b->GetHost()->Find(text.UTF8String, forward, false, true);
}

- (IBAction)findNext:(id)sender { [self findText:_findField.stringValue forward:YES]; }
- (IBAction)findPrevious:(id)sender { [self findText:_findField.stringValue forward:NO]; }

- (void)findResult:(int)count active:(int)active {
  _lastFindCount = count;
  _findLabel.stringValue = count ? [NSString stringWithFormat:@"%d of %d", active, count] : @"No matches";
}

- (int)lastFindCount { return _lastFindCount; }

- (IBAction)toggleDevTools:(id)sender {
  auto b = [self currentBrowser];
  if (!b) return;
  if (b->GetHost()->HasDevTools()) {
    b->GetHost()->CloseDevTools();
    return;
  }
  CefWindowInfo info;
  CefBrowserSettings settings;
  b->GetHost()->ShowDevTools(info, nullptr, settings, CefPoint());
}

// Arc offers to translate a page that's in another language (its address bar's translatePrompt). NotArc asks the
// page for its declared language once it has loaded (the shown tab only) and offers a one-tap Translate toast, once
// per site per launch. Translating still goes through Google's web translator, only when chosen.
// Web notifications (#78): shown in Notification Center when the site is allowed (NotArc's own Site Settings answer);
// clicking one brings NotArc forward on that tab. Test runs count them instead of posting.
- (BOOL)browser:(int)browserId notification:(NSString*)json pageURL:(NSString*)pageURL {
  NSDictionary* n = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
  NSURL* u = [NSURL URLWithString:pageURL ?: @""];
  if (![n isKindOfClass:NSDictionary.class] || !u.host.length) return NO;
  NSString* origin = u.port ? [NSString stringWithFormat:@"%@://%@:%@", u.scheme, u.host, u.port]
                            : [NSString stringWithFormat:@"%@://%@", u.scheme, u.host];
  if (![[self sitePermissionsForOrigin:origin][@"notifications"] boolValue]) return NO;
  ArcItem* item = [self itemForBrowser:browserId];
  NSString* title = [n[@"title"] description].length ? [n[@"title"] description] : u.host;
  _lastNotification = @{ @"title" : title, @"body" : [n[@"body"] description] ?: @"", @"origin" : origin };
  if (self.selfTestProfiles) return YES;
  PostWebNotification(title, [n[@"body"] description] ?: @"", u.host, [n[@"tag"] description] ?: @"", item.itemID ?: @"");
  return YES;
}
- (NSDictionary*)lastNotification { return _lastNotification; }  // tests
- (void)showItemWithID:(NSString*)itemID {
  for (ArcSpace* sp in _spaces)
    for (ArcItem* section in [self sectionsOfSpace:sp]) {
      ArcItem* found = [self itemWithID:itemID under:section];
      if (!found) continue;
      if (sp != _space) [self switchToSpace:sp];
      [self showItem:found];
      if (!self.selfTestProfiles) [self.window makeKeyAndOrderFront:nil];
      return;
    }
}

- (void)detectLanguageInBrowser:(int)browserId url:(NSString*)url {
  if (!SettingBool(kSettingTranslateOffer) || ![url hasPrefix:@"http"] || [url containsString:@".translate.goog"]) return;
  ArcItem* item = [self itemForBrowser:browserId];
  if (!item || item != _shown) return;
  auto it = _browsers.find(browserId);
  if (it == _browsers.end()) return;
  it->second->GetMainFrame()->ExecuteJavaScript(
      "console.log('__notarc_lang__:'+((document.documentElement&&document.documentElement.lang)||''))", "", 0);
}
- (void)browser:(int)browserId pageLanguage:(NSString*)lang {
  ArcItem* item = [self itemForBrowser:browserId];
  NSString* offer = TranslateOfferFor(lang, NSLocale.preferredLanguages);
  NSString* host = [NSURL URLWithString:[self itemCurrentURL:item] ?: @""].host;
  if (!item || item != _shown || !offer || !host.length) return;
  if (!_translateOffered) _translateOffered = [NSMutableSet set];
  if ([_translateOffered containsObject:host]) return;
  [_translateOffered addObject:host];
  _lastTranslateOffer = offer;
  NSString* name = [NSLocale.currentLocale localizedStringForLanguageCode:offer] ?: offer;
  [self showToast:[NSString stringWithFormat:@"This page is in %@.", name] action:@"Translate" selector:@selector(translatePage:)];
}
- (NSString*)lastTranslateOffer { return _lastTranslateOffer; }  // tests
- (NSSize)lastCopiedImageSize { return _lastCopiedImageSize; }  // tests

// Developer Mode (#68): Arc's "Turn on/off Developer Mode for this site".
- (IBAction)toggleDeveloperMode:(id)sender {
  NSURL* u = [NSURL URLWithString:[self currentURL] ?: @""];
  if (!u.host.length) {
    NSBeep();
    return;
  }
  SetDeveloperMode(!DeveloperModeOnForHost(u.host), u.host);
}
- (IBAction)resetDeveloperModeSites:(id)sender { ResetDeveloperModeHosts(); }
- (BOOL)devToolsButtonShown { return _devToolsButton && !_devToolsButton.hidden; }

+ (MainWindowController*)mainController { return gMainWindow; }
+ (void)settingsDidChange {
  for (MainWindowController* w in [gWindows copy]) {
    [w applyColorScheme];
    [w applySpaceHeader:SettingBool(kSettingShowSpaceHeader)];
    [w layoutContentArea];  // toolbar on/off, and the pill
  }
}

- (IBAction)translatePage:(id)sender {
  NSString* url = [self currentURL];
  if (!url.length || !_shown) return;
  NSString* original = OriginalURLForTranslated(url);
  NSString* target = original ?: TranslateURLFor(url, PreferredTranslateLanguage());
  if (!target) { NSBeep(); return; }
  [self loadURL:target inItem:_shown];
}

- (IBAction)copyCurrentURL:(id)sender {
  NSString* url = [self currentURL];
  if (!url.length) return;
  [NSPasteboard.generalPasteboard clearContents];
  [NSPasteboard.generalPasteboard setString:url forType:NSPasteboardTypeString];
}

// The page's selected text (empty when there's none), read through DevTools so it works on any page.
- (void)selectedTextOf:(ArcItem*)item done:(void (^)(NSString*))done {
  if (!item.browserId) { done(@""); return; }
  [self devtools:item method:@"Runtime.evaluate"
          params:@{@"expression" : @"String(getSelection()||'').trim()", @"returnByValue" : @YES}
            done:^(NSDictionary* r) {
              id v = r[@"result"][@"value"];
              done([v isKindOfClass:NSString.class] ? v : @"");
            }];
}

// A link that opens the page scrolled to, and highlighting, the selected text (a text fragment, #:~:text=…). With
// nothing selected it's the page's address. NOTE: Arc's "Copy URL as Quote" makes a quote link; its exact format
// isn't known, so NotArc uses the web's standard text-fragment link.
NSString* QuoteLinkFor(NSString* url, NSString* quote) {
  if (!url.length) return nil;
  NSString* base = [url componentsSeparatedByString:@"#"].firstObject;
  NSString* q = [[quote componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
      filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]].count
                    ? [[[quote componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
                          filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]]
                          componentsJoinedByString:@" "]
                    : @"";
  if (!q.length) return url;
  NSMutableCharacterSet* ok = [NSCharacterSet.URLFragmentAllowedCharacterSet mutableCopy];
  [ok removeCharactersInString:@"-,&#%"];  // text-fragment syntax characters must be escaped
  return [NSString stringWithFormat:@"%@#:~:text=%@", base, [q stringByAddingPercentEncodingWithAllowedCharacters:ok]];
}

- (IBAction)copyCurrentURLAsQuote:(id)sender {
  NSString* url = [self currentURL];
  ArcItem* item = _shown;
  if (!url.length || !item) return;
  __weak MainWindowController* weakSelf = self;
  [self selectedTextOf:item done:^(NSString* text) {
    MainWindowController* me = weakSelf;
    if (!me) return;
    NSPasteboard* pb = [me copyPasteboard];
    [pb clearContents];
    [pb setString:QuoteLinkFor(url, text) forType:NSPasteboardTypeString];
  }];
}

// Edit > Find > Use Selection to Find: the selected text becomes what Find looks for (and goes on the shared Find
// pasteboard, as in every Mac app; never from a test run).
- (IBAction)useSelectionToFind:(id)sender {
  ArcItem* item = _shown;
  if (!item) return;
  __weak MainWindowController* weakSelf = self;
  [self selectedTextOf:item done:^(NSString* text) {
    MainWindowController* me = weakSelf;
    if (!me || !text.length) return;
    me->_findSeed = text;
    if (me->_findField) me->_findField.stringValue = text;
    if (!me.selfTestProfiles) {
      NSPasteboard* find = [NSPasteboard pasteboardWithName:NSPasteboardNameFind];
      [find clearContents];
      [find setString:text forType:NSPasteboardTypeString];
    }
  }];
}
- (NSString*)findSeedForTest { return _findSeed; }

// File > Share…: macOS's share menu for the page (Mail, Messages, AirDrop, Notes…), under the toolbar's right end.
- (NSArray*)shareItems {
  NSString* url = [self currentURL];
  NSURL* u = url.length ? [NSURL URLWithString:url] : nil;
  return u ? @[ u ] : @[];
}
- (IBAction)sharePage:(id)sender {
  NSArray* items = [self shareItems];
  if (!items.count) { NSBeep(); return; }
  NSSharingServicePicker* picker = [[NSSharingServicePicker alloc] initWithItems:items];
  NSView* host = self.window.contentView;
  NSRect at = NSMakeRect(NSMaxX(host.bounds) - 60, NSMaxY(host.bounds) - 40, 1, 1);
  [picker showRelativeToRect:at ofView:host preferredEdge:NSRectEdgeMinY];
}

- (IBAction)copyCurrentURLAsMarkdown:(id)sender {
  NSString* url = [self currentURL];
  if (!url.length) return;
  NSString* title = [_shown.displayTitle stringByReplacingOccurrencesOfString:@"]" withString:@"\\]"];
  [NSPasteboard.generalPasteboard clearContents];
  [NSPasteboard.generalPasteboard setString:[NSString stringWithFormat:@"[%@](%@)", title, url]
                                    forType:NSPasteboardTypeString];
}

#pragma mark Split view

// Arc: the 10 pt gap between split panes is the divider (arcvm/sec6c.json: panes 516 + 10 + 516; arc-parity 6).
static const CGFloat kPaneGap = 10;

// Panes on screen: the whole split if the shown tab belongs to it, otherwise just that tab.
- (NSArray<ArcItem*>*)visiblePanes {
  if (_shown && [_splitItems containsObject:_shown]) return _splitItems;
  return _shown ? @[ _shown ] : @[];
}

- (NSArray<NSValue*>*)framesForPaneCount:(NSUInteger)n {
  NSMutableArray* frames = [NSMutableArray array];
  NSRect b = _content.bounds;
  if (n == 0) return frames;
  CGFloat gap = n > 1 ? kPaneGap : 0;
  CGFloat total = (_splitHorizontal ? b.size.height : b.size.width) - gap * (n - 1);
  NSArray<NSNumber*>* fractions = n > 1 && _splitGroup.splitFractions.count == n ? _splitGroup.splitFractions : nil;
  CGFloat each = floor(total / n);
  CGFloat offset = 0;
  for (NSUInteger i = 0; i < n; ++i) {
    CGFloat size = fractions ? floor(total * fractions[i].doubleValue) : each;
    if (i == n - 1) size = MAX(0, (_splitHorizontal ? b.size.height : b.size.width) - offset);  // absorb rounding
    // Horizontal splits stack top to bottom; AppKit's origin is bottom-left.
    NSRect r = _splitHorizontal ? NSMakeRect(0, b.size.height - offset - size, b.size.width, size)
                                : NSMakeRect(offset, 0, size, b.size.height);
    [frames addObject:[NSValue valueWithRect:r]];
    offset += size + gap;
  }
  return frames;
}

// The split on screen is the split item that contains the shown tab.
- (void)syncSplitState {
  ArcItem* parent = _shown ? [self parentOfItem:_shown] : nil;
  if (parent.isSplit && parent.children.count > 1) {
    _splitGroup = parent;
    _splitItems = parent.children;
    _splitHorizontal = parent.splitHorizontal;
  } else {
    _splitGroup = nil;
    _splitItems = nil;
  }
}

- (ArcItem*)splitGroupOfShown { return _splitGroup; }
- (NSUInteger)dividerCount {
  NSUInteger n = 0;
  for (NSView* d in _dividers) n += !d.hidden;
  return n;
}

- (void)layoutDividers:(NSArray<NSValue*>*)frames {
  for (NSView* d in _dividers) [d removeFromSuperview];
  _dividers = [NSMutableArray array];
  for (NSUInteger i = 0; i + 1 < frames.count; ++i) {
    NSRect a = frames[i].rectValue, b = frames[i + 1].rectValue;
    NSRect r = _splitHorizontal ? NSMakeRect(0, NSMaxY(b), _content.bounds.size.width, NSMinY(a) - NSMaxY(b))
                                : NSMakeRect(NSMaxX(a), 0, NSMinX(b) - NSMaxX(a), _content.bounds.size.height);
    SplitDividerView* d = [[SplitDividerView alloc] initWithFrame:r];
    d.owner = self;
    d.index = i;
    d.horizontal = _splitHorizontal;
    [_content addSubview:d positioned:NSWindowAbove relativeTo:nil];
    [_dividers addObject:d];
  }
}

// Moves the boundary between pane index and index+1; each pane keeps at least 10%.
- (void)moveDivider:(NSUInteger)index toPosition:(CGFloat)position {
  NSUInteger n = _splitItems.count;
  if (!_splitGroup || index + 1 >= n) return;
  NSMutableArray<NSNumber*>* f = [NSMutableArray array];
  if (_splitGroup.splitFractions.count == n) [f addObjectsFromArray:_splitGroup.splitFractions];
  else for (NSUInteger i = 0; i < n; ++i) [f addObject:@(1.0 / n)];
  double before = 0;
  for (NSUInteger i = 0; i < index; ++i) before += f[i].doubleValue;
  double pair = f[index].doubleValue + f[index + 1].doubleValue;
  double left = MIN(MAX(position - before, 0.1), pair - 0.1);
  if (pair < 0.2) return;
  f[index] = @(left);
  f[index + 1] = @(pair - left);
  _splitGroup.splitFractions = f;
  [self layoutPanes];
  [self scheduleSave];
}

- (void)layoutPanes {
  [self syncSplitState];
  NSArray<ArcItem*>* panes = [self visiblePanes];
  for (ArcItem* pane in panes) {
    [self claimBrowserOfItem:pane];  // a tab is on screen in one window at a time; its page moves here
    [self ensureBrowserForItem:pane];
  }
  NSArray<NSValue*>* frames = [self framesForPaneCount:panes.count];
  if (_maximizedPane && (panes.count < 2 || ![panes containsObject:_maximizedPane] || _maximizedPane != _shown))
    _maximizedPane = nil;  // left the split, or focused another pane
  ArcItem* maxi = _maximizedPane;
  for (auto& kv : _browsers) {
    NSUInteger index = NSNotFound;
    for (NSUInteger i = 0; i < panes.count; ++i)
      if (panes[i].browserId == kv.first) index = i;
    NSView* view = [self pageViewForBrowser:kv.second];
    BOOL visible = index != NSNotFound && (!maxi || panes[index] == maxi);
    if (visible) {
      view.frame = maxi ? _content.bounds : frames[index].rectValue;
      // A single pane follows the window; split panes are re-laid out on resize.
      view.autoresizingMask = panes.count == 1 || maxi ? (NSViewWidthSizable | NSViewHeightSizable) : NSViewNotSizable;
    }
    view.hidden = !visible;
    kv.second->GetHost()->WasHidden(!visible);
  }
  [self layoutDividers:panes.count > 1 && !maxi ? frames : @[]];
  // A maximized pane (#37) fills the card; a note in it gets the whole card too.
  if (maxi && [panes indexOfObject:maxi] != NSNotFound)
    [self layoutNoteEditorsForPanes:@[ maxi ] frames:@[ [NSValue valueWithRect:_content.bounds] ]];
  else
    [self layoutNoteEditorsForPanes:panes frames:frames];
  [self layoutEasel];
}

// MARK: Easels (Arc: easel). A canvas of page captures and text boxes, saved locally per easel.
- (NSString*)easelsDirectory {
  NSString* support = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject
      stringByAppendingPathComponent:@"NotArc"];
  return [support stringByAppendingPathComponent:self.selfTestProfiles ? @"SelfTestEasels" : @"Easels"];
}
- (void)layoutEasel {
  ArcItem* e = _shown.easelID ? _shown : nil;
  if (e != _easelItem) {
    [_easelView save];
    _easelItem = e;
    if (e) {
      if (!_easelScroll) {
        _easelScroll = [[NSScrollView alloc] initWithFrame:_content.bounds];
        _easelScroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        _easelScroll.hasVerticalScroller = YES;
        _easelScroll.hasHorizontalScroller = YES;
        _easelScroll.autohidesScrollers = YES;
        _easelScroll.scrollerStyle = NSScrollerStyleOverlay;  // no scrollbar track over the canvas
        _easelView = [[EaselView alloc] initWithFrame:_easelScroll.bounds];
        _easelView.delegate = (id<EaselViewDelegate>)self;
        _easelScroll.documentView = _easelView;
        // The tool bar floats over the top of the canvas; content starts below it and scrolls under it.
        _easelScroll.automaticallyAdjustsContentInsets = NO;
        _easelScroll.contentInsets = NSEdgeInsetsMake(56, 0, 0, 0);
      }
      [_easelView loadFromDirectory:[[self easelsDirectory] stringByAppendingPathComponent:e.easelID]];
      // Opening an easel refreshes its live clips (off-screen, asynchronously; only easels that have clips).
      [self refreshLiveClips:NO];
    }
  }
  _easelScroll.hidden = !e;
  NSView* bar = _easelView ? _easelView.toolbar : nil;
  bar.hidden = !e;
  if (e) {
    _easelScroll.frame = _content.bounds;
    [_content addSubview:_easelScroll positioned:NSWindowAbove relativeTo:nil];
    [_content addSubview:bar positioned:NSWindowAbove relativeTo:_easelScroll];
    NSRect b = _content.bounds;
    bar.frameOrigin = NSMakePoint(round(NSMidX(b) - bar.frame.size.width / 2),
                                  _content.isFlipped ? 12 : NSMaxY(b) - bar.frame.size.height - 12);
    bar.autoresizingMask = NSViewMinXMargin | NSViewMaxXMargin | (_content.isFlipped ? NSViewMaxYMargin : NSViewMinYMargin);
    [_easelView updateSize];
  }
}

// Live web clips (#49). A clip keeps its page address, the dragged region, the page size and scroll position. Its
// picture is re-rendered in a hidden off-screen browser in the Space's profile (so signed-in pages work), never by
// touching the user's tabs. Opening an easel refreshes clips older than a minute; File > Refresh Live Clips forces it.
static NSString* ClipKey(NSString* dir, EaselObject* o) {
  return [NSString stringWithFormat:@"%@|%@|%@", dir, o.link, NSStringFromRect(o.region)];
}
- (NSUInteger)refreshLiveClips:(BOOL)force {
  if (!_easelItem || !_easelView || !_space) return 0;
  NSString* dir = _easelView.directory;
  if (!_clipsRefreshing) _clipsRefreshing = [NSMutableSet set];
  CefRefPtr<CefRequestContext> ctx = [self contextForSpace:_space];
  CGFloat scale = self.window.backingScaleFactor ?: 2;
  NSUInteger started = 0;
  for (EaselObject* o in _easelView.liveClips) {
    if (!force && o.refreshedAt && -o.refreshedAt.timeIntervalSinceNow < 60) continue;
    NSString* key = ClipKey(dir, o);
    if ([_clipsRefreshing containsObject:key]) continue;
    [_clipsRefreshing addObject:key];
    started++;
    __weak MainWindowController* weakSelf = self;
    EaselRenderClip(ctx, o.link, o.viewport, o.scroll, o.region, scale, ^(NSData* png) {
      MainWindowController* me = weakSelf;
      if (!me) return;
      [me->_clipsRefreshing removeObject:key];
      me.clipRefreshesFinished++;
      if (!png || ![me->_easelView.directory isEqualToString:dir]) return;  // failed, or another easel is open now
      for (EaselObject* cur in me->_easelView.liveClips)
        if ([ClipKey(dir, cur) isEqualToString:key]) [me->_easelView replaceImageOf:cur png:png];
    });
  }
  return started;
}
- (IBAction)refreshLiveClipsFromMenu:(id)sender {
  if (![self refreshLiveClips:YES] && !_easelView.liveClips.count) NSBeep();
}
- (void)easelDidChange:(EaselView*)easel {
  // An easel is named from its first text box, like a note from its first line.
  NSString* t = nil;
  for (EaselObject* o in easel.objects)
    if ([o.kind isEqualToString:@"text"] && o.text.length) { t = o.text; break; }
  if (_easelItem && !(t == _easelItem.liveTitle || [t isEqualToString:_easelItem.liveTitle])) {
    _easelItem.liveTitle = t;
    [_outline reloadItem:_easelItem];
    [self scheduleSave];
  }
}
- (void)easel:(EaselView*)easel openLink:(NSString*)url { [self openInNewTab:url]; }
// The easel's Capture button: go back to the page you came from and pick an area; it lands on this easel.
- (void)easelWantsCapture:(EaselView*)easel {
  ArcItem* page = nil;
  for (ArcItem* it in [self recentTabsForSwitcherMax:8])
    if (it.url.length && !it.easelID && !it.noteID) { page = it; break; }
  if (!page) { NSBeep(); return; }
  [self showItem:page];
  [self captureAreaToEasel:nil];
}
- (ArcItem*)createEaselWithID:(NSString*)easelID {
  if (!_space) return nil;
  ArcItem* n = [ArcItem new];
  n.itemID = NSUUID.UUID.UUIDString;
  n.easelID = easelID ?: NSUUID.UUID.UUIDString;
  n.url = [@"notarc://easel/" stringByAppendingString:n.easelID];
  n.children = [NSMutableArray array];
  n.lastActiveAt = [NSDate date];
  [_space.unpinned.children insertObject:n atIndex:0];
  [_outline reloadItem:_space.unpinned reloadChildren:YES];
  [self scheduleSave];
  [self showItem:n];
  if (easelID) [self easelDidChange:_easelView];  // reopened: title from its first text box
  return n;
}
- (IBAction)newEasel:(id)sender { [self createEaselWithID:nil]; }

// Arc's history, per profile, into NotArc's History (Cmd+Y), tagged with the Space that uses that profile.
// Read-only on Arc's side; history isn't encrypted, so no Keychain access.
- (NSUInteger)importArcHistory {
  HistoryStore* store = [self historyStore];
  if (!store) return 0;
  NSMutableArray<ArchivedTab*>* all = [NSMutableArray array];
  NSMutableSet* done = [NSMutableSet set];
  for (ArcSpace* s in _spaces) {
    NSString* p = s.profileDirectory.length ? s.profileDirectory : @"Default";
    if ([done containsObject:p]) continue;
    [done addObject:p];
    NSError* error = nil;
    NSArray* visits = ArcReadHistory(self.arcHistoryOverride[p] ?: ArcHistoryDBPath(p), s.title, 20000, &error);
    if (visits) [all addObjectsFromArray:visits];
    else if (error) std::fprintf(stderr, "Arc history import skipped for %s: %s\n", p.UTF8String, error.localizedDescription.UTF8String);
  }
  return [store mergeVisits:all];
}

- (NSArray*)importArcExtensionsInto:(NSString*)destination fromArcUserData:(NSString*)userData {
  NSMutableArray* profiles = [NSMutableArray array];
  for (ArcSpace* s in _spaces) {
    NSString* p = s.profileDirectory.length ? s.profileDirectory : @"Default";
    if (![profiles containsObject:p]) [profiles addObject:p];
  }
  NSArray<ArcExtensionCopy*>* copies = ArcCopyExtensions(userData, profiles, destination);
  // The ones pinned in Arc's toolbar stay pinned in the pill (V69, Omar Nov 11); with no saved pins in Arc, every
  // extension is (NotArc's default). Pins already chosen in NotArc are kept, new copies added to them.
  NSMutableSet* copied = [NSMutableSet set];
  for (ArcExtensionCopy* c in copies) if (!c.skippedMV2 && c.extensionID) [copied addObject:c.extensionID];
  NSMutableArray* arcPins = [NSMutableArray array];
  for (NSString* ident in ArcPinnedExtensionIDs(userData, profiles)) if ([copied containsObject:ident]) [arcPins addObject:ident];
  if (![SettingObject(kSettingPinnedExtensions) isKindOfClass:NSArray.class]) {
    if (arcPins.count) SettingSetObject(kSettingPinnedExtensions, arcPins);
  } else {
    for (NSString* ident in arcPins) [self pinNewExtension:ident];
  }
  [self rebuildPillExtensions];
  return copies;
}

// --- Chrome extensions (#66): picker, Install Extension..., on/off and Remove ---
static BOOL gExtensionsChanged = NO;  // installs, removals and on/off since launch wait for a relaunch

- (NSString*)extensionsDirectory {
  return self.extensionsDirectoryOverride ?: NotArcExtensionsDirectory(self.selfTestProfiles);
}

- (NSMutableArray<NSString*>*)disabledExtensionIDs {
  id a = SettingObject(kDisabledExtensionsKey);
  return [a isKindOfClass:NSArray.class] ? [a mutableCopy] : [NSMutableArray array];
}

// Each Space's Chromium profile folder: extensions installed by Chromium itself (the Web Store's own button) live there.
- (NSArray<NSString*>*)chromeProfileFolders {
  if (self.extensionsDirectoryOverride) return @[];
  NSString* support = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject
      stringByAppendingPathComponent:@"NotArc"];
  NSString* p = _space.profileDirectory;
  if (!p.length) return @[];
  return @[ [support stringByAppendingPathComponent:[(self.selfTestProfiles ? @"SelfTest Space " : @"Space ") stringByAppendingString:p]] ];
}

- (NSArray<NotArcExtension*>*)installedExtensions {
  return InstalledExtensions([self extensionsDirectory], [self chromeProfileFolders],
                             [NSSet setWithArray:[self disabledExtensionIDs]]);
}

- (BOOL)extensionPickerButtonShown { return _extensionsButton && !_extensionsButton.hidden; }
- (NSInteger)relaunchRequestsForTest { return _relaunchRequests; }

- (NSMenuItem*)pickerItem:(NSString*)title action:(SEL)action object:(id)object {
  NSMenuItem* mi = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:@""];
  mi.target = self;
  mi.representedObject = object;
  return mi;
}

- (NSMenu*)extensionPickerMenuForURL:(NSString*)url {
  NSMenu* menu = [[NSMenu alloc] initWithTitle:@"Extensions"];
  menu.autoenablesItems = NO;
  NSString* pageID = ExtensionIDFromInput(url ?: @"");
  if (pageID) [menu addItem:[self pickerItem:@"Add This Extension to NotArc" action:@selector(installExtensionFromPage:) object:pageID]];
  if (gExtensionsChanged)
    [menu addItem:[self pickerItem:@"Relaunch NotArc to Apply Changes" action:@selector(relaunchToApplyExtensions:) object:nil]];
  if (menu.numberOfItems) [menu addItem:NSMenuItem.separatorItem];
  NSArray<NotArcExtension*>* list = [self installedExtensions];
  for (NotArcExtension* x in list) {
    NSString* title = x.enabled ? x.name : [x.name stringByAppendingString:@" (off)"];
    NSMenuItem* row = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
    row.representedObject = x;
    NSImage* icon = x.iconPath ? [[NSImage alloc] initWithContentsOfFile:x.iconPath] : nil;
    if (!icon) icon = [NSImage imageWithSystemSymbolName:@"puzzlepiece.extension" accessibilityDescription:nil];
    icon.size = NSMakeSize(16, 16);
    row.image = icon;
    NSMenu* sub = [[NSMenu alloc] initWithTitle:x.name];
    sub.autoenablesItems = NO;
    if (x.popupPage) [sub addItem:[self pickerItem:@"Open" action:@selector(openExtensionPopup:) object:x]];
    if (x.optionsPage) [sub addItem:[self pickerItem:@"Options" action:@selector(openExtensionOptions:) object:x]];
    for (NSMenuItem* mi in sub.itemArray) mi.enabled = x.enabled && ChromePagesEnabled();
    [sub addItem:[self pickerItem:[self extensionIsPinned:x.extensionID] ? @"Unpin" : @"Pin" action:@selector(togglePinExtension:) object:x]];
    [sub addItem:NSMenuItem.separatorItem];
    if (x.managedByNotArc) {
      [sub addItem:[self pickerItem:x.enabled ? @"Turn Off" : @"Turn On" action:@selector(toggleExtension:) object:x]];
      [sub addItem:[self pickerItem:@"Update from Chrome Web Store" action:@selector(updateExtension:) object:x]];
      [sub addItem:[self pickerItem:@"Remove..." action:@selector(removeExtension:) object:x]];
    } else {  // installed by Chromium itself: on/off and Remove live on its Extensions page
      NSMenuItem* manage = [self pickerItem:@"Manage on Extensions Page" action:@selector(manageChromeExtension:) object:x];
      manage.enabled = ChromePagesEnabled();
      [sub addItem:manage];
    }
    row.submenu = sub;
    [menu addItem:row];
  }
  if (!list.count) {
    NSMenuItem* none = [[NSMenuItem alloc] initWithTitle:@"No extensions yet" action:nil keyEquivalent:@""];
    none.enabled = NO;
    [menu addItem:none];
  }
  [menu addItem:NSMenuItem.separatorItem];
  [menu addItem:[self pickerItem:@"Install Extension..." action:@selector(installExtension:) object:nil]];
  [menu addItem:[self pickerItem:@"Chrome Web Store" action:@selector(openChromeWebStore:) object:nil]];
  NSMenuItem* manage = [self pickerItem:@"Manage Extensions" action:@selector(manageExtensions:) object:nil];
  manage.enabled = ChromePagesEnabled();
  [menu addItem:manage];
  return menu;
}

- (IBAction)showExtensionPicker:(id)sender {
  NSMenu* menu = [self extensionPickerMenuForURL:[self currentURL]];
  NSView* anchor = _extensionsButton ?: _addressPill;
  [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSHeight(anchor.bounds) + 4) inView:anchor];
}

- (void)openExtensionPage:(NSString*)page of:(NotArcExtension*)x {
  if (!page.length || !x.extensionID) return;
  NSString* rel = [page hasPrefix:@"/"] ? [page substringFromIndex:1] : page;
  [self openInNewTab:[NSString stringWithFormat:@"chrome-extension://%@/%@", x.extensionID, rel]];
}
// An extension's popup shows in a bubble under the picker button (CEF has no extension toolbar of its own).
- (IBAction)openExtensionPopup:(NSMenuItem*)sender {
  _extensionAnchorOverride = nil;  // from the picker: under the puzzle
  [self showPopupOfExtension:sender.representedObject];
}

- (ExtensionPopup*)extensionPopup { return _extensionPopup.isOpen ? _extensionPopup : nil; }
- (NSView*)extensionPopupAnchor {
  NSView* pinned = _extensionAnchorOverride;  // opened from its pinned icon: the bubble hangs from that icon (V69)
  if (pinned.window && !pinned.isHiddenOrHasHiddenAncestor) return pinned;
  return _extensionsButton && !_extensionsButton.isHiddenOrHasHiddenAncestor ? _extensionsButton : _addressPill;
}

- (ExtensionPopup*)showPopupOfExtension:(NotArcExtension*)x {
  [_extensionPopup closeBecause:@"replaced"];
  _extensionPopup = nil;
  if (!x.popupPage.length || !x.extensionID || !_space) return nil;
  if (![self contextIsReady:_space.profileDirectory]) return nil;
  NSString* rel = [x.popupPage hasPrefix:@"/"] ? [x.popupPage substringFromIndex:1] : x.popupPage;
  NSString* url = [NSString stringWithFormat:@"chrome-extension://%@/%@", x.extensionID, rel];
  ExtensionPopup* popup = [[ExtensionPopup alloc] initWithURL:url
                                                       context:[self contextForSpace:_space]
                                                        parent:self.window
                                                        anchor:[self extensionPopupAnchor]
                                                        hidden:self.selfTestProfiles];
  if (!popup) {  // couldn't make a Chrome-style page: show it the old way, in a tab
    [self openExtensionPage:x.popupPage of:x];
    return nil;
  }
  __weak MainWindowController* weakSelf = self;
  __weak ExtensionPopup* weakPopup = popup;
  popup.openURL = ^(NSString* link) {
    [weakPopup closeBecause:@"link"];
    [weakSelf openInNewTab:link];
  };
  popup.onClose = ^{
    MainWindowController* me = weakSelf;
    if (me && me->_extensionPopup == weakPopup) {
      me->_extensionPopup = nil;
      me->_extensionAnchorOverride = nil;
    }
  };
  _extensionPopup = popup;
  return popup;
}
- (IBAction)openExtensionOptions:(NSMenuItem*)sender { [self openExtensionPage:((NotArcExtension*)sender.representedObject).optionsPage of:sender.representedObject]; }
- (IBAction)manageExtensions:(id)sender { [self openInNewTab:@"chrome://extensions"]; }
- (IBAction)manageChromeExtension:(NSMenuItem*)sender {
  [self openInNewTab:[@"chrome://extensions/?id=" stringByAppendingString:((NotArcExtension*)sender.representedObject).extensionID]];
}
- (IBAction)openChromeWebStore:(id)sender { [self openInNewTab:@"https://chromewebstore.google.com/"]; }

- (BOOL)setExtension:(NSString*)extensionID enabled:(BOOL)enabled {
  if (!extensionID.length) return NO;
  NSMutableArray* off = [self disabledExtensionIDs];
  [off removeObject:extensionID];
  if (!enabled) [off addObject:extensionID];
  SettingSetObject(kDisabledExtensionsKey, off);
  gExtensionsChanged = YES;
  [self rebuildPillExtensions];
  return YES;
}
- (IBAction)toggleExtension:(NSMenuItem*)sender {
  NotArcExtension* x = sender.representedObject;
  [self setExtension:x.extensionID enabled:!x.enabled];
  [self offerRelaunchForExtensions:[NSString stringWithFormat:x.enabled ? @"%@ is turned off." : @"%@ is turned on.", x.name]];
}

- (BOOL)removeExtensionWithID:(NSString*)extensionID {
  if (!RemoveExtensionFolder([self extensionsDirectory], extensionID)) return NO;
  NSMutableArray* off = [self disabledExtensionIDs];
  [off removeObject:extensionID];
  SettingSetObject(kDisabledExtensionsKey, off);
  gExtensionsChanged = YES;
  [self rebuildPillExtensions];
  return YES;
}
- (IBAction)removeExtension:(NSMenuItem*)sender {
  NotArcExtension* x = sender.representedObject;
  ArcAlert* a = [ArcAlert new];
  a.messageText = [NSString stringWithFormat:@"Remove %@?", x.name];
  a.informativeText = @"It's deleted from NotArc and stops when NotArc relaunches.";
  [a addButtonWithTitle:@"Remove"];
  [a addButtonWithTitle:@"Cancel"];
  __weak MainWindowController* weakSelf = self;
  [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
    if (r == NSAlertFirstButtonReturn && [weakSelf removeExtensionWithID:x.extensionID])
      dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf offerRelaunchForExtensions:[NSString stringWithFormat:@"%@ is removed.", x.name]];
      });
  }];
}

- (void)installExtensionFromInput:(NSString*)input done:(void (^)(NSString* name, NSError* error))done {
  NSString* extID = ExtensionIDFromInput(input ?: @"");
  if (!extID) {
    done(nil, [NSError errorWithDomain:@"NotArcExtensions" code:2 userInfo:@{
      NSLocalizedDescriptionKey : @"Paste a link to an extension's Chrome Web Store page, or its 32-letter ID."}]);
    return;
  }
  __weak MainWindowController* weakSelf = self;
  InstallExtensionFromWebStore(extID, [self extensionsDirectory], ^(NSString* installedID, NSString* name, NSError* error) {
    if (name) {
      [weakSelf pinNewExtension:installedID];           // new extensions are pinned, as in Arc (V69)
      [weakSelf setExtension:installedID enabled:YES];  // a reinstall turns it back on (and refreshes the pill)
      [weakSelf turnOnChromePagesForExtensions];
    }
    done(name, error);
  });
}

- (void)reportExtensionInstall:(NSString*)name error:(NSError*)error {
  if (!name) {
    ArcAlert* a = [ArcAlert new];
    a.messageText = @"Couldn't install the extension";
    a.informativeText = error.localizedDescription ?: @"";
    [a beginSheetModalForWindow:self.window completionHandler:nil];
    return;
  }
  [self offerRelaunchForExtensions:[NSString stringWithFormat:@"%@ is installed.", name]];
}

// CEF loads extensions only at startup, so every change offers a relaunch, in the usual toast. With Chrome-style
// pages turned off for next time, there's nothing a relaunch would run, so the toast just says so.
- (void)offerRelaunchForExtensions:(NSString*)message {
  if (!SettingBool(kSettingChromePages)) {
    [self showToast:[message stringByAppendingString:@" Extensions need Chrome-style pages (Settings > Advanced)."]
            buttons:@[] target:self duration:8];
    return;
  }
  [self showToast:[message stringByAppendingString:@" Relaunch to apply."]
          buttons:@[ @[ @"Relaunch Now", @"relaunchToApplyExtensions:" ] ]
           target:self
           duration:15];
}

- (NSButton*)toastButtonTitled:(NSString*)title {  // tests
  for (NSView* v in _toast.subviews)
    if ([v isKindOfClass:NSButton.class] && [((NSButton*)v).title isEqualToString:title]) return (NSButton*)v;
  return nil;
}

- (IBAction)relaunchToApplyExtensions:(id)sender {
  ++_relaunchRequests;
  if (self.selfTestProfiles) return;  // tests count the request; they never quit or reopen anything
  [self hideToast];
  NSUInteger active = [DownloadManager shared].inProgressCount;
  if (active) {  // ask before quitting cancels them; once asked, the relaunch can't be called off halfway
    ArcAlert* a = [ArcAlert new];
    a.messageText = active == 1 ? @"A download is in progress." : [NSString stringWithFormat:@"%lu downloads are in progress.", (unsigned long)active];
    a.informativeText = @"Relaunching NotArc will cancel them.";
    [a addButtonWithTitle:@"Relaunch"];
    [a addButtonWithTitle:@"Cancel"];
    if ([a runModal] != NSAlertFirstButtonReturn) return;
  }
  [[Updater shared] relaunch];  // the updater's path: reopen once this copy has quit (tabs come back)
}

// Extensions only run in Chrome-style pages, so installing or importing one turns them on (for the next launch).
- (BOOL)turnOnChromePagesForExtensions {
  if (SettingBool(kSettingChromePages)) return NO;
  SettingSetBool(kSettingChromePages, YES);
  return YES;
}

- (NSString*)chromePagesNeededText:(NSString*)verb {
  return [NSString stringWithFormat:@"Extensions need Chrome-style pages, which are off (Settings > Advanced). %@ turns "
                                    @"them on; they start the next time NotArc opens.", verb];
}

- (IBAction)installExtensionFromPage:(NSMenuItem*)sender {
  __weak MainWindowController* weakSelf = self;
  [self installExtensionFromInput:sender.representedObject done:^(NSString* name, NSError* error) {
    [weakSelf reportExtensionInstall:name error:error];
  }];
}
- (IBAction)updateExtension:(NSMenuItem*)sender {  // same as a fresh install: the Web Store's current version
  __weak MainWindowController* weakSelf = self;
  [self installExtensionFromInput:((NotArcExtension*)sender.representedObject).extensionID done:^(NSString* name, NSError* error) {
    [weakSelf reportExtensionInstall:name error:error];
  }];
}

- (IBAction)installExtension:(id)sender {
  ArcAlert* a = [ArcAlert new];
  a.messageText = @"Install Extension";
  a.informativeText = @"Paste a Chrome Web Store link or an extension ID. NotArc downloads the extension from the "
                      @"Chrome Web Store and checks its signature before installing it.";
  NSTextField* field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 340, 24)];
  field.placeholderString = @"https://chromewebstore.google.com/detail/...";
  NSString* here = [self currentURL];
  if (ExtensionIDFromInput(here ?: @"")) field.stringValue = here;
  a.accessoryView = field;
  if (!SettingBool(kSettingChromePages))  // one sheet: the link, why, and the switch in the button
    a.informativeText = [a.informativeText stringByAppendingFormat:@"\n\n%@", [self chromePagesNeededText:@"Installing"]];
  [a addButtonWithTitle:SettingBool(kSettingChromePages) ? @"Install" : @"Turn On and Install"];
  [a addButtonWithTitle:@"Cancel"];
  a.window.initialFirstResponder = field;
  __weak MainWindowController* weakSelf = self;
  [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
    if (r != NSAlertFirstButtonReturn) return;
    NSString* text = field.stringValue;
    dispatch_async(dispatch_get_main_queue(), ^{
      [weakSelf installExtensionFromInput:text done:^(NSString* name, NSError* error) {
        [weakSelf reportExtensionInstall:name error:error];
      }];
    });
  }];
}

// File > Import Extensions from Arc. Copying any turns Chrome-style pages on, since that's where they run.
- (NSArray<ArcExtensionCopy*>*)importArcExtensionsTurningOnPagesInto:(NSString*)destination fromArcUserData:(NSString*)userData {
  NSArray<ArcExtensionCopy*>* copies = [self importArcExtensionsInto:destination fromArcUserData:userData];
  BOOL any = NO;
  for (ArcExtensionCopy* c in copies) if (!c.skippedMV2) any = YES;
  if (any) {
    [self turnOnChromePagesForExtensions];
    gExtensionsChanged = YES;
  }
  return copies;
}

- (IBAction)importArcExtensionsFromMenu:(id)sender {
  if (!SettingBool(kSettingChromePages)) {
    ArcAlert* ask = [ArcAlert new];
    ask.messageText = @"Import Extensions from Arc";
    ask.informativeText = [self chromePagesNeededText:@"Importing"];
    [ask addButtonWithTitle:@"Turn On and Import"];
    [ask addButtonWithTitle:@"Cancel"];
    __weak MainWindowController* weakSelf = self;
    [ask beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
      if (r == NSAlertFirstButtonReturn) dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf importArcExtensionsNow]; });
    }];
    return;
  }
  [self importArcExtensionsNow];
}

- (void)importArcExtensionsNow {
  NSArray<ArcExtensionCopy*>* copies =
      [self importArcExtensionsTurningOnPagesInto:NotArcExtensionsDirectory(NO)
                                  fromArcUserData:[ArcDataDirectory() stringByAppendingPathComponent:@"User Data"]];
  NSMutableArray* names = [NSMutableArray array], *skipped = [NSMutableArray array];
  for (ArcExtensionCopy* c in copies) [(c.skippedMV2 ? skipped : names) addObject:c.name];
  ArcAlert* a = [ArcAlert new];
  a.messageText = names.count ? [NSString stringWithFormat:@"%lu extensions copied from Arc", (unsigned long)names.count]
                              : @"No extensions to copy";
  NSMutableString* info = [NSMutableString stringWithString:[names componentsJoinedByString:@", "]];
  if (skipped.count)
    [info appendFormat:@"\n\nNot supported by current Chromium: %@ (try uBlock Origin Lite).", [skipped componentsJoinedByString:@", "]];
  if (names.count) [info appendString:@"\n\nThey load when NotArc relaunches. Password managers need one sign-in."];
  a.informativeText = info;
  __weak MainWindowController* weakSelf = self;
  NSUInteger count = names.count;
  [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse) {
    if (count) [weakSelf offerRelaunchForExtensions:count == 1 ? @"1 extension copied from Arc." :
                         [NSString stringWithFormat:@"%lu extensions copied from Arc.", (unsigned long)count]];
  }];
}

- (NSDictionary<NSString*, NSNumber*>*)importEverythingFromArcInto:(NSString*)extensionsDir userData:(NSString*)userData {
  NSUInteger history = [self importArcHistory];
  NSUInteger copied = 0, skipped = 0;
  for (ArcExtensionCopy* c in [self importArcExtensionsInto:extensionsDir fromArcUserData:userData])
    c.skippedMV2 ? ++skipped : ++copied;
  // Omar, Nov 11: Import Everything copied his Arc extensions but left Chrome-style pages off, so none of them ever
  // loaded or showed. Copying any now turns them on (they start at the next launch), like Import Extensions does.
  if (copied) {
    [self turnOnChromePagesForExtensions];
    gExtensionsChanged = YES;
  }
  NSDictionary* pw = [self importArcPasswordsFromUserData:userData];
  NSMutableDictionary* out = [@{@"history" : @(history), @"extensions" : @(copied), @"skipped" : @(skipped),
                                @"passwords" : pw[@"passwords"] ?: @(-1), @"addresses" : pw[@"addresses"] ?: @0,
                                @"cards" : pw[@"cards"] ?: @0, @"existing" : pw[@"existing"] ?: @0,
                                @"locked" : pw[@"undecryptable"] ?: @0} mutableCopy];
  if (pw[@"error"]) out[@"passwordError"] = pw[@"error"];
  return out;
}

NSString* const kArcImportCompletedKey = @"arcImportCompleted";
NSString* const kArcImportDeclinedKey = @"arcImportNotNow";

// The words shown after Import Everything from Arc (tests read them too).
NSString* ArcImportSummary(NSDictionary* n, NSDictionary* cookies) {
  NSMutableArray* lines = [NSMutableArray arrayWithObject:@"Spaces, tabs, pinned tabs and Favorites: imported"];
  NSUInteger set = [cookies[@"set"] unsignedIntegerValue];
  if (cookies) {
    [lines addObject:set ? [NSString stringWithFormat:@"Logins (cookies): %lu copied into %@ %@", (unsigned long)set,
                                                     cookies[@"profiles"],
                                                     [cookies[@"profiles"] intValue] == 1 ? @"profile" : @"profiles"]
                         : @"Logins (cookies): none copied"];
  }
  [lines addObject:[NSString stringWithFormat:@"History: %@ visits added", n[@"history"]]];
  [lines addObject:[NSString stringWithFormat:@"Extensions: %@ copied%@%@", n[@"extensions"],
                                              [n[@"skipped"] intValue] ? [NSString stringWithFormat:@" (%@ too old for current Chromium)", n[@"skipped"]] : @"",
                                              [n[@"extensions"] intValue] ? @"; they start when NotArc relaunches" : @""]];
  if (n[@"passwordError"]) {
    [lines addObject:[NSString stringWithFormat:@"Saved passwords, addresses and cards: not copied. %@", n[@"passwordError"]]];
  } else {
    NSString* already = [n[@"existing"] intValue] ? [NSString stringWithFormat:@" (%@ already here)", n[@"existing"]] : @"";
    [lines addObject:[NSString stringWithFormat:@"Saved passwords: %@ added%@", n[@"passwords"], already]];
    [lines addObject:[NSString stringWithFormat:@"Addresses and cards: %@ and %@ added", n[@"addresses"], n[@"cards"]]];
    if ([n[@"locked"] intValue])
      [lines addObject:[NSString stringWithFormat:@"%@ saved passwords or cards couldn't be unlocked with Arc's key", n[@"locked"]]];
  }
  for (NSString* e in cookies[@"errors"]) [lines addObject:e];
  if (set) [lines addObject:@"\nA few sites may still ask you to sign in again: some tie a sign-in to the browser it was made in."];
  return [lines componentsJoinedByString:@"\n"];
}

- (IBAction)importEverythingFromArcMenu:(id)sender {
  __weak MainWindowController* weakSelf = self;
  [self importEverythingFromArcThen:^(NSString* summary, BOOL ok) {
    MainWindowController* me = weakSelf;
    if (!me) return;
    ArcAlert* a = [ArcAlert new];
    a.messageText = ok ? @"Everything from Arc is here" : @"Some things couldn't come over from Arc";
    a.informativeText = summary;
    [a beginSheetModalForWindow:me.window completionHandler:^(NSModalResponse r) {
      dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf offerDefaultBrowserIfFirstLaunch]; });
    }];
  }];
}

- (void)importEverythingFromArcThen:(void (^)(NSString* summary, BOOL ok))finished {
  if (_importingFromArc) return;
  _importingFromArc = YES;
  NSString* userData = [ArcDataDirectory() stringByAppendingPathComponent:@"User Data"];
  __weak MainWindowController* weakSelf = self;
  void (^done)(NSString*, BOOL) = [finished copy];
  // One Keychain read for passwords and cookies, off the main thread (macOS may ask once).
  dispatch_async(ArcImportQueue(), ^{
    NSError* keyError = nil;
    NSData* key = ArcImportKey(&keyError);
    dispatch_async(dispatch_get_main_queue(), ^{
      MainWindowController* me = weakSelf;
      if (!me) return;
      me.arcSafeStorageKeyOverride = key;
      me->_arcKeyFailed = key == nil;
      NSMutableDictionary* n = [[me importEverythingFromArcInto:NotArcExtensionsDirectory(NO) userData:userData] mutableCopy];
      me.arcSafeStorageKeyOverride = nil;
      me->_arcKeyFailed = NO;
      if (!key)
        n[@"passwordError"] = [NSString stringWithFormat:@"macOS didn't give NotArc Arc's key (%@).",
                                                         keyError.localizedDescription ?: @"no answer"];
      [me importArcCookiesFromUserData:userData key:key done:^(NSDictionary* cookies) {
        MainWindowController* me2 = weakSelf;
        if (!me2) return;
        me2->_importingFromArc = NO;
        SettingSetObject(kArcImportCompletedKey, [NSDate date]);
        if (done) done(ArcImportSummary(n, cookies), key != nil);
      }];
    });
  });
}

#pragma mark Welcome (V56, V57)

// Browsers the welcome can bring things over from: Arc (everything), then other browsers' history and bookmarks.
- (NSArray<NSDictionary*>*)welcomeBrowsers {
  NSMutableArray* out = [NSMutableArray array];
  if ([NSFileManager.defaultManager fileExistsAtPath:[ArcDataDirectory() stringByAppendingPathComponent:@"User Data"]])
    [out addObject:@{ @"name" : @"Arc", @"kind" : @"arc" }];
  NSMutableSet* seen = [NSMutableSet setWithObject:@"Arc"];
  for (NSArray* s in DetectedHistorySources()) {
    NSString* name = [s[0] componentsSeparatedByString:@" ("].firstObject;  // "Chrome (Profile 1)" -> one card per browser
    if ([seen containsObject:name] || [s[2] isEqual:@"safari"] || [name hasPrefix:@"Arc"]) continue;
    [seen addObject:name];
    [out addObject:@{ @"name" : name, @"kind" : @"chromium", @"history" : s }];
  }
  return out;
}

- (void)showWelcome {
  if (_welcome) return;
  NSView* root = self.window.contentView;
  WelcomeView* w = [[WelcomeView alloc] initWithFrame:root.bounds];
  w.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  w.browsers = [self welcomeBrowsers];
  __weak MainWindowController* weakSelf = self;
  w.importChosen = ^(NSDictionary* browser, void (^done)(NSString*, BOOL)) { [weakSelf welcomeImport:browser done:done]; };
  w.finished = ^(BOOL makeDefault) { [weakSelf finishWelcome:makeDefault]; };
  [root addSubview:w positioned:NSWindowAbove relativeTo:nil];
  _welcome = w;
  [self.window makeFirstResponder:w];
}

- (void)welcomeImport:(NSDictionary*)browser done:(void (^)(NSString*, BOOL))done {
  if ([browser[@"kind"] isEqual:@"arc"]) {
    [self importEverythingFromArcThen:^(NSString* summary, BOOL ok) { done(summary, ok); }];
    return;
  }
  NSArray* h = browser[@"history"];
  NSUInteger visits = h ? [self importHistoryFromFile:h[1] browser:h[0] kind:h[2]] : 0;
  NSUInteger marks = 0;
  for (NSArray* s in DetectedBookmarkSources())
    if ([s[0] hasPrefix:browser[@"name"]]) {
      NSUInteger n = 0;
      ArcItem* folder = BookmarksFromChromiumFile(s[1], [@"Bookmarks from " stringByAppendingString:s[0]], &n);
      if (folder && n) {
        [self addImportedBookmarks:folder];
        marks += n;
      }
      break;
    }
  BOOL ok = visits != NSNotFound;
  done([NSString stringWithFormat:@"From %@: %lu visits in History and %lu bookmarks in a Pinned folder.", browser[@"name"],
                                  (unsigned long)(ok ? visits : 0), (unsigned long)marks], ok);
}

- (void)finishWelcome:(BOOL)makeDefault {
  SettingSetBool(@"welcomeCompleted", YES);
  SettingSetBool(@"defaultBrowserOffered", YES);
  if (!SettingObject(kArcImportCompletedKey)) SettingSetBool(kArcImportDeclinedKey, YES);  // don't ask again at launch
  if (makeDefault && !self.selfTestProfiles && !NotArcIsDefaultBrowser()) MakeNotArcDefaultBrowser(nil);
  WelcomeView* w = _welcome;
  _welcome = nil;
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    ctx.duration = ReduceMotion() ? 0 : 0.3;
    w.animator.alphaValue = 0;
  } completionHandler:^{ [w removeFromSuperview]; }];
}

- (WelcomeView*)welcomeViewForTest { return _welcome; }

// Visual parity V63/V64: the type and the measurements as laid out right now (Arc 1.169: 273 pt sidebar, 8 pt side
// insets, 36 pt pill and rows, 10 pt pill and tile corners, 8 pt row and card corners; tab titles 14 medium, Space
// title 13 semibold, command bar input 20, rows 13-14).
static NSString* FontDesc(NSFont* f) {
  CGFloat w = [[f.fontDescriptor objectForKey:NSFontTraitsAttribute][NSFontWeightTrait] doubleValue];
  NSString* name = w >= 0.35 ? @"bold" : w >= 0.27 ? @"semibold" : w >= 0.2 ? @"medium" : @"regular";
  return [NSString stringWithFormat:@"%.0f-%@", f.pointSize, name];
}
- (NSString*)layoutMetricsForTest {
  NSString* tabFont = @"-";
  for (NSInteger r = 0; r < _outline.numberOfRows; ++r) {
    ArcItem* it = [_outline itemAtRow:r];
    if (!it.url.length || it.isSplit) continue;
    NSTableCellView* cell = [_outline viewAtColumn:0 row:r makeIfNecessary:YES];
    if (cell.textField.font) { tabFont = FontDesc(cell.textField.font); break; }
  }
  NSRect pill = _addressPill.frame;
  CGFloat rowH = kRowHeight;
  return [NSString stringWithFormat:@"sidebar=%.0f inset=%.0f pill=%.0f pillRadius=%.0f row=%.0f pitch=%.0f rowRadius=%.0f "
                                    @"card=%.0f favRadius=%.0f tab=%@ space=%@ address=%@ command=%.0f",
                                    NSWidth(_sidebar.frame), NSMinX(pill), NSHeight(pill), _addressPill.layer.cornerRadius, rowH,
                                    kRowPitch, kRowRadius, _content.layer.cornerRadius, kFavRadius, tabFont,
                                    FontDesc(_spaceHeaderTitle.font), FontDesc(_addressPillText.font), kCommandFieldSize];
}

// Arc acceptance: one button the first time NotArc opens, then you keep working like you never moved.
// Arc's onboarding step: asked once, after the import question; macOS then shows its own confirmation.
- (void)offerDefaultBrowserIfFirstLaunch {
  NSUserDefaults* d = NSUserDefaults.standardUserDefaults;
  if ([d boolForKey:@"defaultBrowserOffered"] || NotArcIsDefaultBrowser() || self.window.attachedSheet ||
      ArcAlertShownOn(self.window))
    return;
  [d setBool:YES forKey:@"defaultBrowserOffered"];
  ArcAlert* a = [ArcAlert new];
  a.messageText = @"Make NotArc your default browser?";
  a.informativeText = @"Links you click in other apps will open here, routed by your Air Traffic Control rules. "
                      @"You can change this later in Settings.";
  [a addButtonWithTitle:@"Make Default"];
  [a addButtonWithTitle:@"Not Now"];
  [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
    if (r == NSAlertFirstButtonReturn) MakeNotArcDefaultBrowser(nil);
  }];
}

// Shown at launch while Arc's data is there and its import hasn't been run or turned down yet. Old builds set
// "arcImportOffered" without the person ever importing (test and dev launches did too), so that key is ignored.
BOOL ArcImportOfferDue(NSDictionary* prefs, BOOL arcDataExists) {
  return arcDataExists && !prefs[kArcImportCompletedKey] && ![prefs[kArcImportDeclinedKey] boolValue];
}

- (void)offerArcImportIfFirstLaunch {
  NSUserDefaults* d = NSUserDefaults.standardUserDefaults;
  NSMutableDictionary* prefs = [NSMutableDictionary dictionary];
  prefs[kArcImportCompletedKey] = [d objectForKey:kArcImportCompletedKey];  // nil leaves it out
  prefs[kArcImportDeclinedKey] = @([d boolForKey:kArcImportDeclinedKey]);
  BOOL arc = [NSFileManager.defaultManager fileExistsAtPath:[ArcDataDirectory() stringByAppendingPathComponent:@"User Data"]];
  if (!ArcImportOfferDue(prefs, arc)) {
    [self offerDefaultBrowserIfFirstLaunch];
    return;
  }
  if (self.window.attachedSheet || ArcAlertShownOn(self.window) || !self.window.visible) {  // another sheet first, or the window isn't up yet
    __weak MainWindowController* weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      [weakSelf offerArcImportIfFirstLaunch];
    });
    return;
  }
  ArcAlert* a = [ArcAlert new];
  a.messageText = @"Bring everything over from Arc?";
  a.informativeText = @"Your Spaces and tabs are already here. This adds your logins, so you stay signed in to your "
                      @"sites, plus your history, extensions, saved passwords, addresses and cards. macOS asks once "
                      @"to let NotArc read Arc's key. Arc itself isn't changed. You can do this later from File > "
                      @"Import Everything from Arc, or in Settings > Profiles.";
  [a addButtonWithTitle:@"Import Everything"];
  [a addButtonWithTitle:@"Not Now"];
  __weak MainWindowController* weakSelf = self;
  [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
    if (r == NSAlertFirstButtonReturn) {
      dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf importEverythingFromArcMenu:nil]; });
    } else {
      [NSUserDefaults.standardUserDefaults setBool:YES forKey:kArcImportDeclinedKey];
      dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf offerDefaultBrowserIfFirstLaunch]; });
    }
  }];
}

- (IBAction)importArcHistoryFromMenu:(id)sender {
  NSUInteger n = [self importArcHistory];
  ArcAlert* a = [ArcAlert new];
  a.messageText = n ? @"History imported from Arc" : @"No new history to import";
  a.informativeText = n ? [NSString stringWithFormat:@"%lu visits added. Open History with Cmd+Y.", (unsigned long)n]
                        : @"Everything from Arc is already here.";
  [a beginSheetModalForWindow:self.window completionHandler:nil];
}
- (IBAction)addEaselText:(id)sender {
  if (!_easelItem) { NSBeep(); return; }
  EaselObject* o = [_easelView addText:@"" at:NSMakePoint(-1, -1)];
  (void)o;
  for (NSView* v in _easelView.subviews)
    for (NSView* sub in v.subviews)
      if ([sub isKindOfClass:NSTextField.class] && [(NSTextField*)sub stringValue].length == 0) [self.window makeFirstResponder:sub];
}
// The most recently used easel in this Space, for captures (Arc adds captures to an easel).
- (ArcItem*)recentEasel {
  ArcItem* best = nil;
  NSMutableArray* stack = [NSMutableArray arrayWithObjects:_space.pinned ?: [ArcItem new], _space.unpinned ?: [ArcItem new], nil];
  while (stack.count) {
    ArcItem* it = stack.lastObject;
    [stack removeLastObject];
    if (it.easelID && (!best || [it.lastActiveAt compare:best.lastActiveAt ?: NSDate.distantPast] == NSOrderedDescending)) best = it;
    if (it.children) [stack addObjectsFromArray:it.children];
  }
  return best;
}
// Page capture (Arc: Capture, Cmd+Shift+2): the visible page as a PNG, added to the most recent easel.
- (void)capturePage:(ArcItem*)page done:(void (^)(NSData* png))done {
  auto it = _browsers.find(page.browserId);
  if (it == _browsers.end()) { if (done) done(nil); return; }
  CefRefPtr<CefBrowser> b = it->second;
  if (!_devtoolsResults) _devtoolsResults = new DevToolsResults();
  if (!_devtoolsRegs.count(page.browserId)) _devtoolsRegs[page.browserId] = b->GetHost()->AddDevToolsMessageObserver(_devtoolsResults);
  int mid = 100000 + (++_devtoolsNextId);
  void (^cb)(NSData*) = [done copy];
  _devtoolsResults->pending[mid] = [cb](bool ok, const std::string& json) {
    NSData* png = nil;
    if (ok) {
      NSData* d = [NSData dataWithBytes:json.data() length:json.size()];
      NSDictionary* r = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
      if ([r isKindOfClass:NSDictionary.class] && [r[@"data"] isKindOfClass:NSString.class])
        png = [[NSData alloc] initWithBase64EncodedString:r[@"data"] options:0];
    }
    if (cb) cb(png);
  };
  CefRefPtr<CefDictionaryValue> params = CefDictionaryValue::Create();
  params->SetString("format", "png");
  b->GetHost()->ExecuteDevToolsMethod(mid, "Page.captureScreenshot", params);
}
static CefRefPtr<CefDictionaryValue> CefDict(NSDictionary* d) {
  CefRefPtr<CefDictionaryValue> v = CefDictionaryValue::Create();
  for (NSString* k in d) {
    id o = d[k];
    if ([o isKindOfClass:NSDictionary.class]) v->SetDictionary(k.UTF8String, CefDict(o));
    else if ([o isKindOfClass:NSString.class]) v->SetString(k.UTF8String, [o UTF8String]);
    else if (o == (id)kCFBooleanTrue || o == (id)kCFBooleanFalse) v->SetBool(k.UTF8String, [o boolValue]);
    else if ([o isKindOfClass:NSNumber.class]) v->SetDouble(k.UTF8String, [o doubleValue]);
  }
  return v;
}

// Any DevTools method on a tab; the result object (or nil on failure) comes back on the main thread.
- (void)devtools:(ArcItem*)page method:(NSString*)method params:(NSDictionary*)params done:(void (^)(NSDictionary*))done {
  auto it = _browsers.find(page.browserId);
  if (it == _browsers.end()) { if (done) done(nil); return; }
  CefRefPtr<CefBrowser> b = it->second;
  if (!_devtoolsResults) _devtoolsResults = new DevToolsResults();
  if (!_devtoolsRegs.count(page.browserId)) _devtoolsRegs[page.browserId] = b->GetHost()->AddDevToolsMessageObserver(_devtoolsResults);
  int mid = 100000 + (++_devtoolsNextId);
  void (^cb)(NSDictionary*) = [done copy];
  _devtoolsResults->pending[mid] = [cb](bool ok, const std::string& json) {
    NSDictionary* r = nil;
    if (ok) {
      id o = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:json.data() length:json.size()] options:0 error:nil];
      if ([o isKindOfClass:NSDictionary.class]) r = o;
    }
    if (cb) dispatch_async(dispatch_get_main_queue(), ^{ cb(r); });
  };
  b->GetHost()->ExecuteDevToolsMethod(mid, method.UTF8String, params.count ? CefDict(params) : nullptr);
}

static NSData* PNGFrom(NSDictionary* r) {
  return [r[@"data"] isKindOfClass:NSString.class] ? [[NSData alloc] initWithBase64EncodedString:r[@"data"] options:0] : nil;
}

static NSBitmapImageRep* RepFrom(NSData* png) { return png ? [NSBitmapImageRep imageRepWithData:png] : nil; }

// Crop a capture of the visible page to a rect given in page-view points (top-left origin).
static NSData* CropPNG(NSData* png, NSRect r, NSSize viewSize) {
  NSBitmapImageRep* rep = RepFrom(png);
  if (!rep || viewSize.width <= 0) return nil;
  CGFloat s = rep.pixelsWide / viewSize.width;
  CGRect px = CGRectIntegral(CGRectMake(r.origin.x * s, r.origin.y * s, r.size.width * s, r.size.height * s));
  px = CGRectIntersection(px, CGRectMake(0, 0, rep.pixelsWide, rep.pixelsHigh));
  if (CGRectIsEmpty(px)) return nil;
  CGImageRef c = CGImageCreateWithImageInRect(rep.CGImage, px);
  NSBitmapImageRep* out = [[NSBitmapImageRep alloc] initWithCGImage:c];
  CGImageRelease(c);
  return [out representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
}

// Portrait mode: the capture on a padded background in the Space's colour, rounded and with a soft shadow.
static NSData* PortraitPNG(NSData* png, NSColor* bg) {
  NSBitmapImageRep* rep = RepFrom(png);
  if (!rep) return nil;
  CGFloat w = rep.pixelsWide, h = rep.pixelsHigh, pad = MAX(w, h) * 0.08, radius = MIN(w, h) * 0.02;
  NSBitmapImageRep* out = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)(w + 2 * pad)
      pixelsHigh:(NSInteger)(h + 2 * pad) bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
      colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
  [NSGraphicsContext saveGraphicsState];
  NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:out];
  NSRect all = NSMakeRect(0, 0, w + 2 * pad, h + 2 * pad);
  NSGradient* g = [[NSGradient alloc] initWithStartingColor:[bg blendedColorWithFraction:0.25 ofColor:NSColor.whiteColor]
                                                endingColor:[bg blendedColorWithFraction:0.2 ofColor:NSColor.blackColor]];
  [g drawInRect:all angle:-45];
  NSRect card = NSMakeRect(pad, pad, w, h);
  NSShadow* sh = [NSShadow new];
  sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.35];
  sh.shadowBlurRadius = pad * 0.35;
  sh.shadowOffset = NSMakeSize(0, -pad * 0.08);
  [NSGraphicsContext saveGraphicsState];
  [sh set];
  NSBezierPath* path = [NSBezierPath bezierPathWithRoundedRect:card xRadius:radius yRadius:radius];
  [NSColor.whiteColor setFill];
  [path fill];
  [NSGraphicsContext restoreGraphicsState];
  [path addClip];
  [rep drawInRect:card];
  [NSGraphicsContext restoreGraphicsState];
  return [out representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
}

- (NSColor*)captureBackgroundColor {
  NSString* hex = _space.themeColors.firstObject;
  if (hex.length >= 7) {
    unsigned v = 0;
    [[NSScanner scannerWithString:[hex substringFromIndex:1]] scanHexInt:&v];
    return [NSColor colorWithSRGBRed:((v >> 16) & 255) / 255.0 green:((v >> 8) & 255) / 255.0 blue:(v & 255) / 255.0 alpha:1];
  }
  return [NSColor colorWithSRGBRed:0x60 / 255.0 green:0x4f / 255.0 blue:0xd6 / 255.0 alpha:1];
}

// mode: "visible", "full", "portrait" or "area" (rect in page points, top-left origin).
- (void)capture:(NSString*)mode rect:(NSRect)rect done:(void (^)(NSData* png))done {
  ArcItem* page = _shown;
  if (!page || page.noteID || page.easelID || !page.browserId) { if (done) done(nil); return; }
  NSSize viewSize = [self webViewForItem:page].bounds.size;
  NSColor* bg = [self captureBackgroundColor];
  if ([mode isEqualToString:@"full"]) {
    __weak MainWindowController* weakSelf = self;
    [self devtools:page method:@"Page.getLayoutMetrics" params:nil done:^(NSDictionary* m) {
      NSDictionary* size = m[@"cssContentSize"] ?: m[@"contentSize"];
      double w = [size[@"width"] doubleValue], h = MIN([size[@"height"] doubleValue], 16384.0);
      if (!weakSelf || w <= 0 || h <= 0) { if (done) done(nil); return; }
      [weakSelf devtools:page method:@"Page.captureScreenshot"
                  params:@{@"format" : @"png", @"captureBeyondViewport" : @YES,
                           @"clip" : @{@"x" : @0, @"y" : @0, @"width" : @(w), @"height" : @(h), @"scale" : @1}}
                    done:^(NSDictionary* r) { if (done) done(PNGFrom(r)); }];
    }];
    return;
  }
  [self devtools:page method:@"Page.captureScreenshot" params:@{@"format" : @"png"} done:^(NSDictionary* r) {
    NSData* png = PNGFrom(r);
    if ([mode isEqualToString:@"area"]) png = CropPNG(png, rect, viewSize);
    else if ([mode isEqualToString:@"portrait"]) png = PortraitPNG(png, bg);
    if (done) done(png);
  }];
}

- (NSString*)captureDirectory {
  if (_captureDirectory) return _captureDirectory;
  return [NSSearchPathForDirectoriesInDomains(NSDownloadsDirectory, NSUserDomainMask, YES).firstObject ?: NSHomeDirectory()
      stringByAppendingPathComponent:@""];
}

// Copies the capture, saves it as a PNG, and offers Add to Easel (Arc's capture actions).
- (NSString*)deliverCapture:(NSData*)png {
  if (!png) { NSBeep(); return nil; }
  _lastCapture = png;
  _lastCaptureLink = [self itemCurrentURL:_shown];
  NSPasteboard* pb = _captureDirectory ? SelfTestPasteboard()
                                       : NSPasteboard.generalPasteboard;
  [pb clearContents];
  [pb setData:png forType:NSPasteboardTypePNG];
  NSDateFormatter* f = [NSDateFormatter new];
  f.dateFormat = @"yyyy-MM-dd 'at' HH.mm.ss";
  NSString* dir = self.captureDirectory;
  NSString* base = [NSString stringWithFormat:@"NotArc Capture %@", [f stringFromDate:NSDate.date]];
  NSString* path = [dir stringByAppendingPathComponent:[base stringByAppendingPathExtension:@"png"]];
  for (int n = 2; [NSFileManager.defaultManager fileExistsAtPath:path]; n++)
    path = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@ %d.png", base, n]];
  if (![png writeToFile:path atomically:YES]) path = nil;
  PlaySoundEffect(NotArcSoundCapture);  // Arc played a shutter sound on capture
  [self showCaptureCard:png path:path];
  return path;
}

// Arc's capture result: a card at the page's bottom-right with the picture and its actions (Copy, Save / Show in
// Finder, Add to Easel); it goes away on its own after a few seconds.
- (void)showCaptureCard:(NSData*)png path:(NSString*)path {
  [_captureCard removeFromSuperview];
  NSImage* img = [[NSImage alloc] initWithData:png];
  if (!img) return;
  const CGFloat W = 260, pad = 10;
  NSSize s = img.size;
  CGFloat ih = round(MIN(150, s.width > 0 ? (W - 2 * pad) * s.height / s.width : 120));
  CGFloat H = pad + ih + 8 + 28 + pad;
  NSView* card = [[CommandCardView alloc] initWithFrame:NSMakeRect(0, 0, W, H)];
  card.wantsLayer = YES;
  card.identifier = @"captureCard";
  card.shadow = [NSShadow new];
  card.layer.shadowColor = NSColor.blackColor.CGColor;
  card.layer.shadowOpacity = 0.3;
  card.layer.shadowRadius = 14;
  card.layer.shadowOffset = CGSizeMake(0, -4);
  NSImageView* iv = [NSImageView imageViewWithImage:img];
  iv.frame = NSMakeRect(pad, pad + 28 + 8, W - 2 * pad, ih);
  iv.imageScaling = NSImageScaleProportionallyUpOrDown;
  iv.wantsLayer = YES;
  iv.layer.cornerRadius = 6;
  iv.layer.masksToBounds = YES;
  iv.layer.backgroundColor = [NSColor colorWithWhite:0.5 alpha:0.12].CGColor;
  [card addSubview:iv];
  NSArray* acts = @[ @[ @"Copy", @"doc.on.doc", @"copyLastCapture:" ],
                     @[ path ? @"Show" : @"Save", path ? @"folder" : @"square.and.arrow.down", @"revealLastCapture:" ],
                     @[ @"Easel", @"scribble.variable", @"addLastCaptureToEasel:" ] ];
  CGFloat bw = (W - 2 * pad - 2 * 6) / 3, x = pad;
  for (NSArray* a in acts) {
    NSButton* b = [NSButton buttonWithTitle:a[0] image:[NSImage imageWithSystemSymbolName:a[1] accessibilityDescription:a[0]]
                                     target:self action:NSSelectorFromString(a[2])];
    b.bordered = NO;
    b.imagePosition = NSImageLeading;
    b.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    b.wantsLayer = YES;
    b.layer.cornerRadius = 7;
    b.layer.backgroundColor = [NSColor colorWithWhite:0.5 alpha:0.16].CGColor;
    b.frame = NSMakeRect(x, pad, bw, 28);
    b.identifier = @"captureAction";
    [card addSubview:b];
    x += bw + 6;
  }
  NSRect c = _content.frame;
  card.frame = NSMakeRect(NSMaxX(c) - W - 14, NSMinY(c) + 14, W, H);
  [_content.superview addSubview:card positioned:NSWindowAbove relativeTo:nil];
  _captureCard = card;
  _lastCapturePath = path;
  __weak NSView* weakCard = card;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    NSView* cv = weakCard;
    if (!cv.superview) return;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
      ctx.duration = 0.25;
      cv.animator.alphaValue = 0;
    } completionHandler:^{ [cv removeFromSuperview]; }];
  });
}
- (IBAction)copyLastCapture:(id)sender {
  if (!_lastCapture) return;
  NSPasteboard* pb = _captureDirectory ? SelfTestPasteboard()
                                       : NSPasteboard.generalPasteboard;
  [pb clearContents];
  [pb setData:_lastCapture forType:NSPasteboardTypePNG];
}
- (IBAction)revealLastCapture:(id)sender {
  if (_lastCapturePath && !_captureDirectory)
    [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[ [NSURL fileURLWithPath:_lastCapturePath] ]];
}
- (NSString*)captureCardState {  // tests (V46)
  NSUInteger acts = 0;
  for (NSView* v in _captureCard.subviews) acts += [v.identifier isEqual:@"captureAction"];
  NSRect c = _content.frame;
  BOOL corner = _captureCard && fabs(NSMaxX(_captureCard.frame) - (NSMaxX(c) - 14)) <= 1 && fabs(NSMinY(_captureCard.frame) - (NSMinY(c) + 14)) <= 1;
  return [NSString stringWithFormat:@"card=%d actions=%lu corner=%d", _captureCard.superview != nil, (unsigned long)acts, corner];
}

- (IBAction)addLastCaptureToEasel:(id)sender {
  if (!_lastCapture) return;
  ArcItem* easel = [self recentEasel];
  if (easel) [self showItem:easel]; else [self createEaselWithID:nil];
  [_easelView addImagePNG:_lastCapture link:_lastCaptureLink];
}

- (void)captureMode:(NSString*)mode {
  __weak MainWindowController* weakSelf = self;
  [self capture:mode rect:NSZeroRect done:^(NSData* png) { [weakSelf deliverCapture:png]; }];
}
- (IBAction)captureVisiblePage:(id)sender { [self captureMode:@"visible"]; }
- (IBAction)captureFullPage:(id)sender { [self captureMode:@"full"]; }
- (IBAction)capturePortrait:(id)sender { [self captureMode:@"portrait"]; }

// Capture Area: drag a rectangle over the page; Esc or a click without dragging cancels.
- (IBAction)captureArea:(id)sender {
  NSView* web = [self webViewForItem:_shown];
  if (!web || _shown.noteID || _shown.easelID) { NSBeep(); return; }
  [_captureOverlay removeFromSuperview];
  CaptureAreaView* o = [[CaptureAreaView alloc] initWithFrame:_content.frame];
  __weak MainWindowController* weakSelf = self;
  __weak CaptureAreaView* weakO = o;
  o.finished = ^(NSRect r) {
    MainWindowController* me = weakSelf;
    [weakO removeFromSuperview];
    if (!me || NSIsEmptyRect(r)) return;
    // Let the overlay leave the screen before capturing; the page renders itself, so it never shows anyway.
    [me capture:@"area" rect:r done:^(NSData* png) { [weakSelf deliverCapture:png]; }];
  };
  [_content.superview addSubview:o positioned:NSWindowAbove relativeTo:nil];
  _captureOverlay = o;
  [self.window makeFirstResponder:o];
}

- (IBAction)captureToEasel:(id)sender {
  ArcItem* page = _shown;
  if (!page || page.noteID || page.easelID) { NSBeep(); return; }
  NSString* link = [self itemCurrentURL:page];
  __weak MainWindowController* weakSelf = self;
  [self capturePage:page done:^(NSData* png) {
    MainWindowController* me = weakSelf;
    if (!me || !png) { NSBeep(); return; }
    ArcItem* easel = [me recentEasel];
    if (easel) [me showItem:easel]; else easel = [me createEaselWithID:nil];
    [me->_easelView addImagePNG:png link:link];
    if (!me.selfTestProfiles) [me showToast:@"Captured to Easel" action:nil selector:nil];
  }];
}
- (EaselObject*)addPNGToRecentEasel:(NSData*)png link:(NSString*)link {
  if (!png) { NSBeep(); return nil; }
  ArcItem* easel = [self recentEasel];
  if (easel) [self showItem:easel]; else [self createEaselWithID:nil];
  EaselObject* o = [_easelView addImagePNG:png link:link];
  if (o && !self.selfTestProfiles) [self showToast:@"Captured to Easel" action:nil selector:nil];
  return o;
}
- (BOOL)canCaptureShownPage { return _shown && !_shown.noteID && !_shown.easelID && _shown.browserId && [self webViewForItem:_shown]; }

// Drag a rectangle over the page (the Capture Area overlay), then do something with it.
- (void)pickAreaThen:(void (^)(NSRect r))then {
  if (![self canCaptureShownPage]) { NSBeep(); return; }
  [_captureOverlay removeFromSuperview];
  CaptureAreaView* o = [[CaptureAreaView alloc] initWithFrame:_content.frame];
  __weak CaptureAreaView* weakO = o;
  void (^next)(NSRect) = [then copy];
  o.finished = ^(NSRect r) {
    [weakO removeFromSuperview];
    if (!NSIsEmptyRect(r)) next(r);
  };
  [_content.superview addSubview:o positioned:NSWindowAbove relativeTo:nil];
  _captureOverlay = o;
  [self.window makeFirstResponder:o];
}
// File > Capture Area to Easel / Capture Full Page to Easel: the Capture (#48) pictures, straight into an easel.
- (IBAction)captureAreaToEasel:(id)sender {
  __weak MainWindowController* weakSelf = self;
  [self pickAreaThen:^(NSRect r) { [weakSelf captureToEaselMode:@"area" rect:r done:nil]; }];
}
- (IBAction)captureFullPageToEasel:(id)sender { [self captureToEaselMode:@"full" rect:NSZeroRect done:nil]; }
- (void)captureToEaselMode:(NSString*)mode rect:(NSRect)r done:(void (^)(EaselObject*))done {
  if (![self canCaptureShownPage]) { NSBeep(); if (done) done(nil); return; }
  NSString* link = [self itemCurrentURL:_shown];
  __weak MainWindowController* weakSelf = self;
  [self capture:mode rect:r done:^(NSData* png) {
    EaselObject* o = [weakSelf addPNGToRecentEasel:png link:link];
    if (done) done(o);
  }];
}
// File > Add Live Clip to Easel: drag over part of a page; the clip keeps the address and region and refreshes later.
- (IBAction)liveClipToEasel:(id)sender {
  __weak MainWindowController* weakSelf = self;
  [self pickAreaThen:^(NSRect r) { [weakSelf liveClipArea:r done:nil]; }];
}
- (void)liveClipArea:(NSRect)r done:(void (^)(EaselObject*))done {
  ArcItem* page = _shown;
  NSString* link = [self itemCurrentURL:page];
  NSView* web = [self webViewForItem:page];
  if (![self canCaptureShownPage] || !link.length || !web) { NSBeep(); if (done) done(nil); return; }
  NSSize viewport = web.bounds.size;
  NSRect region = NSIntersectionRect(r, NSMakeRect(0, 0, viewport.width, viewport.height));
  __weak MainWindowController* weakSelf = self;
  [self capture:@"area" rect:region done:^(NSData* png) {
    MainWindowController* me = weakSelf;
    if (!me || !png) { NSBeep(); if (done) done(nil); return; }
    // Where the page was scrolled to, so a refresh shows the same part of it.
    [me devtools:page method:@"Page.getLayoutMetrics" params:nil done:^(NSDictionary* m) {
      MainWindowController* me2 = weakSelf;
      if (!me2) { if (done) done(nil); return; }
      NSDictionary* vv = m[@"cssVisualViewport"] ?: m[@"visualViewport"];
      NSPoint scroll = NSMakePoint(MAX(0, [vv[@"pageX"] doubleValue]), MAX(0, [vv[@"pageY"] doubleValue]));
      ArcItem* easel = [me2 recentEasel];
      if (easel) [me2 showItem:easel]; else [me2 createEaselWithID:nil];
      EaselObject* o = [me2->_easelView addClipPNG:png link:link region:region viewport:viewport scroll:scroll];
      if (!o) NSBeep();
      else if (!me2.selfTestProfiles) [me2 showToast:@"Live clip added to Easel" action:nil selector:nil];
      if (done) done(o);
    }];
  }];
}

// Tests.
- (EaselView*)easelView { return _easelScroll.hidden ? nil : _easelView; }
- (void)captureShownPageToEasel:(void (^)(BOOL))done {
  ArcItem* page = _shown;
  NSString* link = [self itemCurrentURL:page];
  [self capturePage:page done:^(NSData* png) {
    ArcItem* easel = [self recentEasel];
    if (easel) [self showItem:easel]; else [self createEaselWithID:nil];
    BOOL ok = [self->_easelView addImagePNG:png link:link] != nil;
    if (done) done(ok);
  }];
}

// MARK: Notes (Arc: NoteDocument). Rich text in the page card (or a split pane), saved as RTF next to the sidebar file.
- (NSString*)notesDirectory {
  NSString* support = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject
      stringByAppendingPathComponent:@"NotArc"];
  return [support stringByAppendingPathComponent:self.selfTestProfiles ? @"SelfTestNotes" : @"Notes"];
}
- (NSString*)notePathFor:(ArcItem*)note { return [[self notesDirectory] stringByAppendingPathComponent:[note.noteID stringByAppendingString:@".rtf"]]; }
- (NSAttributedString*)loadNote:(ArcItem*)note { return NoteLoadRTF([self notePathFor:note]); }
- (void)saveNoteNow {
  for (NoteEditorView* e in _noteEditors.allValues) [e save];
}
// The editor of the focused pane when it's a note.
- (NoteEditorView*)focusedNoteEditor { return _shown.noteID ? _noteEditors[_shown.itemID] : nil; }
- (NoteEditorView*)noteEditorForItem:(ArcItem*)note {
  NoteEditorView* e = note.itemID ? _noteEditors[note.itemID] : nil;
  return e.superview && !e.hidden ? e : nil;
}
// Every note among the visible panes gets its own editor in its pane's frame; notes that left the screen are saved.
- (void)layoutNoteEditorsForPanes:(NSArray<ArcItem*>*)panes frames:(NSArray<NSValue*>*)frames {
  if (!_noteEditors) _noteEditors = [NSMutableDictionary dictionary];
  NoteEditorView* focusedBefore = [self focusedNoteEditor];
  NSMutableSet<NSString*>* onScreen = [NSMutableSet set];
  for (NSUInteger i = 0; i < panes.count && i < frames.count; ++i) {
    ArcItem* note = panes[i];
    if (!note.noteID || !note.itemID) continue;
    NoteEditorView* e = _noteEditors[note.itemID];
    if (!e) {
      e = [[NoteEditorView alloc] initWithFrame:frames[i].rectValue];
      e.delegate = self;
      e.item = note;
      e.path = [self notePathFor:note];
      [e load];
      _noteEditors[note.itemID] = e;
    }
    e.frame = frames[i].rectValue;
    e.autoresizingMask = panes.count == 1 ? (NSViewWidthSizable | NSViewHeightSizable) : NSViewNotSizable;
    e.hidden = NO;
    [_content addSubview:e positioned:NSWindowAbove relativeTo:nil];
    [onScreen addObject:note.itemID];
  }
  for (NSString* key in _noteEditors.allKeys) {
    if ([onScreen containsObject:key]) continue;
    NoteEditorView* e = _noteEditors[key];
    [e save];
    [e removeFromSuperview];
    [_noteEditors removeObjectForKey:key];
  }
  NoteEditorView* focused = [self focusedNoteEditor];
  if (focused && focused != focusedBefore && !self.selfTestProfiles) [self.window makeFirstResponder:focused.textView];
}
- (void)noteEditorDidChange:(NoteEditorView*)editor {
  ArcItem* note = editor.item;
  // The first line is the note's title in the sidebar, as in Arc.
  NSString* t = editor.title;
  if (![t isEqualToString:note.liveTitle] && !(t == nil && note.liveTitle == nil)) {
    note.liveTitle = t;
    ArcItem* parent = [self parentOfItem:note];
    [_outline reloadItem:parent.isSplit ? parent : note];
    [self scheduleSave];
  }
}
// Clicking into a note pane of a split focuses that pane, like clicking into a page.
- (void)noteEditorDidFocus:(NoteEditorView*)editor {
  ArcItem* item = editor.item;
  if (!item || item == _shown || ![_splitItems containsObject:item]) return;
  _shown.lastActiveAt = [NSDate date];
  _shown = item;
  item.lastActiveAt = [NSDate date];
  [self syncSplitState];
  [self selectSidebarRowFor:item];
  [self updateToolbarAddress];
}
- (void)noteEditor:(NoteEditorView*)editor openLink:(NSString*)url { [self openInNewTab:url]; }

- (ArcItem*)makeNoteItemWithID:(NSString*)noteID {
  ArcItem* n = [ArcItem new];
  n.itemID = NSUUID.UUID.UUIDString;
  n.noteID = noteID ?: NSUUID.UUID.UUIDString;
  n.url = [@"notarc://note/" stringByAppendingString:n.noteID];
  n.children = [NSMutableArray array];
  n.lastActiveAt = [NSDate date];
  if (noteID) {  // reopened from the archive: title from its first line
    NSString* s = [self loadNote:n].string;
    NSString* first = [[s componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] firstObject];
    if (first.length) n.liveTitle = first;
  }
  return n;
}
- (ArcItem*)createNoteWithID:(NSString*)noteID {
  if (!_space) return nil;
  ArcItem* n = [self makeNoteItemWithID:noteID];
  [_space.unpinned.children insertObject:n atIndex:0];  // Arc puts new notes at the top of Today
  [_outline reloadItem:_space.unpinned reloadChildren:YES];
  [self scheduleSave];
  [self showItem:n];
  return n;
}
- (IBAction)newNote:(id)sender { [self createNoteWithID:nil]; }
// Arc: newNoteInSplitView. A new note opens as a pane beside the focused page (or note).
- (IBAction)newNoteInSplitView:(id)sender {
  if (!_space) return;
  if (!_shown) { [self createNoteWithID:nil]; return; }
  ArcItem* n = [self makeNoteItemWithID:nil];
  if (![self placeInSplit:n horizontal:NO before:NO]) [self createNoteWithID:nil];
}

// Markdown export (File > Export Note as Markdown..., Copy Note as Markdown).
// The note to export: the focused pane if it's a note, else a note beside it in the split.
- (ArcItem*)noteForExport {
  if (_shown.noteID) return _shown;
  for (ArcItem* pane in [self visiblePanes])
    if (pane.noteID) return pane;
  return nil;
}
- (NSString*)markdownForNote:(ArcItem*)note {
  NoteEditorView* e = note.itemID ? _noteEditors[note.itemID] : nil;
  return e ? e.markdown : NoteMarkdown([self loadNote:note]);
}
- (BOOL)exportNote:(ArcItem*)note toPath:(NSString*)path {
  NSString* md = note ? [self markdownForNote:note] : nil;
  return md && [md writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}
- (IBAction)exportNoteAsMarkdown:(id)sender {
  ArcItem* note = [self noteForExport];
  if (!note) { NSBeep(); return; }
  NSSavePanel* panel = [NSSavePanel savePanel];
  UTType* md = [UTType typeWithFilenameExtension:@"md"];
  if (md) panel.allowedContentTypes = @[ md ];
  NSString* name = [[note.displayTitle ?: @"Note" componentsSeparatedByCharactersInSet:
                        [NSCharacterSet characterSetWithCharactersInString:@"/:\\"]] componentsJoinedByString:@"-"];
  panel.nameFieldStringValue = [(name.length ? name : @"Note") stringByAppendingPathExtension:@"md"];
  [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
    if (r == NSModalResponseOK && ![self exportNote:note toPath:panel.URL.path]) NSBeep();
  }];
}
// Help > Export Notes (Arc: every note into an "Arc-Notes-Export-…" folder): each saved note, open or archived, as a
// Markdown file named by its first line, in a "NotArc-Notes-Export-<date>" folder inside the chosen one. Returns the
// new folder (nil when there's nothing to export or it can't be written).
- (NSString*)exportAllNotesInto:(NSString*)parent {
  [self saveNoteNow];
  NSFileManager* fm = NSFileManager.defaultManager;
  NSArray* files = [[fm contentsOfDirectoryAtPath:[self notesDirectory] error:nil]
      filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"self ENDSWITH '.rtf'"]];
  if (!files.count || !parent.length) return nil;
  NSDateFormatter* f = [NSDateFormatter new];
  f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
  f.dateFormat = @"yyyy-MM-dd-HHmmss";
  NSString* dir = [parent stringByAppendingPathComponent:[@"NotArc-Notes-Export-" stringByAppendingString:[f stringFromDate:NSDate.date]]];
  if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]) return nil;
  NSMutableSet* used = [NSMutableSet set];
  NSCharacterSet* bad = [NSCharacterSet characterSetWithCharactersInString:@"/:\\"];
  for (NSString* file in [files sortedArrayUsingSelector:@selector(compare:)]) {
    NSAttributedString* text = NoteLoadRTF([[self notesDirectory] stringByAppendingPathComponent:file]);
    NSString* md = NoteMarkdown(text) ?: @"";
    NSString* first = [[text.string componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] firstObject];
    NSString* name = [[[first ?: @"" componentsSeparatedByCharactersInSet:bad] componentsJoinedByString:@"-"]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (!name.length) name = @"Untitled Note";
    if (name.length > 80) name = [name substringToIndex:80];
    NSString* unique = name;
    for (int n = 2; [used containsObject:unique.lowercaseString]; ++n) unique = [NSString stringWithFormat:@"%@ %d", name, n];
    [used addObject:unique.lowercaseString];
    [md writeToFile:[dir stringByAppendingPathComponent:[unique stringByAppendingPathExtension:@"md"]] atomically:YES
           encoding:NSUTF8StringEncoding error:nil];
  }
  return dir;
}
- (IBAction)exportAllNotes:(id)sender {
  NSOpenPanel* panel = [NSOpenPanel openPanel];
  panel.canChooseDirectories = YES;
  panel.canChooseFiles = NO;
  panel.canCreateDirectories = YES;
  panel.prompt = @"Export";
  panel.message = @"Choose where to save your notes as Markdown files.";
  [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
    if (r != NSModalResponseOK) return;
    NSString* dir = [self exportAllNotesInto:panel.URL.path];
    if (dir) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[ [NSURL fileURLWithPath:dir] ]];
    else NSBeep();
  }];
}
- (IBAction)copyNoteAsMarkdown:(id)sender {
  ArcItem* note = [self noteForExport];
  if (!note) { NSBeep(); return; }
  NSString* md = [self markdownForNote:note];
  NSPasteboard* pb = [self copyPasteboard];
  [pb clearContents];
  [pb setString:md forType:NSPasteboardTypeString];
  [pb setString:md forType:@"net.daringfireball.markdown"];
}

// Tests.
- (void)typeInNote:(NSString*)text {
  NSTextView* tv = [self focusedNoteEditor].textView;
  if (!tv) return;
  [tv setSelectedRange:NSMakeRange(tv.string.length, 0)];
  [tv insertText:text replacementRange:tv.selectedRange];
}
- (NSString*)noteEditorText { return [self focusedNoteEditor].textView.string; }
- (NSString*)savedNoteText:(ArcItem*)note { [self saveNoteNow]; return [self loadNote:note].string; }
- (NSAttributedString*)savedNote:(ArcItem*)note { [self saveNoteNow]; return [self loadNote:note]; }
- (BOOL)noteRangeIsBold:(ArcItem*)note range:(NSRange)r {  // tests: reads the saved file
  NSAttributedString* a = [self loadNote:note];
  if (NSMaxRange(r) > a.length) return NO;
  NSFont* f = [a attribute:NSFontAttributeName atIndex:r.location effectiveRange:nil];
  return (f.fontDescriptor.symbolicTraits & NSFontDescriptorTraitBold) != 0;
}
- (void)makeNoteRangeBold:(NSRange)r {  // tests: what Format > Bold does to a selection
  NSTextView* tv = [self focusedNoteEditor].textView;
  if (NSMaxRange(r) > tv.textStorage.length) return;
  NSFont* f = [tv.textStorage attribute:NSFontAttributeName atIndex:r.location effectiveRange:nil] ?: [NSFont systemFontOfSize:15];
  NSFont* b = [[NSFontManager sharedFontManager] convertFont:f toHaveTrait:NSBoldFontMask];
  [tv shouldChangeTextInRange:r replacementString:nil];
  [tv.textStorage addAttribute:NSFontAttributeName value:b range:r];
  [tv didChangeText];
}

- (NSArray<NSValue*>*)paneFrames {
  NSMutableArray* out = [NSMutableArray array];
  for (ArcItem* pane in [self visiblePanes]) {
    auto it = _browsers.find(pane.browserId);
    if (it == _browsers.end()) continue;
    [out addObject:[NSValue valueWithRect:[self pageViewForBrowser:it->second].frame]];
  }
  return out;
}

- (void)windowDidResize:(NSNotification*)note {
  [self positionWindowButtons];
  // The white backing under the card must keep the card's frame, or it sticks out above or beside the page as a white
  // bar (it used to keep its old size until the sidebar or toolbar was toggled).
  if (_cardEdge && !NSEqualRects(_cardEdge.frame, _content.frame)) _cardEdge.frame = _content.frame;
  if (_loadingBarView.superview) [self updateLoadingGlow];
  if (_splitItems.count > 1) [self layoutPanes];
  [_statusBubble hideNow];
  if (_toastWindow) {  // the toast stays centred on the card
    NSRect c = [self.window convertRectToScreen:[_content convertRect:_content.bounds toView:nil]];
    NSRect t = _toastWindow.frame;
    [_toastWindow setFrameOrigin:NSMakePoint(round(NSMidX(c) - t.size.width / 2), NSMinY(c) + 20)];
  }
}

// Wraps the tab in a split item at its place in the sidebar (Favorites can't hold splits).
- (ArcItem*)ensureSplitGroupFor:(ArcItem*)item {
  ArcItem* parent = [self parentOfItem:item];
  if (parent.isSplit) return parent;
  if (!parent || parent == _space.favorites) return nil;
  ArcItem* group = [ArcItem new];
  group.itemID = NSUUID.UUID.UUIDString;
  group.isSplit = YES;
  group.children = [NSMutableArray arrayWithObject:item];
  parent.children[[parent.children indexOfObject:item]] = group;
  return group;
}

// Takes a tab out of its split. keep: put it back in the sidebar right after the split (Arc's
// "Separate from Split View"); otherwise the caller removes it. A split left with one tab dissolves.
- (void)detachFromSplit:(ArcItem*)item keep:(BOOL)keep {
  ArcItem* group = [self parentOfItem:item];
  if (!group.isSplit) return;
  ArcItem* holder = [self parentOfItem:group];
  NSUInteger at = [holder.children indexOfObject:group];
  [group.children removeObject:item];
  group.splitFractions = nil;
  if (keep && holder) [holder.children insertObject:item atIndex:at + 1];
  if (group.children.count < 2 && holder) {
    if (group.children.count == 1) holder.children[at] = group.children.firstObject;
    else [holder.children removeObjectAtIndex:at];
  }
  [_outline reloadData];
  for (ArcItem* section in [self sectionsOfSpace:_space]) [_outline expandItem:section];
  [self syncSplitState];
  [self scheduleSave];
}

- (void)paneFocused:(int)browserId {
  ArcItem* item = [self itemForBrowser:browserId];
  if (!item || item == _shown || ![_splitItems containsObject:item]) return;
  _shown.lastActiveAt = [NSDate date];
  _shown = item;
  item.lastActiveAt = [NSDate date];
  [self syncSplitState];
  [self selectSidebarRowFor:item];
}

- (void)beginSplit:(BOOL)horizontal {
  if (!_shown || _splitItems.count >= 4) {
    NSBeep();
    return;
  }
  _commandOpensLittle = NO;
  _splitBefore = NO;
  _pendingSplitHorizontal = horizontal;
  _commandOpensSplit = YES;
  [self showCommandBarForNewTab:YES];
}

- (IBAction)addVerticalSplit:(id)sender { [self beginSplit:NO]; }
- (IBAction)addHorizontalSplit:(id)sender { [self beginSplit:YES]; }

// The new pane is a normal Today tab placed next to the focused pane, like Arc.
- (void)openInSplit:(NSString*)input horizontal:(BOOL)horizontal {
  [self openInSplit:input horizontal:horizontal before:NO];
}

// The new pane is a normal Today tab placed beside the focused pane (after it for right/bottom, before it
// for left/top). The direction sets the layout of the whole split.
- (void)openInSplit:(NSString*)input horizontal:(BOOL)horizontal before:(BOOL)before {
  if ([input hasPrefix:@"notarc://note/"]) {  // a note: the existing one moves into the split, else it's reopened
    NSString* nid = [input substringFromIndex:@"notarc://note/".length];
    if (!nid.length || [nid rangeOfString:@"/"].location != NSNotFound) return;
    ArcItem* note = [self tabWithURLPrefix:input];
    [self placeInSplit:note ?: [self makeNoteItemWithID:nid] horizontal:horizontal before:before];
    return;
  }
  NSString* url = ResolveCommandBarInput(input);
  if (!url || !_space || !_shown) return;
  ArcItem* tab = [ArcItem new];
  tab.itemID = NSUUID.UUID.UUIDString;
  tab.url = url;
  tab.children = [NSMutableArray array];
  [self placeInSplit:tab horizontal:horizontal before:before];
}

// Puts a pane beside the focused one: a new tab or note, or an existing item that moves out of its old place.
- (BOOL)placeInSplit:(ArcItem*)item horizontal:(BOOL)horizontal before:(BOOL)before {
  if (!item || !_space || !_shown || item == _shown) return NO;
  [self syncSplitState];
  if ([_splitItems containsObject:item]) {
    [self showItem:item];
    return YES;
  }
  if (_splitItems.count >= 4) return NO;
  ArcItem* group = [self ensureSplitGroupFor:_shown];
  if (!group) {
    NSBeep();
    return NO;
  }
  ArcItem* old = [self parentOfItem:item];
  if (old.isSplit) [self detachFromSplit:item keep:NO];
  else if (old) [old.children removeObject:item];
  group.splitHorizontal = horizontal;
  group.splitFractions = nil;
  NSUInteger at = [group.children indexOfObject:_shown] + (before ? 0 : 1);
  [group.children insertObject:item atIndex:at];
  [_outline reloadData];
  for (ArcItem* section in [self sectionsOfSpace:_space]) [_outline expandItem:section];
  [self scheduleSave];
  [self showItem:item];
  return YES;
}

- (NSUInteger)indexOfShownInSplit { return [_splitItems indexOfObject:_shown]; }

// Drag to split (#37): a tab dragged from the sidebar onto the page joins the shown page in a split, on the side it was
// dropped (0 right, 1 left, 2 bottom, 3 top). The tab moves into the split (Arc combines them); a Favorite stays a
// Favorite and its page opens in the new pane instead.
// The drop pane's half of the full card (window coordinates), with Arc's 10 pt gap between the halves.
- (NSRect)pageDropPaneRectForSide:(NSInteger)side {
  NSRect f = _pageCardFullFrame;
  const CGFloat gap = 10;
  CGFloat hw = floor((NSWidth(f) - gap) / 2), hh = floor((NSHeight(f) - gap) / 2);
  switch (side) {
    case 0: return NSMakeRect(NSMaxX(f) - hw, NSMinY(f), hw, NSHeight(f));
    case 1: return NSMakeRect(NSMinX(f), NSMinY(f), hw, NSHeight(f));
    case 2: return NSMakeRect(NSMinX(f), NSMinY(f), NSWidth(f), hh);
    default: return NSMakeRect(NSMinX(f), NSMaxY(f) - hh, NSWidth(f), hh);
  }
}
- (void)setPageDropSide:(NSInteger)side item:(ArcItem*)item {
  NSInteger want = side >= 0 ? side + 1 : 0;
  if (want == _pageDropSide) return;
  _pageDropSide = want;
  if (want && !_pageDropPane) {
    _pageDropPane = [[PageDropPaneView alloc] initWithFrame:NSZeroRect];
    _pageDropPane.owner = self;
  }
  if (want) {
    _pageDropPane.icon.image = [self iconImageForItem:item];
    _pageDropPane.title.stringValue = item.displayTitle ?: @"";
    if (_pageDropPane.superview != _content.superview)
      [_content.superview addSubview:_pageDropPane positioned:NSWindowAbove relativeTo:_content];
  } else {
    [_pageDropPane removeFromSuperview];
  }
  [self layoutContentArea];
  [_pageDropPane layoutSubtreeIfNeeded];
}
- (NSDragOperation)pageDragMoved:(id<NSDraggingInfo>)info {
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(pageDragLeftNow) object:nil];
  if (![self canDropOnPage:info]) {
    [self setPageDropSide:-1 item:nil];
    return NSDragOperationNone;
  }
  NSRect f = _pageDropSide ? _pageCardFullFrame : _content.frame;
  NSPoint p = info.draggingLocation;
  [self setPageDropSide:PageDropSide(NSMakePoint(p.x - NSMinX(f), p.y - NSMinY(f)), f.size) item:[self draggedItem:info]];
  return NSDragOperationMove;
}
// Leaving the card for the pane (or back) isn't leaving: wait a moment before the card grows back.
- (void)pageDragLeft {
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(pageDragLeftNow) object:nil];
  [self performSelector:@selector(pageDragLeftNow) withObject:nil afterDelay:0.08
                inModes:@[ NSRunLoopCommonModes, NSEventTrackingRunLoopMode ]];
}
- (void)pageDragLeftNow { [self setPageDropSide:-1 item:nil]; }
- (BOOL)pageDragDropped:(id<NSDraggingInfo>)info {
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(pageDragLeftNow) object:nil];
  NSInteger side = _pageDropSide - 1;
  if (side < 0) {
    NSRect f = _content.frame;
    NSPoint p = info.draggingLocation;
    side = PageDropSide(NSMakePoint(p.x - NSMinX(f), p.y - NSMinY(f)), f.size);
  }
  [self setPageDropSide:-1 item:nil];
  return [self dropOnPage:info side:side];
}
- (NSDictionary*)pageDropPreviewFactsForTest {
  return @{
    @"side" : @(_pageDropSide - 1),
    @"card" : [NSValue valueWithRect:_content.frame],
    @"full" : [NSValue valueWithRect:_pageCardFullFrame],
    @"pane" : [NSValue valueWithRect:_pageDropPane.superview ? _pageDropPane.frame : NSZeroRect],
    @"inner" : [NSValue valueWithRect:_pageDropPane.superview ? _pageDropPane.card.frame : NSZeroRect],
    @"title" : _pageDropPane.superview ? _pageDropPane.title.stringValue : @"",
    @"icon" : @(_pageDropPane.icon.image != nil),
    @"outline" : @(_pageDropPane.layer.borderWidth == 1)
  };
}
- (NSView*)pageDropViewForTest { return _content; }
- (void)pageDragLeftForTest { [self pageDragLeftNow]; }
- (NSView*)pageDropPaneForTest { return _pageDropPane; }

- (BOOL)canDropOnPage:(id<NSDraggingInfo>)info {
  ArcItem* item = [self draggedItem:info];
  return item && _shown && item != _shown && item.url.length && !item.isFolder && !item.isSplit && !_shown.noteID &&
         !_shown.easelID && ![_splitItems containsObject:item] && _splitItems.count < 4;
}
- (BOOL)dropOnPage:(id<NSDraggingInfo>)info side:(NSInteger)side {
  if (![self canDropOnPage:info]) return NO;
  return [self splitShownWithItem:[self draggedItem:info] side:side];
}
- (BOOL)splitShownWithItem:(ArcItem*)item side:(NSInteger)side {
  if (!item || !_shown || item == _shown || !item.url.length || item.isFolder || item.isSplit) return NO;
  [self syncSplitState];
  if ([_splitItems containsObject:item] || _splitItems.count >= 4) return NO;
  BOOL horizontal = side >= 2, before = side == 1 || side == 3;
  if ([self sectionContaining:item] == _space.favorites) {
    [self openInSplit:[self itemCurrentURL:item] ?: item.url horizontal:horizontal before:before];
    return YES;
  }
  ArcItem* group = [self ensureSplitGroupFor:_shown];
  if (!group) return NO;
  if ([self parentOfItem:item].isSplit) [self detachFromSplit:item keep:YES];
  BOOL removed = NO;
  for (ArcItem* section in [self sectionsOfSpace:_space]) removed = removed || RemoveItem(section, item);
  if (!removed) return NO;
  group.splitHorizontal = horizontal;
  group.splitFractions = nil;
  NSUInteger at = [group.children indexOfObject:_shown] + (before ? 0 : 1);
  [group.children insertObject:item atIndex:MIN(at, group.children.count)];
  [_outline reloadData];
  for (ArcItem* section in [self sectionsOfSpace:_space]) [_outline expandItem:section];
  [self scheduleSave];
  [self showItem:item];
  return YES;
}

// Arc's split pane "Maximize": the focused pane fills the page card for a while; the split stays as it is. Toggling
// again, focusing another pane or leaving the split restores it.
- (IBAction)toggleMaximizePane:(id)sender {
  [self syncSplitState];
  _maximizedPane = _maximizedPane || _splitItems.count < 2 ? nil : _shown;
  [self layoutPanes];
}
- (ArcItem*)maximizedPane { return _maximizedPane; }  // tests
- (ArcItem*)parentOfItemForTest:(ArcItem*)item { return [self parentOfItem:item]; }
- (NSRect)frameOfPaneItem:(ArcItem*)item {  // tests: where a pane's page is, or zero if hidden
  auto it = _browsers.find(item.browserId);
  if (it == _browsers.end()) return NSZeroRect;
  NSView* v = [self pageViewForBrowser:it->second];
  return v.hidden ? NSZeroRect : v.frame;
}

- (IBAction)addLeftSplit:(id)sender {
  [self beginSplit:NO];
  _splitBefore = YES;
}
- (IBAction)addTopSplit:(id)sender {
  [self beginSplit:YES];
  _splitBefore = YES;
}
- (IBAction)flipSplitLayout:(id)sender {
  if (!_splitGroup) return;
  _splitGroup.splitHorizontal = !_splitGroup.splitHorizontal;
  [_outline reloadItem:_splitGroup];
  [self layoutPanes];
  [self scheduleSave];
}

// Arc's Close this Split Pane: "Closes the Split View page that's currently in focus". The page closes like any tab
// (a Today page goes to the Archive, a pinned one unloads and stays pinned) and the pane next to it is shown.
// Separate Page from Split View is the one that keeps the page as its own tab.
- (IBAction)closeSplitPane:(id)sender {
  if (![_splitItems containsObject:_shown]) return;
  ArcItem* page = _shown;
  NSUInteger index = [_splitItems indexOfObject:page];
  NSArray<ArcItem*>* rest = [_splitItems filteredArrayUsingPredicate:
      [NSPredicate predicateWithBlock:^BOOL(ArcItem* t, NSDictionary*) { return t != page; }]];
  ArcItem* next = rest[MIN(index, rest.count - 1)];
  [self showItem:next];  // first, so closing the page doesn't pick some other tab to show
  [self closeSidebarTab:page];
}

- (IBAction)focusNextPane:(id)sender {
  if (![_splitItems containsObject:_shown]) return;
  NSUInteger index = ([_splitItems indexOfObject:_shown] + 1) % _splitItems.count;
  [self showItem:_splitItems[index]];
  if (auto b = [self currentBrowser]) b->GetHost()->SetFocus(true);
}

// Arc: "Switch to previous Split View" (the adjacent pane, wrapping around).
- (IBAction)focusPreviousPane:(id)sender {
  if (![_splitItems containsObject:_shown]) return;
  NSUInteger n = _splitItems.count;
  NSUInteger index = ([_splitItems indexOfObject:_shown] + n - 1) % n;
  [self showItem:_splitItems[index]];
  if (auto b = [self currentBrowser]) b->GetHost()->SetFocus(true);
}

// View > Separate Page from Split View: the shown pane leaves the split and stays open as its own tab, shown.
- (IBAction)separatePageFromSplit:(id)sender {
  if (![_splitItems containsObject:_shown]) return;
  ArcItem* page = _shown;
  [self detachFromSplit:page keep:YES];
  [self showItem:page];
}

// Arc: "Share Split View" copied an arc.net link to the whole split. Arc's link service is gone, so NotArc copies
// every pane's address (one per line as text, plus a Markdown list) so the split can be shared and reopened.
// The self-test's stand-in for the clipboard: one per process, so parts running side by side (and the parity part)
// never read each other's copies (Dec 15 2026: CONTEXTMENU.copyImage read 0 when the parity part copied meanwhile).
// Looked up by name on every call, never cached: checks call releaseGlobally when done, and a released pasteboard
// object must not be used again (a cached one is the suspected cause of MAX.generalUntouched=0 on CI, Dec 15 2026).
NSPasteboard* SelfTestPasteboard(void) {
  return [NSPasteboard
      pasteboardWithName:[NSString stringWithFormat:@"io.github.donnadieu.notarc.selftest.%d", NSProcessInfo.processInfo.processIdentifier]];
}

- (NSPasteboard*)copyPasteboard {
  return self.selfTestProfiles ? SelfTestPasteboard()
                               : NSPasteboard.generalPasteboard;
}

- (NSArray<ArcItem*>*)visiblePanesForTest { return [self visiblePanes]; }

- (NSString*)splitViewShareText {
  if (![_splitItems containsObject:_shown]) return nil;
  NSMutableArray* lines = [NSMutableArray array];
  for (ArcItem* pane in _splitItems) {
    NSString* url = [self itemCurrentURL:pane];
    if (url.length) [lines addObject:url];
  }
  return lines.count ? [lines componentsJoinedByString:@"\n"] : nil;
}

- (IBAction)shareSplitView:(id)sender {
  NSString* text = [self splitViewShareText];
  if (!text) { NSBeep(); return; }
  NSMutableArray* md = [NSMutableArray array];
  for (ArcItem* pane in _splitItems) {
    NSString* url = [self itemCurrentURL:pane];
    if (!url.length) continue;
    NSString* title = [pane.displayTitle stringByReplacingOccurrencesOfString:@"]" withString:@"\\]"];
    [md addObject:[NSString stringWithFormat:@"- [%@](%@)", title, url]];
  }
  NSPasteboard* pb = [self copyPasteboard];
  [pb clearContents];
  [pb setString:text forType:NSPasteboardTypeString];
  [pb setString:[md componentsJoinedByString:@"\n"] forType:@"net.daringfireball.markdown"];
}

// Opening shared links: several addresses at once (one per line) become one split, like the one that was shared.
- (BOOL)openSplitFromText:(NSString*)text {
  NSMutableArray<NSString*>* urls = [NSMutableArray array];
  for (NSString* line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
    NSString* t = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if ([t hasPrefix:@"http://"] || [t hasPrefix:@"https://"]) [urls addObject:t];
  }
  if (urls.count < 2 || urls.count > 4) return NO;  // Arc splits hold up to four panes
  [self openInNewTab:urls.firstObject];
  for (NSUInteger i = 1; i < urls.count; ++i) [self openInSplit:urls[i] horizontal:NO];
  return YES;
}

#pragma mark Little Window

- (void)openLittleWindow:(NSString*)input {
  NSString* url = ResolveCommandBarInput(input);
  if (!url || !_space) return;
  ArcSpace* space = _space;
  CefRefPtr<CefRequestContext> context = [self contextForSpace:space];
  __weak MainWindowController* weakSelf = self;
  if (![self contextIsReady:space.profileDirectory]) {
    // The Space's profile is still starting (e.g. a link arrived at launch); try again shortly.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{
      [weakSelf openLittleWindow:url];
    });
    return;
  }
  LittleWindowController* little = [[LittleWindowController alloc] initWithURL:url
      context:context
      onMove:^(NSString* movedURL) { [weakSelf openInNewTab:movedURL]; }
      onClose:^(LittleWindowController* lw, NSString* closedURL, NSString* title, BOOL moved) {
        [weakSelf littleWindowClosed:lw url:closedURL title:title moved:moved space:space];
      }];
  NSMutableArray* names = [NSMutableArray array];
  for (ArcSpace* sp in _spaces) [names addObject:sp.title ?: @"Space"];
  little.spaceNames = names;
  little.onMoveToSpace = ^(NSString* movedURL, NSUInteger i) {
    MainWindowController* me = weakSelf;
    if (!me || i >= me->_spaces.count) return;
    if (me->_spaces[i] != me->_space) [me switchToSpace:me->_spaces[i]];
    [me openInNewTab:movedURL];
  };
  if (!_littleWindows) _littleWindows = [NSMutableArray array];
  [_littleWindows addObject:little];
  BOOL dark = [space.colorScheme isEqual:@"dark"] || (![space.colorScheme isEqual:@"light"] && IsDark(self.window.contentView));
  NSColor* tint = space.themeColors.count ? ColorFromHex(space.themeColors.firstObject) : nil;
  if (!tint) tint = dark ? ColorFromHex(@"#120C39") : [NSColor colorWithSRGBRed:0.93 green:0.92 blue:0.97 alpha:1];
  [little applySpaceTint:tint dark:dark];
  [little showWindow:nil];
}
- (NSString*)littleWindowStyle {  // tests (V38): the newest Little Window
  return [(LittleWindowController*)_littleWindows.lastObject littleStyleDescription] ?: @"none";
}

// A Little Window that's closed without being moved still lands in the Archive, like Arc.
- (void)littleWindowClosed:(LittleWindowController*)little
                       url:(NSString*)url
                     title:(NSString*)title
                     moved:(BOOL)moved
                     space:(ArcSpace*)space {
  [_littleWindows removeObject:little];
  if (moved || !url.length || [url isEqualToString:@"about:blank"]) return;
  ArchivedTab* t = [ArchivedTab new];
  t.url = url;
  t.title = title ?: url;
  t.spaceID = space.spaceID;
  t.reason = @"littleWindow";
  t.archivedAt = [NSDate date];
  [[self archive] addObject:t];
  if (self.archivePath) ArchiveStoreSave(_archive, self.archivePath);
}

- (BOOL)addImportedBookmarks:(ArcItem*)folder {
  if (!folder || !_space.pinned) return NO;
  [_space.pinned.children addObject:folder];
  [_outline reloadItem:_space.pinned reloadChildren:YES];
  [_outline expandItem:folder];
  [self scheduleSave];
  return YES;
}

- (NSUInteger)importHistoryFromFile:(NSString*)db browser:(NSString*)name {
  NSUInteger n = [self importHistoryFromFile:db browser:name kind:@"chromium"];
  return n == NSNotFound ? 0 : n;
}

- (NSUInteger)importHistoryFromFile:(NSString*)db browser:(NSString*)name kind:(NSString*)kind {
  HistoryStore* store = [self historyStore];
  if (!store || !db.length) return NSNotFound;
  NSError* error = nil;
  // Chromium-family browsers keep history in the same database format as Arc; Firefox and Safari have their own.
  NSArray* visits = [kind isEqualToString:@"firefox"] ? FirefoxReadHistory(db, name, 20000, &error)
                    : [kind isEqualToString:@"safari"] ? SafariReadHistory(db, name, 20000, &error)
                                                       : ArcReadHistory(db, name, 20000, &error);
  if (!visits) {
    if (error) std::fprintf(stderr, "History import skipped: %s\n", error.localizedDescription.UTF8String);
    return NSNotFound;
  }
  return [store mergeVisits:visits];
}

- (IBAction)importHistoryFromMenu:(id)sender {
  NSArray* sources = DetectedHistorySources();
  ArcAlert* a = [ArcAlert new];
  a.messageText = @"Import History";
  if (!sources.count) {
    a.informativeText = @"No browser history was found on this Mac.";
    [a beginSheetModalForWindow:self.window completionHandler:nil];
    return;
  }
  a.informativeText = @"Visits are added to NotArc's History (Cmd+Y) and command bar. The other browser isn't changed.";
  for (NSArray* s in sources)
    if ([s[2] isEqualToString:@"safari"] && ![NSFileManager.defaultManager isReadableFileAtPath:s[1]]) {
      a.informativeText = [a.informativeText stringByAppendingString:@" Safari needs Full Disk Access for NotArc."];
      break;
    }
  NSPopUpButton* from = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 300, 26) pullsDown:NO];
  for (NSArray* s in sources) {
    [from addItemWithTitle:s[0]];
    from.lastItem.representedObject = s;
  }
  a.accessoryView = from;
  [a addButtonWithTitle:@"Import"];
  [a addButtonWithTitle:@"Cancel"];
  __weak MainWindowController* weakSelf = self;
  [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
    if (r != NSAlertFirstButtonReturn) return;
    NSArray* src = from.selectedItem.representedObject;
    dispatch_async(dispatch_get_main_queue(), ^{
      MainWindowController* me = weakSelf;
      if (!me || !src) return;
      NSUInteger n = [me importHistoryFromFile:src[1] browser:src[0] kind:src[2]];
      ArcAlert* done = [ArcAlert new];
      if (n == NSNotFound) {
        done.messageText = [NSString stringWithFormat:@"Couldn't read %@ history", src[0]];
        if ([src[2] isEqualToString:@"safari"])
          done.informativeText = @"macOS protects Safari's history. To import it, give NotArc Full Disk Access in System "
                                 @"Settings > Privacy & Security, then try again.";
      } else {
        done.messageText = n ? [NSString stringWithFormat:@"%lu visits imported", (unsigned long)n] : @"No new history to import";
      }
      [done beginSheetModalForWindow:me.window completionHandler:nil];
    });
  }];
}

- (IBAction)importBookmarksFromMenu:(id)sender {
  ArcAlert* a = [ArcAlert new];
  a.messageText = @"Import Bookmarks";
  a.informativeText = @"Bookmarks go into a folder in this Space's Pinned tabs. From Safari or Firefox, export a "
                      @"bookmarks HTML file there (Safari: File > Export > Bookmarks) and choose it here.";
  NSPopUpButton* from = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 300, 26) pullsDown:NO];
  for (NSArray* s in DetectedBookmarkSources()) {
    [from addItemWithTitle:s[0]];
    from.lastItem.representedObject = s;
  }
  [from addItemWithTitle:@"Bookmarks HTML file..."];
  a.accessoryView = from;
  [a addButtonWithTitle:@"Import"];
  [a addButtonWithTitle:@"Cancel"];
  __weak MainWindowController* weakSelf = self;
  [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
    if (r != NSAlertFirstButtonReturn) return;
    NSArray* src = from.selectedItem.representedObject;
    dispatch_async(dispatch_get_main_queue(), ^{
      MainWindowController* me = weakSelf;
      if (!me) return;
      NSUInteger n = 0;
      ArcItem* folder = nil;
      if (src) {
        folder = BookmarksFromChromiumFile(src[1], [@"Bookmarks from " stringByAppendingString:src[0]], &n);
      } else {
        NSOpenPanel* p = [NSOpenPanel openPanel];
        p.allowedContentTypes = @[ UTTypeHTML ];
        if ([p runModal] != NSModalResponseOK) return;
        folder = BookmarksFromHTMLFile(p.URL.path, @"Imported Bookmarks", &n);
      }
      ArcAlert* done = [ArcAlert new];
      done.messageText = folder && n ? [NSString stringWithFormat:@"%lu bookmarks imported", (unsigned long)n]
                                     : @"No bookmarks found";
      if (folder && n) [me addImportedBookmarks:folder];
      [done beginSheetModalForWindow:me.window completionHandler:nil];
    });
  }];
}

- (BOOL)scriptItem:(ArcItem*)item command:(NSString*)command {
  if (!item) return NO;
  auto it = _browsers.find(item.browserId);
  CefRefPtr<CefBrowser> b = it == _browsers.end() ? nullptr : it->second;
  if ([command isEqualToString:@"loading"]) return b && b->IsLoading();
  if ([command isEqualToString:@"select"]) { [self showItem:item]; return YES; }
  if ([command isEqualToString:@"close"]) {
    if (_shown != item) [self showItem:item];
    [self closeCurrentTab];
    return YES;
  }
  if (!b) return NO;
  if ([command isEqualToString:@"back"]) b->GoBack();
  else if ([command isEqualToString:@"forward"]) b->GoForward();
  else if ([command isEqualToString:@"reload"]) b->Reload();
  else if ([command isEqualToString:@"stop"]) b->StopLoad();
  return YES;
}

// File > New Incognito Window (Shift+Cmd+N), as in Arc 1.177: a whole window of its own, near-black, with an
// "Incognito Tabs" list and the Command Bar open; its tabs use an in-memory profile, forgotten when the last one closes.
- (IBAction)newIncognitoWindow:(id)sender {
  MainWindowController* w = [self openIncognitoWindowShowing:nil];
  if (!self.selfTestProfiles) [w showCommandBarForNewTab:YES];
}

// The in-memory profile the incognito windows share (the main window keeps it).
- (CefRefPtr<CefRequestContext>)incognitoContext {
  if (!_incognitoContext) {
    __weak MainWindowController* weakSelf = self;
    CefRequestContextSettings settings;  // empty cache_path = in memory only
    _incognitoReady = NO;
    _incognitoContext = CefRequestContext::CreateContext(settings, new SpaceContextHandler([weakSelf]() {
      MainWindowController* me = weakSelf;
      if (me) me->_incognitoReady = YES;
    }));
  }
  return _incognitoContext;
}

- (MainWindowController*)openIncognitoWindowShowing:(NSString*)url {
  MainWindowController* main = gMainWindow ?: self;
  [main incognitoContext];
  ArcSpace* space = [ArcSpace new];
  space.spaceID = [@"incognito-" stringByAppendingString:NSUUID.UUID.UUIDString];
  space.title = @"Incognito Tabs";
  space.profileDirectory = kIncognitoProfile;
  space.pinned = NewSection(@"Pinned");
  space.unpinned = NewSection(@"Today");
  space.colorScheme = @"dark";
  MainWindowController* w = [[MainWindowController alloc] initIncognitoFrom:self space:space];
  if (url.length) [w openInNewTab:url];
  return w;
}

// Links (Open Link in Incognito Window) and the Command Bar's incognito choice open in a new incognito window.
- (void)openIncognitoWindow:(NSString*)input {
  NSString* url = ResolveCommandBarInput(input.length ? input : @"about:blank");
  if (!url) return;
  MainWindowController* main = gMainWindow ?: self;
  [main incognitoContext];
  if (!main->_incognitoReady) {
    __weak MainWindowController* weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10), dispatch_get_main_queue(), ^{
      [weakSelf openIncognitoWindow:url];
    });
    return;
  }
  if (_incognito) [self openInNewTab:url];  // already in one: a new incognito tab there
  else [self openIncognitoWindowShowing:url];
}

- (NSUInteger)incognitoWindowCount {
  NSUInteger n = 0;
  for (MainWindowController* x in gWindows) n += x->_incognito;
  return n;
}

- (BOOL)incognitoContextIsOnDisk {
  return _incognitoContext && !_incognitoContext->GetCachePath().ToString().empty();
}

- (IBAction)newLittleWindow:(id)sender {
  _commandOpensIncognito = NO;
  _commandOpensSplit = NO;
  _commandOpensLittle = YES;
  [self showCommandBarForNewTab:YES];
}

- (NSUInteger)littleWindowCount { return _littleWindows.count; }
// Arc's "Show Little Arc Windows" / "Close Little Arc Windows" (Window menu).
- (IBAction)closeAllLittleWindows:(id)sender {
  for (LittleWindowController* lw in [_littleWindows copy]) [lw.window close];
}
- (IBAction)showAllLittleWindows:(id)sender {
  for (LittleWindowController* lw in _littleWindows)
    if (self.selfTestProfiles) [lw.window orderBack:nil];
    else [lw.window makeKeyAndOrderFront:nil];
}

- (NSUInteger)archiveIdleLittleWindowsAt:(NSDate*)now {
  double hours = SettingDouble(kSettingLittleArchiveHours);
  if (hours <= 0) return 0;
  NSUInteger closed = 0;
  for (LittleWindowController* lw in [_littleWindows copy]) {
    if (lw.window.isKeyWindow || !lw.lastUsedAt) continue;
    if ([now timeIntervalSinceDate:lw.lastUsedAt] < hours * 3600) continue;
    [lw.window close];  // closing without moving archives the page
    ++closed;
  }
  return closed;
}

- (void)setLittleWindowLastUsed:(NSDate*)date index:(NSUInteger)index {
  if (index < _littleWindows.count) _littleWindows[index].lastUsedAt = date;
}
- (void)moveLittleWindow:(NSUInteger)index toSpaceAtIndex:(NSUInteger)spaceIndex {
  if (index < _littleWindows.count) [_littleWindows[index] openInSpaceAtIndex:spaceIndex];
}
- (void)moveLittleWindowToMain:(NSUInteger)index {
  if (index < _littleWindows.count) [_littleWindows[index] openInMainWindow:nil];
}
- (void)closeLittleWindow:(NSUInteger)index {
  if (index < _littleWindows.count) [_littleWindows[index].window close];
}

// Arc: "Open Little Arc when clicking on links with <modifier> held". NotArc's modifier is Cmd+Option (Cmd-click alone
// opens a background tab, Shift-click a Peek, Option-click downloads), the same keys that open a sidebar tab in a
// Little Window. Read from the keys held at the moment of the click.
BOOL OpensLittleWindowForClick(NSEventModifierFlags mods, BOOL gesture) {
  NSEventModifierFlags m = mods & (NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagShift |
                                   NSEventModifierFlagControl);
  return gesture && m == (NSEventModifierFlagCommand | NSEventModifierFlagOption) && SettingBool(kSettingLittleModifierClick);
}

- (BOOL)handleOpenURL:(NSString*)url fromBrowser:(int)browserId disposition:(int)disposition userGesture:(BOOL)gesture {
  // Chromium's own pages (History, Settings) open others of theirs, e.g. History > Delete browsing data: a NotArc tab,
  // as Arc opens its arc:// pages in its own tabs.
  BOOL chromePage = ChromePagesEnabled() && [url hasPrefix:@"chrome://"];
  if (![url hasPrefix:@"http://"] && ![url hasPrefix:@"https://"] && !chromePage) return NO;
  if (![self itemForBrowser:browserId]) return NO;  // e.g. from a Peek or Little Window: let CEF handle it
  __weak MainWindowController* weakSelf = self;
  NSEventModifierFlags mods = self.testClickModifiers ?: NSEvent.modifierFlags;
  if (OpensLittleWindowForClick(mods, gesture)) {
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf openLittleWindow:url]; });
    return YES;
  }
  if (disposition == CEF_WOD_NEW_WINDOW && gesture && !_peek && SettingBool(kSettingPeekShiftClick)) {
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf openPeek:url]; });
    return YES;
  }
  BOOL background = disposition == CEF_WOD_NEW_BACKGROUND_TAB;
  dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf openInNewTab:url background:background]; });
  return YES;
}

#pragma mark Peek

// "mail.google.com" and "docs.google.com" count as the same site; good enough without a public suffix list.
static NSString* SiteOf(NSString* url) {
  NSString* host = [NSURL URLWithString:url].host.lowercaseString;
  NSArray<NSString*>* parts = [host componentsSeparatedByString:@"."];
  if (parts.count < 2) return host;
  NSString* last2 = [[parts subarrayWithRange:NSMakeRange(parts.count - 2, 2)] componentsJoinedByString:@"."];
  // co.uk, com.au and similar: keep three labels.
  if (parts.count >= 3 && parts[parts.count - 2].length <= 3 && parts.lastObject.length == 2)
    return [[parts subarrayWithRange:NSMakeRange(parts.count - 3, 3)] componentsJoinedByString:@"."];
  return last2;
}

- (BOOL)shouldPeekFromItem:(ArcItem*)item toURL:(NSString*)url {
  if (!item || !url.length || _peek || !SettingBool(kSettingPeekPinnedLinks)) return NO;
  if (![url hasPrefix:@"http://"] && ![url hasPrefix:@"https://"]) return NO;
  ArcSpace* space = [self spaceOwningItem:item];
  BOOL pinnedOrFavorite = Contains(space.pinned, item) || Contains(space.favorites, item);
  if (!pinnedOrFavorite) return NO;
  auto it = _browsers.find(item.browserId);
  NSString* current = it != _browsers.end()
                          ? [NSString stringWithUTF8String:MainFrameURL(it->second).c_str()]
                          : item.url;
  NSString* from = SiteOf(current), *to = SiteOf(url);
  return from.length && to.length && ![from isEqualToString:to];
}

// Email peeking (#44), Arc's "Peek Email": the newest unread email from the site you're on (sign-in codes, magic
// links), read from Gmail with this Space's Gmail sign-in. A code is copied; otherwise the email opens in a Peek.
- (IBAction)peekEmail:(id)sender {
  NSString* host = [NSURL URLWithString:[self itemCurrentURL:_shown] ?: @""].host;
  if (!host.length) return;
  [self showToast:[NSString stringWithFormat:@"Checking for emails from %@", host] action:nil selector:nil];
  __weak MainWindowController* weakSelf = self;
  SpaceFetch([self contextForSpace:_space], kGmailFeedURL, nil, ^(NSInteger status, NSData* body, NSString* finalURL) {
    [weakSelf finishPeekEmail:host status:status body:body];
  });
}
- (NSString*)finishPeekEmail:(NSString*)host status:(NSInteger)status body:(NSData*)body {  // returns what happened (tests)
  if (status != 200 || ![[[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding] containsString:@"<feed"]) {
    [self showToast:@"Make sure you're signed in to Gmail in this Space." action:nil selector:nil];
    return @"signedOut";
  }
  NSDictionary* e = EmailPeekMatch(GmailFeedEntries(body), host, NSDate.date, 30 * 60);
  if (!e) {
    [self showToast:[NSString stringWithFormat:@"No new email from %@ in the last 30 minutes", host] action:nil selector:nil];
    return @"none";
  }
  NSString* code = AuthCodeInText([NSString stringWithFormat:@"%@ %@", e[@"title"] ?: @"", e[@"summary"] ?: @""]);
  if (code) {
    NSPasteboard* pb = [self copyPasteboard];
    [pb clearContents];
    [pb setString:code forType:NSPasteboardTypeString];
    [self showToast:[NSString stringWithFormat:@"Code from %@ copied: %@", host, code] action:nil selector:nil];
    return [@"code:" stringByAppendingString:code];
  }
  if ([e[@"link"] length]) [self openPeek:e[@"link"]];
  return [@"peek:" stringByAppendingString:e[@"link"] ?: @""];
}

- (void)openPeek:(NSString*)url {
  if (_peek || !_space) return;
  __weak MainWindowController* weakSelf = self;
  _peek = [[LittleWindowController alloc] initWithURL:url
      context:[self contextForSpace:_space]
      onMove:^(NSString* movedURL) { [weakSelf openInNewTab:movedURL]; }
      onClose:^(LittleWindowController*, NSString* closedURL, NSString*, BOOL moved) {
        [weakSelf peekClosed:closedURL moved:moved];
      }];
  // Arc: the Peek card sits over the page card, a little inset, with the page dimmed behind it.
  NSRect card = [self.window convertRectToScreen:[_content convertRect:_content.bounds toView:nil]];
  NSRect area = NSMakeRect(NSMinX(card) + card.size.width * 0.05, NSMinY(card) + card.size.height * 0.04,
                           card.size.width * 0.90, card.size.height * 0.96 - 8);
  [self showPeekScrim:YES];
  [_peek presentAsPeekOver:self.window inRect:area];
  [self hideToast];
}
- (void)showPeekScrim:(BOOL)show {
  if (!show) {
    [_peekScrim removeFromSuperview];
    return;
  }
  if (!_peekScrim) {
    _peekScrim = [[NSView alloc] initWithFrame:NSZeroRect];
    _peekScrim.wantsLayer = YES;
    _peekScrim.layer.backgroundColor = [NSColor colorWithWhite:0 alpha:0.35].CGColor;
    _peekScrim.layer.cornerRadius = kCardRadius;
  }
  _peekScrim.frame = _content.frame;
  [self.window.contentView addSubview:_peekScrim positioned:NSWindowAbove relativeTo:_content];
}
- (NSString*)peekStyle {  // tests (V39)
  return [NSString stringWithFormat:@"%@ scrim=%d", [_peek peekStyleDescription] ?: @"none", _peekScrim.superview != nil];
}

- (void)peekClosed:(NSString*)url moved:(BOOL)moved {
  _peek = nil;
  [self showPeekScrim:NO];
  if (moved || _closing || !url.length || [url isEqualToString:@"about:blank"]) return;
  _lastClosedPeekURL = [url copy];
  __weak MainWindowController* weakSelf = self;
  [[self sidebarUndoManager] registerUndoWithTarget:self handler:^(id) { [weakSelf reopenClosedPeek:nil]; }];
  [[self sidebarUndoManager] setActionName:@"Close Peek"];
  [self showToast:@"Peek closed" action:@"Undo" selector:@selector(reopenClosedPeek:)];
}

- (NSString*)lastClosedPeekURL { return _lastClosedPeekURL; }
- (BOOL)peekToastShown { return _toast != nil; }
- (NSTimeInterval)lastToastFade { return _lastToastFade; }

- (IBAction)reopenClosedPeek:(id)sender {
  NSString* url = _lastClosedPeekURL;
  [self hideToast];
  if (!url.length || _peek) return;
  _lastClosedPeekURL = nil;
  [self openPeek:url];
}

// Small toast at the bottom centre of the page area with one action button.
- (void)showToast:(NSString*)text action:(NSString*)action selector:(SEL)selector {
  [self showToast:text buttons:action.length ? @[ @[ action, NSStringFromSelector(selector) ] ] : @[] target:self duration:6];
}

- (void)showToast:(NSString*)text buttons:(NSArray<NSArray<NSString*>*>*)buttons target:(id)target
         duration:(NSTimeInterval)duration {
  [self hideToast];
  // Arc's toast: a dark capsule with an icon, the message, and plain-text actions after a thin divider.
  NSTextField* label = [NSTextField labelWithString:text];
  label.textColor = NSColor.whiteColor;
  label.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
  NSString* symbol = [text hasPrefix:@"Copied"] ? @"checkmark.circle.fill"
                     : [text.lowercaseString containsString:@"closed"] || [text.lowercaseString containsString:@"archiv"] ? @"archivebox.fill"
                                                                                                                         : @"info.circle.fill";
  NSImageView* icon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil]];
  icon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightMedium];
  icon.contentTintColor = [NSColor colorWithWhite:1 alpha:0.75];
  NSMutableArray* views = [NSMutableArray arrayWithObjects:icon, label, nil];
  for (NSArray<NSString*>* b in buttons) {
    NSBox* sep = [[NSBox alloc] initWithFrame:NSMakeRect(0, 0, 1, 16)];
    sep.boxType = NSBoxCustom;
    sep.borderWidth = 0;
    sep.fillColor = [NSColor colorWithWhite:1 alpha:0.2];
    [sep.widthAnchor constraintEqualToConstant:1].active = YES;
    [sep.heightAnchor constraintEqualToConstant:16].active = YES;
    [views addObject:sep];
    NSButton* button = [NSButton buttonWithTitle:b[0] target:target action:NSSelectorFromString(b[1])];
    button.bordered = NO;
    button.attributedTitle = [[NSAttributedString alloc]
        initWithString:b[0]
            attributes:@{NSForegroundColorAttributeName : [NSColor colorWithSRGBRed:0.55 green:0.68 blue:1 alpha:1],
                         NSFontAttributeName : [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold]}];
    [views addObject:button];
  }
  NSStackView* stack = [NSStackView stackViewWithViews:views];
  stack.edgeInsets = NSEdgeInsetsMake(8, 12, 8, 14);
  stack.spacing = 8;
  stack.wantsLayer = YES;
  stack.shadow = [NSShadow new];
  stack.layer.shadowColor = NSColor.blackColor.CGColor;
  stack.layer.shadowOpacity = 0.3;
  stack.layer.shadowRadius = 10;
  stack.layer.shadowOffset = CGSizeMake(0, -3);
  // Arc's toasts are dark in both appearances.
  stack.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
  stack.layer.backgroundColor = [NSColor colorWithSRGBRed:0.11 green:0.11 blue:0.13 alpha:0.96].CGColor;
  NSSize sz = stack.fittingSize;
  stack.layer.cornerRadius = sz.height / 2;
  // Its own borderless child window, centred 20 pt above the card's bottom: a view in this window sat under
  // Chrome-style pages, which are child windows. It fades in (Arc's 0.15 s), at once with Reduce Motion.
  NSRect c = [self.window convertRectToScreen:[_content convertRect:_content.bounds toView:nil]];
  NSPanel* tw = [[NSPanel alloc] initWithContentRect:NSMakeRect(NSMidX(c) - sz.width / 2, NSMinY(c) + 20, sz.width, sz.height)
                                           styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                             backing:NSBackingStoreBuffered
                                               defer:NO];
  tw.opaque = NO;
  tw.backgroundColor = NSColor.clearColor;
  tw.hasShadow = YES;
  tw.releasedWhenClosed = NO;
  tw.becomesKeyOnlyIfNeeded = YES;
  tw.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorTransient;
  stack.frame = NSMakeRect(0, 0, sz.width, sz.height);
  stack.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  tw.contentView = stack;
  CGFloat full = self.window.alphaValue;  // hidden test windows stay hidden
  tw.alphaValue = NotArcReduceMotion() ? full : 0;
  [self.window addChildWindow:tw ordered:NSWindowAbove];
  [tw orderFront:nil];
  _lastToastFade = NotArcReduceMotion() ? 0 : 0.15;
  if (!NotArcReduceMotion())
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
      ctx.duration = 0.15;
      tw.animator.alphaValue = full;
    }];
  _toastWindow = tw;
  _toast = stack;
  _toastText = [text copy];
  __weak MainWindowController* weakSelf = self;
  _toastTimer = [NSTimer scheduledTimerWithTimeInterval:duration repeats:NO block:^(NSTimer*) { [weakSelf hideToast]; }];
}

- (void)hideToast {
  [_toastTimer invalidate];
  _toastTimer = nil;
  NSPanel* tw = _toastWindow;
  _toastWindow = nil;
  if (tw) {
    void (^gone)(void) = ^{
      [tw.parentWindow removeChildWindow:tw];
      [tw orderOut:nil];
    };
    if (NotArcReduceMotion() || !tw.isVisible) {
      gone();
    } else {
      [tw.parentWindow removeChildWindow:tw];  // stays put while it fades, but no longer follows the window
      [NSAnimationContext
          runAnimationGroup:^(NSAnimationContext* ctx) {
            ctx.duration = 0.15;
            tw.animator.alphaValue = 0;
          }
          completionHandler:gone];
    }
  }
  [_toast removeFromSuperview];
  _toast = nil;
  _toastText = nil;
}

#pragma mark Passwords and autofill (#67)

- (AutofillController*)autofill {
  if (!_autofill) {
    _autofill = [[AutofillController alloc] initWithHost:self];
    _autofill.recordMenusOnly = self.selfTestProfiles;  // hidden runs never pop a menu
  }
  return _autofill;
}

- (BOOL)autofillRun:(NSString*)js nonce:(NSString*)nonce {
  return _client && _client->AutofillRun(nonce.UTF8String, js.UTF8String);
}

- (void)autofillRunAllFrames:(NSString*)js browser:(int)browserId {
  if (_client) _client->AutofillRunAllFrames(browserId, js.UTF8String);
}

- (NSView*)viewForBrowserId:(int)browserId {
  CefRefPtr<CefBrowser> b = _client ? _client->BrowserById(browserId) : nullptr;
  return b ? (__bridge NSView*)b->GetHost()->GetWindowHandle() : nil;
}

- (IBAction)fillPassword:(id)sender {
  if (_shown.browserId) [self.autofill fillPasswordInBrowser:_shown.browserId];
}

- (IBAction)showPasswords:(id)sender {
  PasswordsWindowController* pw = [PasswordsWindowController shared];
  __weak MainWindowController* weakSelf = self;
  pw.pasteboardProvider = ^NSPasteboard* { return [weakSelf copyPasteboard] ?: NSPasteboard.generalPasteboard; };
  if ([sender isKindOfClass:NSMenuItem.class] && [(NSMenuItem*)sender menu] != NSApp.mainMenu &&
      [(NSMenuItem*)sender action] == @selector(showPasswords:) && [(NSMenuItem*)sender tag] > 0)
    pw.section = [(NSMenuItem*)sender tag];  // from the fill menu: Addresses or Cards
  if (self.selfTestProfiles) [pw reload];  // hidden runs never show it
  else [pw showWindow:nil];
}

- (IBAction)importPasswordsFromMenu:(id)sender { [self.autofill importPasswordsFromMenu]; }

// Saved passwords, addresses and cards from each Space's Arc profile ("Login Data", "Web Data"), with Arc's own
// key ("Arc Safe Storage", the item cookie import already reads). nil when the key isn't available.
- (NSDictionary*)importArcPasswordsFromUserData:(NSString*)userData {
  NSData* key = self.arcSafeStorageKeyOverride;
  NSString* keyError = nil;
  if (!key && !self.selfTestProfiles && !_arcKeyFailed) {  // tests never read the real Keychain
    __block NSError* error = nil;
    __block NSData* read = nil;
    dispatch_sync(ArcImportQueue(), ^{ read = ArcImportKey(&error); });
    key = read;
    if (!key) keyError = error.localizedDescription;
  }
  if (!key) return @{@"error" : [NSString stringWithFormat:@"macOS didn't give NotArc Arc's key%@.",
                                                         keyError ? [NSString stringWithFormat:@" (%@)", keyError] : @""]};
  PasswordStore* store = [PasswordStore shared];
  if (![store unlockIfNeeded])
    return @{@"error" : @"NotArc's own password vault is locked: macOS didn't let NotArc read its \"NotArc Safe "
                        @"Storage\" Keychain item."};
  NSUInteger passwords = 0, addresses = 0, cards = 0, existing = 0, bad = 0, found = 0;
  NSMutableSet* done = [NSMutableSet set];
  for (ArcSpace* s in _spaces) {
    NSString* p = s.profileDirectory.length ? s.profileDirectory : @"Default";
    if ([done containsObject:p]) continue;
    [done addObject:p];
    NSDictionary* n = [store importChromiumProfile:[userData stringByAppendingPathComponent:p] key:key
                                            source:[NSString stringWithFormat:@"Arc (%@)", s.title ?: p]];
    if (!n) continue;  // no Login Data / Web Data in that profile
    ++found;
    passwords += [n[@"passwords"] unsignedIntegerValue];
    addresses += [n[@"addresses"] unsignedIntegerValue];
    cards += [n[@"cards"] unsignedIntegerValue];
    existing += [n[@"existing"] unsignedIntegerValue];
    bad += [n[@"undecryptable"] unsignedIntegerValue];
  }
  NSMutableDictionary* out = [@{@"passwords" : @(passwords), @"addresses" : @(addresses), @"cards" : @(cards),
                                @"existing" : @(existing), @"undecryptable" : @(bad)} mutableCopy];
  if (!found && done.count) out[@"error"] = @"Arc's password files weren't found in its profile folders.";
  return out;
}
- (BOOL)isPeeking { return _peek != nil; }
- (void)promotePeekToTab { [_peek openInMainWindow:nil]; }
- (void)closePeek { [_peek.window close]; }

#pragma mark Spaces

static ArcItem* NewSection(NSString* title) {
  ArcItem* section = [ArcItem new];
  section.isSection = YES;
  section.title = title;
  section.children = [NSMutableArray array];
  return section;
}

// One button per Space: its emoji, or a dot (filled for the current Space) when it has none, as in Arc.
- (void)rebuildSpaceBar {
  for (NSView* v in [_spaceIcons.subviews copy]) [v removeFromSuperview];
  NSUInteger i = 0;
  for (ArcSpace* sp in _spaces) {
    BOOL current = sp == _space;
    NSButton* b;
    NSImage* sym = sp.iconSymbol.length ? [NSImage imageWithSystemSymbolName:sp.iconSymbol accessibilityDescription:sp.title] : nil;
    if (sp.iconEmoji.length) {
      b = [SpaceDotButton buttonWithTitle:sp.iconEmoji target:self action:@selector(spaceIconClicked:)];
      b.alphaValue = current ? 1 : 0.55;
    } else if (sym) {  // Arc's Icon in the switcher, as dim or bright as a dot
      b = [SpaceDotButton buttonWithImage:[sym imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:12
                                                                                                       weight:NSFontWeightMedium]]
                                   target:self action:@selector(spaceIconClicked:)];
      b.contentTintColor = SpaceDotColor(current);
      b.imagePosition = NSImageOnly;
      b.cell.representedObject = sp.iconSymbol;  // SpaceDotsView sizes it as a symbol, not a dot
    } else {
      // Arc: filled 8 pt dots for every Space; the current one is brighter.
      b = [SpaceDotButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"circle.fill" accessibilityDescription:sp.title]
                                   target:self action:@selector(spaceIconClicked:)];
      b.contentTintColor = SpaceDotColor(current);
      b.imagePosition = NSImageOnly;
      b.imageScaling = NSImageScaleNone;  // SpaceDotsView sizes the symbol; the button is as wide as the dot's slot
    }
    b.bordered = NO;
    b.tag = (NSInteger)i++;
    b.toolTip = i <= 9 ? [NSString stringWithFormat:@"%@ \u2303%lu", sp.title ?: @"Space", (unsigned long)i]
                       : (sp.title ?: @"Space");  // Arc: "Work ⌃2" (i is already the 1-based place here)
    b.identifier = current ? @"current" : nil;
    b.accessibilityLabel = sp.title ?: @"Space";
    b.menu = [[NSMenu alloc] initWithTitle:@"Space"];
    SpaceIconMenuFiller* filler = [SpaceIconMenuFiller new];
    filler.owner = self;
    filler.space = sp;
    b.menu.delegate = filler;
    objc_setAssociatedObject(b.menu, &kSpaceIconFillerKey, filler, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [_spaceIcons addSubview:b];
  }
  // Arc hides the switcher when there's only one Space. SpaceDotsView spaces the dots for the sidebar's width.
  _spaceIcons.hidden = _spaces.count < 2;
  [_spaceIcons layoutDots];
}
- (void)spaceIconClicked:(NSButton*)sender { [self selectSpaceAtIndex:(NSUInteger)sender.tag]; }
- (NSUInteger)currentSpaceIndex { return [_spaces indexOfObject:_space]; }
- (void)moveSpaceFromIndex:(NSUInteger)from toIndex:(NSUInteger)to {
  if (from >= _spaces.count || to >= _spaces.count || from == to) return;
  [self moveSpace:_spaces[from] by:(NSInteger)to - (NSInteger)from];
}
- (BOOL)canDropOnSpaceIcon:(id<NSDraggingInfo>)info { return [self draggedItem:info] != nil; }
- (void)springLoadSpaceAtIndex:(NSUInteger)index {
  if (index < _spaces.count && _spaces[index] != _space) [self selectSpaceAtIndex:index];
}
// The Space (current or not) whose lists hold item.
- (ArcSpace*)spaceHoldingItem:(ArcItem*)item {
  for (ArcSpace* sp in _spaces)
    for (ArcItem* section in [self sectionsOfSpace:sp])
      if ([self itemWithID:item.itemID under:section]) return sp;
  return nil;
}
// A tab dragged from another Space (the sidebar sprang here mid-drag): it leaves that Space and its page (each Space's
// profile has its own pages) and lands at the top of this Space's Today, ready to be placed.
- (BOOL)adoptItemFromOtherSpace:(ArcItem*)item {
  ArcSpace* from = [self spaceHoldingItem:item];
  if (!from || from == _space || item.isSection) return NO;
  BOOL removed = NO;
  for (ArcItem* section in [self sectionsOfSpace:from]) removed = removed || RemoveItem(section, item);
  if (!removed) return NO;
  NSMutableArray<ArcItem*>* stack = [NSMutableArray arrayWithObject:item];
  while (stack.count) {
    ArcItem* t = stack.lastObject;
    [stack removeLastObject];
    [self unloadItem:t];
    [stack addObjectsFromArray:t.children];
  }
  [_space.unpinned.children insertObject:item atIndex:0];
  if (item.pinnedURL) [self clearPinnedURLs:item];  // pinned there, a Today tab here until it's placed
  [_outline reloadData];
  for (ArcItem* section in [self sectionsOfSpace:_space]) [_outline expandItem:section];
  [self scheduleSave];
  return YES;
}
- (BOOL)dropDraggedItems:(id<NSDraggingInfo>)info onSpaceAtIndex:(NSUInteger)index {
  if (index >= _spaces.count) return NO;
  NSArray<ArcItem*>* items = [self draggedItems:info];
  if (!items.count) return NO;
  ArcSpace* to = _spaces[index];
  BOOL any = NO;
  if (to == _space) {  // already sprang here: to the top of Today
    for (ArcItem* it in items.reverseObjectEnumerator) {
      if ([self spaceHoldingItem:it] != _space) any = [self adoptItemFromOtherSpace:it] || any;
      else any = [self moveItem:it toParent:_space.unpinned index:0] || any;
    }
  } else {
    for (ArcItem* it in items.reverseObjectEnumerator)
      if ([self spaceHoldingItem:it] == _space) any = [self moveItem:it toSpace:to pinned:NO] || any;
  }
  if (any) [self updateFavoritesGrid];
  return any;
}
- (NSView*)spaceIconsViewForTest { return _spaceIcons; }
- (NSPoint)spaceIconPointForTest:(NSUInteger)index {
  for (NSButton* b in _spaceIcons.subviews)
    if ((NSUInteger)b.tag == index) return [_spaceIcons convertPoint:NSMakePoint(NSMidX(b.frame), NSMidY(b.frame)) toView:nil];
  return NSZeroPoint;
}
- (NSString*)spaceIconDragTipForTest {
  NSTextField* t = _spaceIcons.dragTip;
  return t.superview && !t.hidden ? t.stringValue : @"";
}
- (NSArray<NSString*>*)spaceBarIcons {  // tests: "*Title" for the current Space
  NSMutableArray* out = [NSMutableArray array];
  for (NSButton* b in _spaceIcons.subviews)
    [out addObject:[NSString stringWithFormat:@"%@%@", b.tag == (NSInteger)[_spaces indexOfObject:_space] ? @"*" : @"", b.toolTip]];
  return out;
}
// Tests: where the bottom bar's pieces sit, in the bar's own points (centre x of the Library button, the "+" button and
// each Space dot, and each dot's drawn width), plus the Library icon's name.
- (NSDictionary*)spaceBarLayoutForTest {
  [_spaceBar layoutSubtreeIfNeeded];
  NSMutableArray *dots = [NSMutableArray array], *sizes = [NSMutableArray array];
  for (NSButton* b in _spaceIcons.subviews) {
    NSRect r = [b convertRect:b.bounds toView:_spaceBar];
    [dots addObject:@(NSMidX(r))];
    NSImage* img = b.image && b.symbolConfiguration ? [b.image imageWithSymbolConfiguration:b.symbolConfiguration] : b.image;
    [sizes addObject:@(img ? img.size.width : b.font.pointSize)];
  }
  NSButton* plus = nil;
  for (NSView* v in _spaceBar.subviews)
    if ([v isKindOfClass:NSButton.class] && [((NSButton*)v).toolTip hasPrefix:@"New Tab"]) plus = (NSButton*)v;
  return @{
    @"lib" : @(NSMidX(_libraryButton.frame)),
    @"plus" : @(plus ? NSMidX(plus.frame) : 0),
    @"dots" : dots,
    @"sizes" : sizes,
    @"icon" : _libraryButton.image.accessibilityDescription ?: @"",
  };
}
// Tests: the window's two tones and its see-through frame. The empty page card's own fill (alpha, 0 = none), how much
// of the Space colour covers the blur (1 = none of the desktop shows), and whether the blur is live behind the window.
- (NSDictionary*)windowToneForTest {
  NSVisualEffectView* blur = nil;
  for (NSView* v in self.window.contentView.subviews)
    if ([v isKindOfClass:NSVisualEffectView.class]) { blur = (NSVisualEffectView*)v; break; }
  CGColorRef fill = _content.layer.backgroundColor;
  return @{
    @"cardFill" : @(fill ? CGColorGetAlpha(fill) : 0),
    @"frameCover" : @(_themeView.hidden ? 0 : _themeGradient.opacity),
    @"blur" : @(blur && blur.blendingMode == NSVisualEffectBlendingModeBehindWindow && blur.state == NSVisualEffectStateActive &&
                !blur.hidden),
    @"defaultTheme" : @([self usingDefaultTheme]),
  };
}
// tests (Omar, Dec 8: "the update didn't change the transparency on the window"): how much of what's behind the
// window reaches the screen through the frame. The window server's blur can't be read back from a hidden window (a
// window-only copy has no backdrop, an off-screen one has nothing behind it), so this multiplies the two parts that
// decide it: the share the blur material's own tint lets through (its layers over the backdrop) and the share NotArc's
// own frame layers let through, from two renders of the window over red and over green with the blur taken out.
static CALayer* FindBackdropLayer(CALayer* l) {
  if ([NSStringFromClass(l.class) containsString:@"Backdrop"]) return l;
  for (CALayer* s in l.sublayers)
    if (CALayer* b = FindBackdropLayer(s)) return b;
  return nil;
}
static NSColor* RenderRootPixel(NSView* root, NSColor* behind, NSPoint p) {
  NSInteger W = (NSInteger)NSWidth(root.bounds), H = (NSInteger)NSHeight(root.bounds);
  NSBitmapImageRep* r = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:W pixelsHigh:H bitsPerSample:8
                                                           samplesPerPixel:4 hasAlpha:YES isPlanar:NO
                                                            colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
  CGContextRef c = [NSGraphicsContext graphicsContextWithBitmapImageRep:r].CGContext;
  CGContextSetFillColorWithColor(c, behind.CGColor);
  CGContextFillRect(c, CGRectMake(0, 0, W, H));
  [root.layer renderInContext:c];
  return [r colorAtX:(NSInteger)p.x y:(NSInteger)p.y];
}
- (NSDictionary*)frameSeeThroughForTest {
  NSWindow* win = self.window;
  NSView* root = win.contentView;
  [root layoutSubtreeIfNeeded];
  [win displayIfNeeded];
  NSVisualEffectView* blur = [root.subviews.firstObject isKindOfClass:NSVisualEffectView.class]
                                 ? (NSVisualEffectView*)root.subviews.firstObject : nil;  // under everything
  BOOL behind = blur && blur.blendingMode == NSVisualEffectBlendingModeBehindWindow &&
                blur.state == NSVisualEffectStateActive && !blur.hidden && NSContainsRect(blur.frame, root.bounds);
  // The material: plain layers drawn over its backdrop each hide part of it; blend-mode layers (lighten/darken) only
  // set a floor or a ceiling.
  double material = 0;
  NSMutableString* dbg = [NSMutableString string];
  if (CALayer* back = blur ? FindBackdropLayer(blur.layer) : nil) {
    material = 1;
    NSArray<CALayer*>* sibs = back.superlayer.sublayers;
    for (NSUInteger i = [sibs indexOfObject:back] + 1; i < sibs.count; ++i) {
      CALayer* l = sibs[i];
      if (l.hidden || l.compositingFilter) continue;
      double a = (l.backgroundColor ? CGColorGetAlpha(l.backgroundColor) : 0) * l.opacity;
      material *= 1 - a;
    }
  }
  // NotArc's own frame layers: the Space colour, grain, the sidebar, the card's edge. Points in the frame only: the
  // left edge of the sidebar and the margin right of the page card, half way down.
  CGFloat W = NSWidth(root.bounds), H = NSHeight(root.bounds);
  NSArray<NSValue*>* points = @[ [NSValue valueWithPoint:NSMakePoint(3, floor(H / 2))],
                                 [NSValue valueWithPoint:NSMakePoint(floor((NSMaxX(_content.frame) + W) / 2), floor(H / 2))] ];
  BOOL was = blur.hidden;
  blur.hidden = YES;
  [root displayIfNeeded];
  double overlay = 1;
  for (NSValue* v in points) {
    NSColor* r = [RenderRootPixel(root, NSColor.redColor, v.pointValue) colorUsingColorSpace:NSColorSpace.deviceRGBColorSpace];
    NSColor* g = [RenderRootPixel(root, NSColor.greenColor, v.pointValue) colorUsingColorSpace:NSColorSpace.deviceRGBColorSpace];
    double t = ((r.redComponent - g.redComponent) + (g.greenComponent - r.greenComponent)) / 2;
    overlay = MIN(overlay, t);
    [dbg appendFormat:@"(%.0f,%.0f) red=%.2f,%.2f,%.2f green=%.2f,%.2f,%.2f t=%.2f; ", v.pointValue.x, v.pointValue.y,
                      r.redComponent, r.greenComponent, r.blueComponent, g.redComponent, g.greenComponent, g.blueComponent, t];
  }
  blur.hidden = was;
  [root displayIfNeeded];
  return @{
    @"opaque" : @(win.isOpaque),  // reported only: the blur shows through an opaque window too (probe, Dec 8)
    @"behind" : @(behind),
    @"material" : @(material),
    @"overlay" : @(MAX(0, overlay)),
    @"total" : @(material * MAX(0, overlay)),
    @"dbg" : [NSString stringWithFormat:@"blurMaterial=%ld %@", (long)blur.material, dbg],
  };
}
- (NSMenu*)spaceBarIconMenuForTest:(NSUInteger)index {
  if (index >= _spaceIcons.subviews.count) return nil;
  NSMenu* m = _spaceIcons.subviews[index].menu;
  [m.delegate menuNeedsUpdate:m];
  return m;
}
- (void)clickSpaceBarIcon:(NSUInteger)index {  // tests
  if (index < _spaceIcons.subviews.count) [(NSButton*)_spaceIcons.subviews[index] performClick:nil];
}
// + menu > New Live Folder: a feed or repository, your own GitHub pull requests, or a YouTube channel.
- (NSMenuItem*)newLiveFolderMenuItem {
  NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:@"New Live Folder" action:nil keyEquivalent:@""];
  NSMenu* sub = [[NSMenu alloc] initWithTitle:@"New Live Folder"];
  [sub addItemWithTitle:@"GitHub: My Pull Requests" action:@selector(newMyPullRequestsFolder:) keyEquivalent:@""].target = self;
  [sub addItemWithTitle:@"YouTube Channel..." action:@selector(newYouTubeLiveFolder:) keyEquivalent:@""].target = self;
  [sub addItemWithTitle:@"Feed or GitHub Repository..." action:@selector(newLiveFolder:) keyEquivalent:@""].target = self;
  item.submenu = sub;
  return item;
}
// Arc's + menu: a native menu with an icon on every row (tab, split right / below, folder, easel, note, boost,
// space), in that order, opening upward from the button.
- (NSMenu*)newItemMenu {  // Arc's + menu, its rows and keys (shots/arc/3/bottom-plus-menu-*); drawn by app/plus_menu.mm
  NSMenu* m = [[NSMenu alloc] initWithTitle:@"New"];
  NSEventModifierFlags cs = NSEventModifierFlagControl | NSEventModifierFlagShift;
  NSArray* rows = @[
    @[ @"New Space", @"newSpace:", @"plus.square.on.square", @"", @0 ], @[ @"New Folder", @"newFolder:", @"folder", @"", @0 ],
    @[ @"LIVE" ], @[ @"-" ], @[ @"New Easel", @"newEasel:", @"scribble", @"e", @(cs) ],
    @[ @"New Note", @"newNote:", @"doc.text", @"n", @(cs) ], @[ @"-" ],
    @[ @"New Split", @"addVerticalSplit:", @"rectangle.split.2x1", @"=", @(cs) ],
    @[ @"New Tab", @"newTab:", @"plus.square", @"t", @(NSEventModifierFlagCommand) ]
  ];
  for (NSArray* r in rows) {
    if ([r[0] isEqual:@"-"]) {
      [m addItem:NSMenuItem.separatorItem];
      continue;
    }
    if ([r[0] isEqual:@"LIVE"]) {  // NotArc's extra: Option turns New Folder into New Live Folder (Arc has none)
      NSMenuItem* live = [self newLiveFolderMenuItem];
      live.image = [NSImage imageWithSystemSymbolName:@"dot.radiowaves.up.forward" accessibilityDescription:nil];
      live.keyEquivalentModifierMask = NSEventModifierFlagOption;
      live.alternate = YES;
      [m addItem:live];
      continue;
    }
    NSMenuItem* it = [m addItemWithTitle:r[0] action:NSSelectorFromString(r[1]) keyEquivalent:r[3]];
    it.keyEquivalentModifierMask = [r[4] unsignedIntegerValue];
    it.target = self;
    it.image = [NSImage imageWithSystemSymbolName:r[2] accessibilityDescription:nil];
  }
  return m;
}
- (IBAction)showNewMenu:(NSButton*)sender { [self showPlusMenuFrom:sender]; }  // app/plus_menu.mm

- (void)updateSpaceHeader {
  NSString* name = _space.title ?: @"Space";
  _spaceHeaderTitle.stringValue = name;
  // Arc 1.177 (sidebar-whole-*): the Space's icon (an emoji or one of Arc's icons, in the name's grey) sits where the
  // chevron shows under the pointer, centred 18 pt in, and the name beside it at the chevron's spacing.
  NSImage* sym = _space.iconSymbol.length ? [NSImage imageWithSystemSymbolName:_space.iconSymbol accessibilityDescription:nil] : nil;
  if (sym)
    sym = [sym imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightSemibold]];
  NSImage* img = sym ?: (_space.iconEmoji.length ? EmojiImage(_space.iconEmoji, 16) : nil);
  SpaceHeaderView* h = (SpaceHeaderView*)_spaceHeader;
  h.icon.image = img ?: [NSImage new];
  h.icon.hidden = img == nil;
  h.restX = img ? kSpaceTitleBesideX : kSpaceTitleRestX;
  // The name at its resting place, or beside the chevron while hovered. Read the hover state, not the chevron's alpha:
  // that is still fading in for 0.15 s, and a refresh then (a pin landing) put the name back at rest under the pointer.
  {
    NSRect f = _spaceHeaderTitle.frame;
    CGFloat right = NSMaxX(f), x = h.hoverOn ? h.hoverX : h.restX;
    if (f.origin.x != x) {
      f.origin.x = x;
      f.size.width = right - f.origin.x;
      _spaceHeaderTitle.frame = f;
    }
  }
}
// Tests: the title as read, the Space's emoji first as Arc's row shows it.
- (NSString*)spaceHeaderText {
  return _space.iconEmoji.length ? [NSString stringWithFormat:@"%@  %@", _space.iconEmoji, _spaceHeaderTitle.stringValue]
                                 : _spaceHeaderTitle.stringValue;
}
- (BOOL)spaceHeaderShowsIconForTest { return !((SpaceHeaderView*)_spaceHeader).icon.hidden; }
// Arc 1.177's Space menu, from the Space's title and from its icon in the switcher (shots/arc/16/ctx-space-title-*,
// ctx-space-icon-*): Change Space Icon…, Rename Space…, Edit Theme Color…, Set Profile ▸ | New Folder, Live Folders ▸ |
// Share Space…, Export "<Space>" into Folder ▸ | Manage Spaces… | Delete Space. No icons. NotArc's Appearance submenu
// shows in place of Edit Theme Color… while Option is held. From another Space's icon, a command first switches to it.
- (NSMenu*)spaceMenu { return [self spaceMenuForSpace:_space]; }
- (void)wrapSpaceMenuItem:(NSMenuItem*)mi forSpace:(ArcSpace*)sp {
  if (mi.submenu) {
    for (NSMenuItem* sub in mi.submenu.itemArray) [self wrapSpaceMenuItem:sub forSpace:sp];
    return;
  }
  if (!mi.action || mi.isSeparatorItem) return;
  NSMutableDictionary* d = [NSMutableDictionary dictionaryWithObjectsAndKeys:sp, @"space", NSStringFromSelector(mi.action),
                                                                             @"action", nil];
  if (mi.target) d[@"target"] = mi.target;
  if (mi.representedObject) d[@"object"] = mi.representedObject;
  mi.representedObject = d;
  mi.action = @selector(spaceMenuRun:);
  mi.target = self;
}
- (void)spaceMenuRun:(NSMenuItem*)sender {
  NSDictionary* d = sender.representedObject;
  ArcSpace* sp = d[@"space"];
  if (sp && sp != _space && [_spaces containsObject:sp]) [self selectSpaceAtIndex:[_spaces indexOfObject:sp]];
  NSMenuItem* as = [[NSMenuItem alloc] initWithTitle:sender.title action:NSSelectorFromString(d[@"action"]) keyEquivalent:@""];
  as.representedObject = d[@"object"];
  as.tag = sender.tag;
  [NSApp sendAction:as.action to:d[@"target"] ?: self from:as];
}
- (NSMenu*)spaceMenuForSpace:(ArcSpace*)sp {
  NSMenu* m = [[NSMenu alloc] initWithTitle:@"Space"];
  m.autoenablesItems = NO;
  if (!sp) return m;
  NSMenuItem* (^add)(NSString*, SEL) = ^NSMenuItem*(NSString* title, SEL action) {
    NSMenuItem* mi = [m addItemWithTitle:title action:action keyEquivalent:@""];
    mi.target = self;
    return mi;
  };
  add(@"Change Space Icon…", @selector(changeSpaceIcon:));
  add(@"Rename Space…", @selector(renameCurrentSpace:));
  NSMenuItem* theme = add(@"Edit Theme Color…", @selector(editThemeColor:));
  NSMenuItem* ap = [[NSMenuItem alloc] initWithTitle:@"Appearance" action:nil keyEquivalent:@""];
  ap.submenu = [[NSMenu alloc] initWithTitle:@"Appearance"];
  for (NSArray* o in @[ @[ @"Default (Settings)", @"auto" ], @[ @"Light", @"light" ], @[ @"Dark", @"dark" ] ]) {
    NSMenuItem* i = [ap.submenu addItemWithTitle:o[0] action:@selector(setSpaceAppearance:) keyEquivalent:@""];
    i.target = self;
    i.representedObject = o[1];
    i.state = [(sp.colorScheme ?: @"auto") isEqualToString:o[1]] ? NSControlStateValueOn : NSControlStateValueOff;
  }
  ap.keyEquivalentModifierMask = theme.keyEquivalentModifierMask | NSEventModifierFlagOption;
  ap.alternate = YES;
  [m addItem:ap];
  NSMenuItem* profile = [self profileMenuItem];
  profile.title = profile.submenu.title = @"Set Profile";
  for (NSMenuItem* i in profile.submenu.itemArray)
    if (i.action == @selector(assignProfileFromMenu:))
      i.state = [i.representedObject isEqual:sp.profileDirectory] ? NSControlStateValueOn : NSControlStateValueOff;
  [m addItem:profile];
  [m addItem:NSMenuItem.separatorItem];
  add(@"New Folder", @selector(newFolder:));
  NSMenuItem* live = [self newLiveFolderMenuItem];
  live.title = live.submenu.title = @"Live Folders";
  [m addItem:live];
  for (NSMenuItem* mi in m.itemArray) [self wrapSpaceMenuItem:mi forSpace:sp];
  [m addItem:NSMenuItem.separatorItem];
  NSMenuItem* share = add(@"Share Space…", @selector(menuShareItems:));
  share.representedObject = @[ sp.pinned, sp.unpinned ];
  share.enabled = [self tabsIn:share.representedObject].count > 0;
  NSMenuItem* exportItem = add([NSString stringWithFormat:@"Export “%@” into Folder", sp.title.length ? sp.title : @"Space"], nil);
  exportItem.submenu = [[NSMenu alloc] initWithTitle:exportItem.title];
  for (ArcSpace* other in _spaces) {
    if (other == sp) continue;
    NSMenuItem* mi = [exportItem.submenu addItemWithTitle:other.title.length ? other.title : @"Space"
                                               action:@selector(menuExportSpace:)
                                        keyEquivalent:@""];
    mi.target = self;
    mi.representedObject = @[ sp, other ];
  }
  exportItem.enabled = exportItem.submenu.numberOfItems > 0;
  [m addItem:NSMenuItem.separatorItem];
  NSMenuItem* manage = add(@"Manage Spaces…", @selector(toggleSpaceManager:));
  [m addItem:NSMenuItem.separatorItem];
  NSMenuItem* del = add(@"Delete Space", @selector(deleteCurrentSpace:));
  del.enabled = _spaces.count > 1;
  [self wrapSpaceMenuItem:manage forSpace:sp];
  [self wrapSpaceMenuItem:del forSpace:sp];
  return m;
}
- (void)menuExportSpace:(NSMenuItem*)sender {
  NSArray* a = sender.representedObject;
  [self exportSpace:a[0] intoFolderIn:a[1]];
}
// Arc's Export "<Space>" into Folder: the Space becomes a folder (its name and icon) at the top of another Space's
// pinned tabs, holding everything it had, pinned and Today; the Space itself goes.
- (ArcItem*)exportSpace:(ArcSpace*)sp intoFolderIn:(ArcSpace*)target {
  if (!sp || !target || sp == target || ![_spaces containsObject:sp] || ![_spaces containsObject:target]) return nil;
  NSArray<ArcItem*>* items = [sp.pinned.children arrayByAddingObjectsFromArray:sp.unpinned.children];
  NSString* name = sp.title.length ? sp.title : @"Space";
  if (_space != target) [self selectSpaceAtIndex:[_spaces indexOfObject:target]];
  NSMutableArray<ArcItem*>* moved = [NSMutableArray array];
  NSInteger i = 0;
  for (ArcItem* it in items)
    if ([self moveItem:it fromSpace:sp toSpace:target pinned:YES index:i]) {
      [moved addObject:it];
      ++i;
    }
  ArcItem* folder = moved.count ? [self newFolderWithItems:moved] : [self createFolderNamed:name];
  if (!folder) return nil;
  [self renameItem:folder to:name];
  if (sp.iconEmoji.length) [self setIcon:sp.iconEmoji forItem:folder];
  [self deleteSpace:sp];
  [self rebuildSpacePicker];
  [self scheduleSave];
  return folder;
}

#pragma mark Profiles

- (NSString*)profilesPath {
  if (!self.storePath) return nil;
  return [[self.storePath stringByDeletingLastPathComponent]
      stringByAppendingPathComponent:self.selfTestProfiles ? @"SelfTestProfiles.json" : @"Profiles.json"];
}

- (NSMutableDictionary<NSString*, NSString*>*)profileNames {
  if (_profileNames) return _profileNames;
  _profileNames = [NSMutableDictionary dictionary];
  NSString* path = [self profilesPath];
  NSData* data = path ? [NSData dataWithContentsOfFile:path] : nil;
  NSDictionary* saved = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
  if ([saved isKindOfClass:NSDictionary.class]) {
    for (NSString* k in saved)
      if ([saved[k] isKindOfClass:NSString.class]) _profileNames[k] = saved[k];
  } else {
    // First launch: Arc's own profile names (Local State, read-only).
    NSData* ls = [NSData dataWithContentsOfFile:[[ArcDataDirectory() stringByAppendingPathComponent:@"User Data"]
                                                    stringByAppendingPathComponent:@"Local State"]];
    NSDictionary* root = ls ? [NSJSONSerialization JSONObjectWithData:ls options:0 error:nil] : nil;
    NSDictionary* cache = [root isKindOfClass:NSDictionary.class] ? root[@"profile"][@"info_cache"] : nil;
    if ([cache isKindOfClass:NSDictionary.class])
      for (NSString* dir in cache) {
        NSString* name = [cache[dir] isKindOfClass:NSDictionary.class] ? cache[dir][@"name"] : nil;
        if ([name isKindOfClass:NSString.class] && name.length && ![name hasPrefix:@"__"]) _profileNames[dir] = name;
      }
  }
  for (ArcSpace* s in _spaces)  // every profile a Space uses has a name
    if (s.profileDirectory.length && !_profileNames[s.profileDirectory])
      _profileNames[s.profileDirectory] = [s.profileDirectory isEqualToString:@"Default"] ? @"Default" : (s.title ?: s.profileDirectory);
  return _profileNames;
}

- (void)saveProfiles {
  NSString* path = [self profilesPath];
  if (!path) return;
  NSData* data = [NSJSONSerialization dataWithJSONObject:[self profileNames]
                                                 options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                                   error:nil];
  [data writeToFile:path atomically:YES];
}

// Profiles used by a Space first (in Space order), then the rest by name.
- (NSArray<NSString*>*)profileDirectories {
  NSMutableArray* out = [NSMutableArray array];
  for (ArcSpace* s in _spaces)
    if (s.profileDirectory.length && ![out containsObject:s.profileDirectory]) [out addObject:s.profileDirectory];
  NSDictionary* names = [self profileNames];
  NSMutableArray* rest = [NSMutableArray array];
  for (NSString* k in names) if (![out containsObject:k]) [rest addObject:k];
  [rest sortUsingComparator:^NSComparisonResult(NSString* a, NSString* b) {
    return [names[a] localizedCaseInsensitiveCompare:names[b]];
  }];
  [out addObjectsFromArray:rest];
  return out;
}

- (NSString*)nameOfProfile:(NSString*)dir { return [self profileNames][dir] ?: dir; }

- (NSString*)createProfileNamed:(NSString*)name {
  NSMutableDictionary* names = [self profileNames];
  NSString* dir;
  for (NSUInteger n = 1;; ++n) {  // never collides with Arc's "Profile N" folders
    dir = [NSString stringWithFormat:@"NotArc Profile %lu", (unsigned long)n];
    if (!names[dir]) break;
  }
  names[dir] = name.length ? name : @"New Profile";
  [self saveProfiles];
  return dir;
}

- (void)renameProfile:(NSString*)dir to:(NSString*)name {
  if (!dir.length || !name.length) return;
  [self profileNames][dir] = name;
  [self saveProfiles];
}

// Moving a Space to another profile: its pages reload signed in as that profile, and it shows that profile's
// Favorites, as in Arc.
- (void)assignSpace:(ArcSpace*)space toProfile:(NSString*)dir {
  if (!space || !dir.length || [space.profileDirectory isEqualToString:dir]) return;
  BOOL current = space == _space;
  ArcItem* shown = current ? _shown : nil;
  NSArray<ArcItem*>* tabs = [self tabsIn:@[ space.pinned, space.unpinned ]];
  for (ArcItem* t in tabs) if (t.browserId) [self unloadItem:t];
  if (space.favorites) {
    BOOL shared = NO;
    for (ArcSpace* s in _spaces) if (s != space && s.favorites == space.favorites) shared = YES;
    if (!shared) for (ArcItem* t in [self tabsIn:@[ space.favorites ]]) if (t.browserId) [self unloadItem:t];
  }
  space.profileDirectory = dir;
  ArcItem* fav = nil;
  for (ArcSpace* s in _spaces) if (s != space && [s.profileDirectory isEqualToString:dir] && s.favorites) fav = s.favorites;
  space.favorites = fav ?: NewSection(@"Favorites");
  if (![self profileNames][dir]) {
    [self profileNames][dir] = dir;
    [self saveProfiles];
  }
  if (current) {
    [self reloadSidebar];
    if (shown && [tabs containsObject:shown]) {
      _shown = nil;
      [self showItem:shown];
    }
  }
  [self scheduleSave];
}

- (IBAction)assignProfileFromMenu:(NSMenuItem*)sender { [self assignSpace:_space toProfile:sender.representedObject]; }

- (IBAction)newProfileForSpace:(id)sender {
  NSString* name = [self askForSpaceName:@"New Profile" initial:@""];
  if (name.length) [self assignSpace:_space toProfile:[self createProfileNamed:name]];
}

- (IBAction)renameCurrentProfile:(id)sender {
  NSString* dir = _space.profileDirectory;
  NSString* name = [self askForSpaceName:@"Rename Profile" initial:[self nameOfProfile:dir]];
  if (name.length) [self renameProfile:dir to:name];
}

// Space menu > Set Profile (Arc, shots/arc/4/set-profile-submenu-*): each profile, the Space's own ticked, a line, then
// New Profile…. Profiles are renamed in Settings > Profiles, as in Arc.
- (NSMenuItem*)profileMenuItem {
  NSMenuItem* top = [[NSMenuItem alloc] initWithTitle:@"Set Profile" action:nil keyEquivalent:@""];
  top.submenu = [[NSMenu alloc] initWithTitle:@"Set Profile"];
  for (NSString* dir in [self profileDirectories]) {
    NSMenuItem* i = [top.submenu addItemWithTitle:[self nameOfProfile:dir] action:@selector(assignProfileFromMenu:) keyEquivalent:@""];
    i.target = self;
    i.representedObject = dir;
    i.state = [dir isEqualToString:_space.profileDirectory] ? NSControlStateValueOn : NSControlStateValueOff;
  }
  [top.submenu addItem:NSMenuItem.separatorItem];
  [top.submenu addItemWithTitle:@"New Profile..." action:@selector(newProfileForSpace:) keyEquivalent:@""].target = self;
  return top;
}

// Spaces > Change Profile (Arc: changeProfileForCurrentSpace:): the Space's profiles, ticked on its own, under the
// Space's name at the top of the sidebar. A test run keeps the menu for the test instead of showing it.
- (NSMenu*)changeProfileMenu {
  NSMenu* m = [self profileMenuItem].submenu;
  m.title = @"Change Profile";
  return m;
}
- (IBAction)changeProfileForCurrentSpace:(id)sender {
  NSMenu* m = [self changeProfileMenu];
  if (self.selfTestProfiles) { _lastPoppedMenu = m; return; }
  NSView* host = self.window.contentView;
  NSPoint at = NSMakePoint(16, NSMaxY(host.bounds) - 44);
  [m popUpMenuPositioningItem:nil atLocation:at inView:host];
}
- (NSMenu*)lastPoppedMenuForTest { return _lastPoppedMenu; }

- (NSArray<NSString*>*)spaceMenuTitles {  // tests
  NSMutableArray* out = [NSMutableArray array];
  for (NSMenuItem* i in [self spaceMenu].itemArray) if (!i.isSeparatorItem) [out addObject:i.title];
  return out;
}
- (IBAction)showSpaceMenu:(NSButton*)sender {
  [[self spaceMenu] popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, sender.bounds.size.height + 4) inView:sender];
}

- (void)rebuildSpacePicker {
  [self applyTheme];
  [self rebuildSpaceBar];
  [self updateSpaceHeader];
  [_spacePicker removeAllItems];
  for (ArcSpace* s in _spaces) {
    [_spacePicker addItemWithTitle:s.iconEmoji.length ? [NSString stringWithFormat:@"%@  %@", s.iconEmoji, s.title ?: @"Space"]
                                                    : (s.title ?: @"Space")];
    _spacePicker.lastItem.representedObject = s;  // titles may repeat
  }
  if (_space) [_spacePicker selectItemAtIndex:[_spaces indexOfObject:_space]];
}

// Arc lets each Space follow the system or force Light/Dark. Every Arc colour in NotArc is resolved from the view's
// effective appearance, so setting the window's appearance switches the sidebar, rows, pills and command bar together.
- (void)applyColorScheme {
  NSString* cs = _space.colorScheme ?: DefaultSpaceAppearance();  // Settings > Appearance for Spaces that didn't choose
  NSAppearance* ap = [cs isEqualToString:@"light"]  ? [NSAppearance appearanceNamed:NSAppearanceNameAqua]
                     : [cs isEqualToString:@"dark"] ? [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]
                                                    : nil;
  if (self.window.appearance != ap && ![self.window.appearance.name isEqualToString:ap.name]) {
    self.window.appearance = ap;
    _commandBar.appearance = ap;
    _boostPanel.appearance = ap;
    [_outline enumerateAvailableRowViewsUsingBlock:^(NSTableRowView* rv, NSInteger r) { rv.needsDisplay = YES; }];
    _cardEdge.needsDisplay = YES;
  }
}
- (void)setColorScheme:(NSString*)scheme forSpace:(ArcSpace*)space {
  space.colorScheme = [scheme isEqualToString:@"light"] || [scheme isEqualToString:@"dark"] ? scheme : nil;
  if (space == _space) [self applyTheme];  // the colour scheme, then the tint, card fill and frame cover for it
  [self scheduleSave];
}
- (IBAction)setSpaceAppearance:(NSMenuItem*)sender { [self setColorScheme:sender.representedObject forSpace:_space]; }
- (BOOL)sidebarIsDark { return IsDark(_sidebarScroll); }  // tests
// Tests: the list scrolled to its end (Arc 1.177, shots/arc/3/sidebar-scroll-*): what moved and what stayed put.
- (NSDictionary*)sidebarScrollToEndForTest {
  NSRect pill = _addressPill.frame, title = _spaceHeader.frame, bar = _spaceBar.frame, list = _sidebarScroll.frame;
  CGFloat docH = NSHeight(_outline.frame), clipH = NSHeight(_sidebarScroll.contentView.bounds);
  [_sidebarScroll.contentView scrollToPoint:NSMakePoint(0, MAX(0, docH - clipH) * (_outline.isFlipped ? 1 : 0))];
  [_sidebarScroll reflectScrolledClipView:_sidebarScroll.contentView];
  [self layoutSidebar];
  CGFloat y = NSMinY(_sidebarScroll.contentView.bounds);
  NSDictionary* d = @{
    @"overflows" : @(docH > clipH + 1),
    @"scrolled" : @(fabs(y) > 1),
    @"fixed" : @(NSEqualRects(pill, _addressPill.frame) && NSEqualRects(title, _spaceHeader.frame) &&
                 NSEqualRects(bar, _spaceBar.frame) && NSEqualRects(list, _sidebarScroll.frame)),
    @"fades" : @(_sidebarScroll.layer.mask != nil || _sidebarScroll.contentView.layer.mask != nil || _sidebar.layer.mask != nil),
  };
  [_sidebarScroll.contentView scrollToPoint:NSZeroPoint];
  [_sidebarScroll reflectScrolledClipView:_sidebarScroll.contentView];
  return d;
}
- (NSDictionary*)spaceDotHoverForTest:(NSUInteger)index hovered:(BOOL)hovered {  // tests: Arc's hover square on a dot
  NSArray* dots = _spaceIcons.subviews;
  if (index >= dots.count || ![dots[index] isKindOfClass:SpaceDotButton.class]) return @{};
  SpaceDotButton* b = dots[index];
  b.hovered = hovered;
  NSMutableDictionary* d = [[b hoverSquareForTest] mutableCopy];
  d[@"tip"] = b.toolTip ?: @"";
  d[@"switcherShown"] = @(!_spaceIcons.hidden);
  return d;
}
- (BOOL)sidebarScrollerIsOverlay {  // tests: no track, even after the system asks for the legacy (always shown) style
  _sidebarScroll.scrollerStyle = NSScrollerStyleLegacy;
  return _sidebarScroll.scrollerStyle == NSScrollerStyleOverlay && _sidebarScroll.autohidesScrollers &&
         !_sidebarScroll.hasHorizontalScroller && NSWidth(_outline.frame) <= NSWidth(_sidebarScroll.contentView.bounds);
}

// Arc's second tone: a page card with nothing on it is a lighter, greyer panel over the Space colour (Omar's Arc
// screenshot, Dec 8: card #2C2654 over a #19133F sidebar; white 20% here renders #2B264D). A page covers it.
- (void)applyCardFill {
  if (_incognito) {  // Arc 1.177: an empty incognito card is #1e2023, in light mode too
    _content.layer.backgroundColor = [NSColor colorWithSRGBRed:0x1e / 255.0 green:0x20 / 255.0 blue:0x23 / 255.0 alpha:1].CGColor;
    return;
  }
  BOOL dark = IsDark(_sidebarScroll ?: self.window.contentView);
  _content.layer.backgroundColor = [NSColor colorWithWhite:1 alpha:dark ? 0.20 : 0.40].CGColor;
}

- (void)applyTheme {
  [self applyColorScheme];
  NSMutableArray* cg = [NSMutableArray array];
  // Visual parity V53/V61/V62: like Arc, a theme colour is shaded for the mode: deeper in dark mode (white text stays
  // readable on a pastel), softer in light mode (black text stays readable on a deep colour).
  BOOL darkScheme = IsDark(_sidebarScroll ?: self.window.contentView);
  NSColor* darkBase = [NSColor colorWithSRGBRed:0.05 green:0.05 blue:0.09 alpha:1];
  for (NSString* hex in _space.themeColors)
    if (NSColor* c = ColorFromHex(hex)) {
      NSColor* shaded = darkScheme ? [c blendedColorWithFraction:0.5 ofColor:darkBase]
                                   : [c blendedColorWithFraction:0.35 ofColor:NSColor.whiteColor];
      [cg addObject:(id)(shaded ?: c).CGColor];
    }
  if (_incognito) {  // Arc 1.177: an opaque near-black frame and sidebar (#0d0f13), in light mode too
    [cg removeAllObjects];
    [cg addObject:(id)ColorFromHex(@"#0D0F13").CGColor];
  }
  BOOL fallback = cg.count == 0 && [self usingDefaultTheme];
  if (fallback) {  // Arc's default dark Space
    [cg addObject:(id)ColorFromHex(@"#120C39").CGColor];
    [cg addObject:(id)ColorFromHex(@"#140D40").CGColor];
  }
  [self applyCardFill];
  _themeView.hidden = cg.count == 0;
  [_outline reloadDataForRowIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, (NSUInteger)_outline.numberOfRows)]
                      columnIndexes:[NSIndexSet indexSetWithIndex:0]];  // tab text colour follows the theme
  if (!cg.count) return;
  if (cg.count == 1) [cg addObject:cg[0]];
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _themeGradient.colors = cg;
  // Never fully opaque: like Arc, some of the blurred desktop always shows through the frame (kMaxThemeCover).
  _themeGradient.opacity = _incognito ? 1 : fallback ? kDefaultThemeCover : (float)MAX(0.1, MIN(kMaxThemeCover, _space.themeIntensity ?: 0.5));
  _themeGrain.opacity = fallback || _incognito ? 0 : (float)(MAX(0.0, MIN(1.0, _space.themeGrain)) * kMaxGrainOpacity);
  [CATransaction commit];
}

- (void)setTheme:(NSArray<NSString*>*)colors intensity:(double)intensity forSpace:(ArcSpace*)space {
  space.themeColors = colors.count ? [colors subarrayWithRange:NSMakeRange(0, MIN(colors.count, (NSUInteger)3))] : nil;
  space.themeIntensity = intensity;
  if (space == _space) [self applyTheme];
  [self scheduleSave];
}

- (void)setIcon:(NSString*)emoji forSpace:(ArcSpace*)space {
  NSString* e = [emoji stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  if (e.length) e = [e substringWithRange:[e rangeOfComposedCharacterSequenceAtIndex:0]];  // one emoji/character
  space.iconEmoji = e.length ? e : nil;
  if (space.iconEmoji) space.iconSymbol = nil;  // one icon: an emoji or one of Arc's icons
  [self rebuildSpacePicker];
  [self scheduleSave];
}

// Theme editor: preset palettes or two custom colours, plus intensity. Changes preview live; Cancel reverts.
// MARK: Boosts (Arc: per-site colour, font, text size, case, zaps, custom CSS/JS). Stored in Boosts.json.
- (NSMutableArray<Boost*>*)boostList {
  if (!_boosts) _boosts = BoostStoreLoad(BoostStorePath(self.selfTestProfiles));
  return _boosts;
}
- (Boost*)boostForURL:(NSString*)url {
  Boost* best = nil;
  for (Boost* b in [self boostList])
    if ([b matchesURL:url] && (!best || b.host.length > best.host.length)) best = b;  // most specific host wins
  return best;
}
- (void)saveBoosts { BoostStoreSave([self boostList], BoostStorePath(self.selfTestProfiles)); }
- (void)applyBoostToBrowser:(int)browserId url:(NSString*)url {
  auto it = _browsers.find(browserId);
  if (it == _browsers.end()) return;
  Boost* b = [self boostForURL:url];
  static NSMutableSet* boosted;  // browsers that had a Boost, so removing one also cleans the page
  if (!boosted) boosted = [NSMutableSet set];
  if (!b && ![boosted containsObject:@(browserId)]) return;
  if (b) [boosted addObject:@(browserId)]; else [boosted removeObject:@(browserId)];
  CefRefPtr<CefFrame> f = it->second->GetMainFrame();
  f->ExecuteJavaScript(BoostApplyScript(b).UTF8String, f->GetURL(), 0);
}
// Chromium's own pages: NotArc's fixes so they act as Arc's do (app/app_strings.mm).
- (void)runChromePageScriptInBrowser:(int)browserId url:(const std::string&)url {
  std::string js = NotArcChromePageScript(url);
  auto it = _browsers.find(browserId);
  if (js.empty() || it == _browsers.end()) return;
  CefRefPtr<CefFrame> f = it->second->GetMainFrame();
  f->ExecuteJavaScript(js, f->GetURL(), 0);
}
- (void)applyBoostsEverywhere {
  for (auto& kv : _browsers) [self applyBoostToBrowser:kv.first url:[NSString stringWithUTF8String:MainFrameURL(kv.second).c_str()]];
  [self updateBoostIndicator];
}
- (Boost*)boostForCurrentSiteCreate:(BOOL)create {
  NSString* url = [self currentURL];
  NSString* host = BoostHostForURL(url);
  if (!host) return nil;
  for (Boost* b in [self boostList]) if ([b.host isEqualToString:host]) return b;
  if (!create) return [self boostForURL:url];
  Boost* b = [Boost new];
  b.host = host;
  [[self boostList] addObject:b];
  [self saveBoosts];
  return b;
}
- (void)boostChanged {
  [self saveBoosts];
  [self applyBoostsEverywhere];
}
// Whether the shown site has a Boost, and whether it's on. Arc shows it only in the site control center (its Boosts
// section with an on/off switch), never as a brush in the address pill (V74, Omar Nov 12).
- (void)updateBoostIndicator {
  Boost* b = _shown ? [self boostForURL:[self itemCurrentURL:_shown]] : nil;
  BOOL on = b && b.enabled;
  _boostIndicator = on ? @"on" : (b ? @"off" : @"none");
  [self layoutPillButtons];
  [self updatePillButtons];
}
// Arc's address pill shows only the site until the pointer is over it; then extensions, copy link and site controls
// appear at its right.
- (void)updatePillButtons {
  BOOL hover = ((SidebarPillView*)_addressPill).hovered || _pillButtonsForced;
  for (NSView* v in _addressPill.subviews)
    if (v.tag == 90) v.alphaValue = hover ? 1 : 0;
}
- (NSString*)pillButtonState {  // tests: how many site buttons show, out of how many
  NSUInteger shown = 0, all = 0;
  for (NSView* v in _addressPill.subviews)
    if (v.tag == 90 && !v.hidden) {
      ++all;
      if (v.alphaValue > 0.5) ++shown;
    }
  return [NSString stringWithFormat:@"%lu/%lu", (unsigned long)shown, (unsigned long)all];
}
- (NSUInteger)installedExtensionCountForTest { return [self installedExtensions].count; }
- (void)setPillHoveredForTest:(BOOL)hovered {
  _pillButtonsForced = hovered;
  [self updatePillButtons];
}
- (NSString*)boostIndicatorState { return _boostIndicator ?: @"none"; }  // tests
// Arc's shuffle: a random colour and font for the site.
- (IBAction)shuffleBoost:(id)sender {
  Boost* b = _boostEditing ?: [self boostForCurrentSiteCreate:YES];
  if (!b) { NSBeep(); return; }
  NSArray* fonts = @[ @"Georgia", @"Helvetica Neue", @"Avenir Next", @"Menlo", @"Futura", @"Arial Rounded MT Bold", @"Gill Sans" ];
  double old = b.hue;
  do { b.hue = arc4random_uniform(360); } while (fabs(b.hue - old) < 30);
  b.saturation = 0.6 + arc4random_uniform(41) / 100.0;
  b.colorStrength = 0.5 + arc4random_uniform(40) / 100.0;
  b.font = fonts[arc4random_uniform((uint32_t)fonts.count)];
  b.enabled = YES;
  [self boostChanged];
  [self refreshBoostPanel];
}

// Tests / scripting.
- (Boost*)setBoostForHost:(NSString*)host configure:(void (^)(Boost*))configure {
  Boost* b = nil;
  for (Boost* x in [self boostList]) if ([x.host isEqualToString:host]) b = x;
  if (!b) { b = [Boost new]; b.host = host; [[self boostList] addObject:b]; }
  if (configure) configure(b);
  [self boostChanged];
  return b;
}
- (void)deleteBoostForHost:(NSString*)host {
  NSMutableArray* list = [self boostList];
  for (Boost* b in [list copy]) if ([b.host isEqualToString:host]) [list removeObject:b];
  [self boostChanged];
}
- (NSUInteger)savedBoostCount { return BoostStoreLoad(BoostStorePath(self.selfTestProfiles)).count; }

- (IBAction)zapElements:(id)sender {
  auto it = _browsers.find(_shown.browserId);
  if (!_shown || it == _browsers.end() || !BoostHostForURL([self currentURL])) { NSBeep(); return; }
  _zapBrowser = _shown.browserId;
  CefRefPtr<CefFrame> f = it->second->GetMainFrame();
  f->ExecuteJavaScript(BoostZapModeScript().UTF8String, f->GetURL(), 0);
  [self showToast:@"Click an element to zap it, Option-click to zap all like it. Esc cancels." action:nil selector:nil];
}
- (void)handleZapSelector:(NSString*)selector browser:(int)browserId {
  if (!selector.length) return;  // cancelled
  ArcItem* item = [self itemForBrowserId:browserId];
  NSString* host = BoostHostForURL(item.url);
  if (!host) return;
  Boost* b = nil;
  for (Boost* x in [self boostList]) if ([x.host isEqualToString:host]) b = x;
  if (!b) { b = [Boost new]; b.host = host; [[self boostList] addObject:b]; }
  b.enabled = YES;
  if (![b.zaps containsObject:selector]) [b.zaps addObject:selector];
  [self boostChanged];
  [self refreshBoostPanel];
}
- (IBAction)toggleBoost:(id)sender {
  Boost* b = [self boostForCurrentSiteCreate:NO];
  if (!b) { NSBeep(); return; }
  b.enabled = !b.enabled;
  [self boostChanged];
  [self refreshBoostPanel];
}

// Editor: a floating panel, live preview on every change, like Arc's Boost editor shelf.
- (IBAction)editBoost:(id)sender {
  Boost* b = [self boostForCurrentSiteCreate:YES];
  if (!b) { NSBeep(); return; }
  _boostEditing = b;
  if (!_boostPanel) [self buildBoostPanel];
  [self refreshBoostPanel];
  NSRect wf = self.window.frame;
  [_boostPanel setFrameTopLeftPoint:NSMakePoint(NSMaxX(wf) - _boostPanel.frame.size.width - 24, NSMaxY(wf) - 60)];
  if (!self.selfTestProfiles) [_boostPanel orderFront:nil];
}
// Arc's Boost editor look: a compact rounded card (no title bar) with a header (name, Shuffle, menu, on/off),
// the colour wheel and Intensity slider on top, then font tiles, then text size, case, Zap and Code tiles.
// Colours come from NotArc's Arc palette and follow the window's light/dark appearance.
static NSArray<NSArray<NSString*>*>* BoostFontChoices() {
  // value ("" = the page's own font), short name
  return @[ @[ @"", @"Page" ], @[ @"-apple-system", @"System" ], @[ @"Georgia", @"Georgia" ], @[ @"Helvetica Neue", @"Helvetica" ],
            @[ @"Avenir Next", @"Avenir" ], @[ @"Menlo", @"Menlo" ], @[ @"Times New Roman", @"Times" ], @[ @"Futura", @"Futura" ],
            @[ @"Gill Sans", @"Gill Sans" ], @[ @"Arial Rounded MT Bold", @"Rounded" ] ];
}
static NSArray<NSNumber*>* BoostZoomSteps() { return @[ @0.8, @0.9, @1.0, @1.1, @1.25, @1.5, @1.75 ]; }
- (void)buildBoostPanel {
  const CGFloat W = 280, M = 12, H = 462;
  _boostControls = [NSMutableDictionary dictionary];
  _boostPanel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, W, H)
                                           styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                     NSWindowStyleMaskFullSizeContentView
                                             backing:NSBackingStoreBuffered defer:YES];
  _boostPanel.titlebarAppearsTransparent = YES;
  _boostPanel.titleVisibility = NSWindowTitleHidden;
  for (NSWindowButton wb : {NSWindowCloseButton, NSWindowMiniaturizeButton, NSWindowZoomButton})
    [_boostPanel standardWindowButton:wb].hidden = YES;
  _boostPanel.movableByWindowBackground = YES;
  _boostPanel.backgroundColor = NSColor.clearColor;
  _boostPanel.opaque = NO;
  _boostPanel.hasShadow = YES;
  _boostPanel.floatingPanel = YES;
  _boostPanel.releasedWhenClosed = NO;
  _boostPanel.hidesOnDeactivate = YES;
  NSVisualEffectView* card = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, W, H)];
  card.material = NSVisualEffectMaterialPopover;
  card.state = NSVisualEffectStateActive;
  card.wantsLayer = YES;
  card.layer.cornerRadius = 14;
  card.layer.masksToBounds = YES;
  card.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [_boostPanel.contentView addSubview:card];
  NSView* v = card;
  CGFloat y = H - 10;

  // Header: the site's name, Shuffle, a menu (original colours, delete), the on/off switch and close.
  y -= 28;
  NSView* header = [[NSView alloc] initWithFrame:NSMakeRect(M, y, W - 2 * M, 28)];
  header.identifier = @"header";
  [v addSubview:header];
  NSTextField* title = [NSTextField labelWithString:@""];
  title.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
  title.textColor = [NSColor.labelColor colorWithAlphaComponent:0.85];
  title.lineBreakMode = NSLineBreakByTruncatingTail;
  title.frame = NSMakeRect(2, 5, header.bounds.size.width - 136, 18);
  [header addSubview:title];
  _boostControls[@"title"] = title;
  NSButton* (^corner)(NSString*, NSString*, SEL) = ^NSButton*(NSString* sym, NSString* tip, SEL sel) {
    NSButton* bt = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:sym accessibilityDescription:tip] target:self action:sel];
    bt.bordered = NO;
    bt.toolTip = tip;
    bt.contentTintColor = NSColor.secondaryLabelColor;
    return bt;
  };
  NSButton* shuffle = corner(@"shuffle", @"Shuffle", @selector(shuffleBoost:));
  shuffle.frame = NSMakeRect(header.bounds.size.width - 130, 2, 26, 24);
  [header addSubview:shuffle];
  NSButton* more = corner(@"ellipsis.circle", @"More", @selector(showBoostMenu:));
  more.frame = NSMakeRect(header.bounds.size.width - 102, 2, 26, 24);
  [header addSubview:more];
  NSSwitch* on = [[NSSwitch alloc] initWithFrame:NSMakeRect(header.bounds.size.width - 72, 3, 40, 22)];
  on.controlSize = NSControlSizeSmall;
  on.target = self;
  on.action = @selector(boostControlChanged:);
  on.toolTip = @"Turn this Boost on or off";
  [header addSubview:on];
  _boostControls[@"enabled"] = on;
  NSButton* close = corner(@"xmark.circle.fill", @"Close", @selector(closeBoostPanel:));
  close.frame = NSMakeRect(header.bounds.size.width - 26, 2, 26, 24);
  [header addSubview:close];

  // Colour: the wheel (hue around, saturation toward the centre) and the Intensity slider.
  y -= 8 + 216 + 4 + 22;
  NSView* color = [[NSView alloc] initWithFrame:NSMakeRect(M, y, W - 2 * M, 216 + 4 + 22)];
  color.identifier = @"color";
  [v addSubview:color];
  BoostColorWheel* wheel = [[BoostColorWheel alloc] initWithFrame:NSMakeRect((color.bounds.size.width - 216) / 2, 26, 216, 216)];
  __weak MainWindowController* weakSelf = self;
  wheel.onChange = ^(BoostColorWheel* w, BOOL final) { [weakSelf boostWheelChanged:w final:final]; };
  [color addSubview:wheel];
  _boostWheel = wheel;
  NSButton* reset = corner(@"arrow.counterclockwise", @"Original colours", @selector(resetBoostColor:));
  reset.frame = NSMakeRect(0, 0, 24, 22);
  [color addSubview:reset];
  NSImageView* dim = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"sun.min" accessibilityDescription:nil]];
  dim.frame = NSMakeRect(30, 2, 18, 18);
  dim.contentTintColor = NSColor.tertiaryLabelColor;
  [color addSubview:dim];
  NSSlider* strength = [NSSlider sliderWithValue:0.6 minValue:0.1 maxValue:1 target:self action:@selector(boostControlChanged:)];
  strength.frame = NSMakeRect(52, 0, color.bounds.size.width - 52 - 26, 22);
  strength.continuous = YES;
  strength.controlSize = NSControlSizeSmall;
  strength.toolTip = @"Intensity";
  [color addSubview:strength];
  _boostControls[@"strength"] = strength;
  NSImageView* bright = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"sun.max.fill" accessibilityDescription:nil]];
  bright.frame = NSMakeRect(color.bounds.size.width - 20, 2, 18, 18);
  bright.contentTintColor = NSColor.tertiaryLabelColor;
  [color addSubview:bright];

  // Fonts: two rows of sample tiles.
  y -= 12 + 84;
  NSView* fonts = [[NSView alloc] initWithFrame:NSMakeRect(M, y, W - 2 * M, 84)];
  fonts.identifier = @"font";
  [v addSubview:fonts];
  NSArray* choices = BoostFontChoices();
  CGFloat tw = (fonts.bounds.size.width - 4 * 4) / 5;
  for (NSUInteger i = 0; i < choices.count; i++) {
    NSString* family = choices[i][0];
    BoostTile* t = [[BoostTile alloc] initWithFrame:NSMakeRect((i % 5) * (tw + 4), i < 5 ? 44 : 0, tw, 40)];
    t.title = @"Aa";
    NSFont* f = family.length && ![family hasPrefix:@"-"] ? [NSFont fontWithName:family size:16] : nil;
    t.titleFont = f ?: [NSFont systemFontOfSize:16 weight:i == 0 ? NSFontWeightRegular : NSFontWeightMedium];
    t.subtitle = choices[i][1];
    t.value = family;
    t.toolTip = i == 0 ? @"The page's own font" : choices[i][0];
    t.target = self;
    t.action = @selector(boostFontPicked:);
    [fonts addSubview:t];
    _boostControls[[@"font:" stringByAppendingString:choices[i][1]]] = t;
  }

  // Text size, case, Zap, Code.
  y -= 8 + 58;
  CGFloat qw = (W - 2 * M - 3 * 4) / 4;
  BoostTile* size = [[BoostTile alloc] initWithFrame:NSMakeRect(M, y, qw, 58)];
  size.identifier = @"size";
  size.subtitle = @"100%";
  size.toolTip = @"Change text size";
  [v addSubview:size];
  _boostControls[@"zoom"] = size;
  // A small A and a big A step the text size down and up; the percentage shows underneath.
  NSButton* smaller = corner(@"textformat.size.smaller", @"Smaller text", @selector(boostZoomStep:));
  smaller.tag = -1;
  smaller.frame = NSMakeRect(qw / 2 - 26, 22, 24, 26);
  [size addSubview:smaller];
  NSButton* bigger = corner(@"textformat.size.larger", @"Bigger text", @selector(boostZoomStep:));
  bigger.tag = 1;
  bigger.frame = NSMakeRect(qw / 2 + 2, 22, 24, 26);
  [size addSubview:bigger];
  for (NSButton* bt in @[ smaller, bigger ]) {
    bt.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:15 weight:NSFontWeightMedium];
    bt.contentTintColor = [NSColor.labelColor colorWithAlphaComponent:0.8];
  }
  BoostTile* tcase = [[BoostTile alloc] initWithFrame:NSMakeRect(M + (qw + 4), y, qw, 58)];
  tcase.identifier = @"case";
  tcase.titleFont = [NSFont systemFontOfSize:16 weight:NSFontWeightMedium];
  tcase.toolTip = @"Change text case";
  tcase.target = self;
  tcase.action = @selector(boostCaseCycled:);
  [v addSubview:tcase];
  _boostControls[@"case"] = tcase;
  BoostTile* zap = [[BoostTile alloc] initWithFrame:NSMakeRect(M + 2 * (qw + 4), y, qw, 58)];
  zap.identifier = @"zap";
  zap.symbolName = @"bolt.fill";
  zap.toolTip = @"Zap: click an element on the page to hide it (Option-click hides all like it)";
  zap.target = self;
  zap.action = @selector(boostZapTile:);
  [v addSubview:zap];
  _boostControls[@"zap"] = zap;
  BoostTile* code = [[BoostTile alloc] initWithFrame:NSMakeRect(M + 3 * (qw + 4), y, qw, 58)];
  code.identifier = @"code";
  code.symbolName = @"chevron.left.forwardslash.chevron.right";
  code.toolTip = @"Custom CSS and JavaScript for this site";
  code.target = self;
  code.action = @selector(boostCodeTile:);
  [v addSubview:code];
  _boostControls[@"code"] = code;
}
- (void)refreshBoostPanel {
  if (!_boostPanel || !_boostEditing) return;
  Boost* b = _boostEditing;
  _boostPanel.title = [NSString stringWithFormat:@"Boost: %@", b.host];
  ((NSTextField*)_boostControls[@"title"]).stringValue = b.host ?: @"";
  ((NSSwitch*)_boostControls[@"enabled"]).state = b.enabled ? NSControlStateValueOn : NSControlStateValueOff;
  [_boostWheel setHue:MAX(0, b.hue) saturation:b.saturation];
  _boostWheel.hasColor = b.hue >= 0;
  _boostWheel.intensity = b.colorStrength;
  ((NSSlider*)_boostControls[@"strength"]).doubleValue = b.colorStrength;
  for (NSArray* c in BoostFontChoices()) {
    BoostTile* t = (BoostTile*)_boostControls[[@"font:" stringByAppendingString:c[1]]];
    t.selected = [c[0] length] ? [b.font isEqualToString:c[0]] : b.font.length == 0;
  }
  BoostTile* size = (BoostTile*)_boostControls[@"zoom"];
  size.subtitle = [NSString stringWithFormat:@"%.0f%%", (b.textZoom > 0 ? b.textZoom : 1) * 100];
  BoostTile* tcase = (BoostTile*)_boostControls[@"case"];
  NSString* tt = b.textTransform;
  tcase.title = [tt isEqualToString:@"uppercase"] ? @"AA" : [tt isEqualToString:@"lowercase"] ? @"aa" : [tt isEqualToString:@"capitalize"] ? @"Aa Bb" : @"Aa";
  tcase.subtitle = [tt isEqualToString:@"uppercase"] ? @"Upper" : [tt isEqualToString:@"lowercase"] ? @"Lower" : [tt isEqualToString:@"capitalize"] ? @"Title" : @"Case";
  tcase.selected = tt.length > 0;
  BoostTile* zap = (BoostTile*)_boostControls[@"zap"];
  zap.subtitle = b.zaps.count ? [NSString stringWithFormat:@"%lu Zapped", (unsigned long)b.zaps.count] : @"Zap";
  BoostTile* code = (BoostTile*)_boostControls[@"code"];
  code.subtitle = b.css.length && b.js.length ? @"CSS + JS" : b.css.length ? @"CSS" : b.js.length ? @"JS" : @"Code";
  code.selected = b.css.length || b.js.length;
}
- (void)boostControlChanged:(id)sender {
  Boost* b = _boostEditing;
  if (!b) return;
  b.enabled = ((NSSwitch*)_boostControls[@"enabled"]).state == NSControlStateValueOn;
  b.colorStrength = ((NSSlider*)_boostControls[@"strength"]).doubleValue;
  _boostWheel.intensity = b.colorStrength;
  // While the slider is being dragged, only preview; save when it's let go.
  if (sender == _boostControls[@"strength"] && NSApp.currentEvent.type == NSEventTypeLeftMouseDragged) [self applyBoostsEverywhere];
  else [self boostChanged];
}
// Dragging the wheel previews live on the page; letting go (or a programmatic pick) saves.
- (void)boostWheelChanged:(BoostColorWheel*)wheel final:(BOOL)final {
  Boost* b = _boostEditing;
  if (!b) return;
  b.hue = wheel.hue;
  b.saturation = wheel.saturation;
  b.enabled = YES;
  ((NSSwitch*)_boostControls[@"enabled"]).state = NSControlStateValueOn;
  if (final) [self boostChanged]; else [self applyBoostsEverywhere];
}
- (IBAction)resetBoostColor:(id)sender {
  if (!_boostEditing) return;
  _boostEditing.hue = -1;
  [self boostChanged];
  [self refreshBoostPanel];
}
- (void)boostFontPicked:(BoostTile*)tile {
  if (!_boostEditing) return;
  _boostEditing.font = tile.value.length ? tile.value : nil;
  _boostEditing.enabled = YES;
  [self boostChanged];
  [self refreshBoostPanel];
}
- (void)boostZoomStep:(NSButton*)sender {
  Boost* b = _boostEditing;
  if (!b) return;
  NSArray* steps = BoostZoomSteps();
  NSUInteger i = 0;
  double best = 1e9;
  for (NSUInteger k = 0; k < steps.count; k++)
    if (fabs([steps[k] doubleValue] - b.textZoom) < best) best = fabs([steps[k] doubleValue] - b.textZoom), i = k;
  NSInteger n = MAX(0, MIN((NSInteger)steps.count - 1, (NSInteger)i + sender.tag));
  b.textZoom = [steps[(NSUInteger)n] doubleValue];
  [self boostChanged];
  [self refreshBoostPanel];
}
- (void)boostCaseCycled:(id)sender {
  Boost* b = _boostEditing;
  if (!b) return;
  NSArray* order = @[ @"", @"uppercase", @"lowercase", @"capitalize" ];
  NSUInteger i = [order indexOfObject:b.textTransform ?: @""];
  NSString* next = order[(i == NSNotFound ? 0 : i + 1) % order.count];
  b.textTransform = next.length ? next : nil;
  [self boostChanged];
  [self refreshBoostPanel];
}
- (void)popUpBoostMenu:(NSMenu*)menu from:(NSView*)view {
  if (self.selfTestProfiles) return;  // never block a test run on a menu
  [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, -4) inView:view];
}
- (void)boostZapTile:(BoostTile*)tile {
  if (!_boostEditing.zaps.count) { [self zapElements:tile]; return; }
  NSMenu* m = [NSMenu new];
  [m addItemWithTitle:@"Zap an Element" action:@selector(zapElements:) keyEquivalent:@""].target = self;
  [m addItemWithTitle:[NSString stringWithFormat:@"Clear Zaps (%lu)", (unsigned long)_boostEditing.zaps.count]
               action:@selector(clearZaps:) keyEquivalent:@""].target = self;
  [self popUpBoostMenu:m from:tile];
}
- (void)boostCodeTile:(BoostTile*)tile {
  NSMenu* m = [NSMenu new];
  [m addItemWithTitle:@"Edit CSS…" action:@selector(editBoostCSS:) keyEquivalent:@""].target = self;
  [m addItemWithTitle:@"Edit JavaScript…" action:@selector(editBoostJS:) keyEquivalent:@""].target = self;
  [self popUpBoostMenu:m from:tile];
}
- (void)showBoostMenu:(NSButton*)sender {
  NSMenu* m = [NSMenu new];
  [m addItemWithTitle:@"Shuffle" action:@selector(shuffleBoost:) keyEquivalent:@""].target = self;
  [m addItemWithTitle:@"Original Colours" action:@selector(resetBoostColor:) keyEquivalent:@""].target = self;
  [m addItem:NSMenuItem.separatorItem];
  [m addItemWithTitle:@"Delete Boost" action:@selector(deleteCurrentBoost:) keyEquivalent:@""].target = self;
  [self popUpBoostMenu:m from:sender];
}
- (IBAction)closeBoostPanel:(id)sender { [_boostPanel orderOut:nil]; }
// Tests.
- (BoostColorWheel*)boostColorWheel { return _boostWheel; }
- (Boost*)boostBeingEdited { return _boostEditing; }
- (void)setBoostIntensity:(double)value {
  ((NSSlider*)_boostControls[@"strength"]).doubleValue = value;
  [self boostControlChanged:_boostControls[@"strength"]];
}
- (BOOL)pickBoostFontTile:(NSString*)name {
  BoostTile* t = (BoostTile*)_boostControls[[@"font:" stringByAppendingString:name]];
  if (![t isKindOfClass:BoostTile.class]) return NO;
  [self boostFontPicked:t];
  return YES;
}
// The editor's sections, top to bottom then left to right (identifiers: header, color, font, size, case, zap, code).
- (NSArray<NSString*>*)boostPanelSections {
  NSMutableArray<NSView*>* found = [NSMutableArray array];
  NSMutableArray<NSView*>* stack = [NSMutableArray arrayWithObject:_boostPanel.contentView ?: [NSView new]];
  while (stack.count) {
    NSView* x = stack.lastObject;
    [stack removeLastObject];
    if (x.identifier.length && ![x.identifier hasPrefix:@"_"] && x != _boostPanel.contentView) [found addObject:x];
    [stack addObjectsFromArray:x.subviews];
  }
  [found sortUsingComparator:^NSComparisonResult(NSView* p, NSView* q) {
    NSRect a = [p convertRect:p.bounds toView:nil], c = [q convertRect:q.bounds toView:nil];
    if (fabs(NSMaxY(a) - NSMaxY(c)) > 1) return NSMaxY(a) > NSMaxY(c) ? NSOrderedAscending : NSOrderedDescending;
    return NSMinX(a) < NSMinX(c) ? NSOrderedAscending : NSOrderedDescending;
  }];
  NSMutableArray* ids = [NSMutableArray array];
  for (NSView* x in found) [ids addObject:x.identifier];
  return ids;
}
- (IBAction)clearZaps:(id)sender {
  [_boostEditing.zaps removeAllObjects];
  [self boostChanged];
  [self refreshBoostPanel];
}
- (void)editBoostCode:(BOOL)js {
  Boost* b = _boostEditing ?: [self boostForCurrentSiteCreate:YES];
  if (!b) return;
  ArcAlert* a = [ArcAlert new];
  a.messageText = js ? [NSString stringWithFormat:@"JavaScript for %@", b.host] : [NSString stringWithFormat:@"CSS for %@", b.host];
  a.informativeText = js ? @"Runs on every page of this site after it loads." : @"Added to every page of this site.";
  NSScrollView* sv = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 420, 220)];
  sv.hasVerticalScroller = YES;
  NSTextView* tv = [[NSTextView alloc] initWithFrame:sv.bounds];
  tv.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
  tv.automaticQuoteSubstitutionEnabled = NO;
  tv.automaticDashSubstitutionEnabled = NO;
  tv.string = (js ? b.js : b.css) ?: @"";
  sv.documentView = tv;
  a.accessoryView = sv;
  [a addButtonWithTitle:@"Save"];
  [a addButtonWithTitle:@"Cancel"];
  [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
    if (r != NSAlertFirstButtonReturn) return;
    if (js) b.js = tv.string; else b.css = tv.string;
    b.enabled = YES;
    [self boostChanged];
    [self refreshBoostPanel];
  }];
}
- (IBAction)editBoostCSS:(id)sender { [self editBoostCode:NO]; }
- (IBAction)editBoostJS:(id)sender { [self editBoostCode:YES]; }
- (IBAction)deleteCurrentBoost:(id)sender {
  Boost* b = _boostEditing ?: [self boostForCurrentSiteCreate:NO];
  if (!b) return;
  [[self boostList] removeObject:b];
  _boostEditing = nil;
  [_boostPanel orderOut:nil];
  [self boostChanged];
}

- (void)setThemeGrain:(double)grain forSpace:(ArcSpace*)space {
  space.themeGrain = MAX(0.0, MIN(1.0, grain));
  if (space == _space) [self applyTheme];
  [self scheduleSave];
}
- (float)themeGrainOpacity { return _themeView.hidden ? 0 : _themeGrain.opacity; }  // tests

// Visual parity V52: Arc's theme picker drops from the Space title as a popover; every change applies at once.
- (IBAction)editThemeColor:(id)sender {
  ArcSpace* space = _space;
  if (!space) return;
  [_themePopover close];
  ThemePickerController* picker = [[ThemePickerController alloc] initWithColors:space.themeColors
                                                                      intensity:space.themeIntensity
                                                                          grain:space.themeGrain
                                                                         scheme:space.colorScheme ?: @"auto"];
  __weak MainWindowController* weakSelf = self;
  picker.themeChanged = ^(NSArray<NSString*>* colors, double intensity, double grain) {
    [weakSelf setTheme:colors intensity:intensity forSpace:space];
    [weakSelf setThemeGrain:grain forSpace:space];
  };
  picker.schemeChanged = ^(NSString* scheme) { [weakSelf setColorScheme:scheme forSpace:space]; };
  NSPopover* pop = [NSPopover new];
  pop.contentViewController = picker;
  pop.behavior = NSPopoverBehaviorTransient;
  pop.animates = !ReduceMotion() && !self.selfTestProfiles;
  _themePopover = pop;
  NSView* anchor = _spaceHeader.hidden || _spaceHeader.alphaValue < 0.5 ? _sidebar : _spaceHeader;
  NSRect at = anchor == _spaceHeader ? anchor.bounds : NSMakeRect(20, NSHeight(_sidebar.bounds) - 60, 40, 20);
  BOOL wasKey = self.window.isKeyWindow;
  [pop showRelativeToRect:at ofView:anchor preferredEdge:NSRectEdgeMaxX];
  if (self.window.alphaValue < 0.05) picker.view.window.alphaValue = self.window.alphaValue;  // hidden test window
  // The page keeps the keyboard (and Chromium its focus): the picker only takes clicks and drags.
  if (wasKey && !self.window.isKeyWindow) [self.window makeKeyWindow];
}
- (ThemePickerController*)themePickerForTest {
  return [_themePopover.contentViewController isKindOfClass:ThemePickerController.class]
             ? (ThemePickerController*)_themePopover.contentViewController : nil;
}
- (BOOL)themePickerShown { return _themePopover.isShown; }
- (void)closeThemePicker {
  [_themePopover close];
  _themePopover = nil;
}

- (IBAction)changeSpaceIcon:(id)sender {
  ArcSpace* space = _space;
  if (!space) return;
  [_spaceIconPopover close];
  SpaceIconPicker* picker = [SpaceIconPicker new];
  picker.owner = self;
  picker.space = space;
  picker.emojiTab = space.iconEmoji.length > 0;  // Arc opens on the kind of icon the Space has
  NSPopover* pop = [NSPopover new];
  pop.behavior = NSPopoverBehaviorTransient;
  pop.contentViewController = picker;
  pop.contentSize = NSMakeSize(kIconPickerW, kIconPickerH);
  _spaceIconPopover = pop;
  // Under the Space's icon at the start of its title (Arc); the Space's own dot when the title is hidden.
  NSView* anchor = _spaceHeader;
  NSRect at = NSMakeRect(4, 0, 22, NSHeight(_spaceHeader.bounds));
  if (_spaceHeader.hidden || !_spaceHeader.window) {
    for (NSButton* d in _spaceIcons.subviews)
      if (d.tag == (NSInteger)[_spaces indexOfObject:space]) {
        anchor = d;
        at = d.bounds;
      }
  }
  if (anchor.window) [pop showRelativeToRect:at ofView:anchor preferredEdge:NSRectEdgeMinY];
}
- (NSPopover*)spaceIconPickerForTest { return _spaceIconPopover.shown ? _spaceIconPopover : nil; }
- (NSView*)spaceHeaderViewForTest { return _spaceHeader; }
- (NSTextField*)spaceHeaderTitleForTest { return _spaceHeaderTitle; }
- (void)setIconSymbol:(NSString*)symbol forSpace:(ArcSpace*)space {
  if (!space) return;
  space.iconSymbol = symbol.length ? symbol : nil;
  if (space.iconSymbol) space.iconEmoji = nil;
  [self rebuildSpacePicker];
  [self scheduleSave];
}

// Arc slides the sidebar sideways when switching Spaces (next Space comes in from the right), and the page card
// "pops" (a quick scale-in) when its contents change. Both are skipped when Reduce Motion is on.
static int gReduceMotionForTest = -1;
void SetReduceMotionForTest(int on) { gReduceMotionForTest = on; }
BOOL NotArcReduceMotion(void) {
  if (gReduceMotionForTest >= 0) return gReduceMotionForTest == 1;
  return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
}
static BOOL ReduceMotion() { return NotArcReduceMotion(); }
// Visual parity V55: the Space's sidebar pages in with a little spring overshoot (Arc's pager), and the window's theme
// colours cross-fade from the old Space to the new one.
static CAMediaTimingFunction* SpringTiming() {  // overshoots a touch past the end, then settles
  return [CAMediaTimingFunction functionWithControlPoints:0.25 :1.18 :0.45 :1.0];
}
- (void)slideSidebarFromRight:(BOOL)fromRight {
  _lastSpaceSlide = ReduceMotion() ? @"none" : (fromRight ? @"right" : @"left");
  if (ReduceMotion()) return;
  _sidebarScroll.wantsLayer = YES;
  CATransition* t = [CATransition animation];
  t.type = kCATransitionPush;
  t.subtype = fromRight ? kCATransitionFromRight : kCATransitionFromLeft;
  t.duration = 0.34;
  t.timingFunction = SpringTiming();
  [_sidebarScroll.layer addAnimation:t forKey:@"spaceSlide"];
  [_spaceHeader.layer ?: (_spaceHeader.wantsLayer = YES, _spaceHeader.layer) addAnimation:[t copy] forKey:@"spaceSlide"];
}
- (void)crossFadeThemeFrom:(NSArray*)oldColors opacity:(float)oldOpacity wasHidden:(BOOL)wasHidden {
  if (ReduceMotion() || _themeView.hidden) return;
  CABasicAnimation* c = [CABasicAnimation animationWithKeyPath:@"colors"];
  c.fromValue = wasHidden || !oldColors.count ? _themeGradient.colors : oldColors;
  c.toValue = _themeGradient.colors;
  CABasicAnimation* o = [CABasicAnimation animationWithKeyPath:@"opacity"];
  o.fromValue = @(wasHidden ? 0.0f : oldOpacity);
  o.toValue = @(_themeGradient.opacity);
  CAAnimationGroup* g = [CAAnimationGroup animation];
  g.animations = @[ c, o ];
  g.duration = 0.3;
  g.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
  [_themeGradient addAnimation:g forKey:@"themeFade"];
}
- (NSString*)spaceSwitchMotion {  // tests (V55)
  CATransition* t = (CATransition*)([_sidebarScroll.layer animationForKey:kCATransition]  // transitions live under this key
                                        ?: [_sidebarScroll.layer animationForKey:@"spaceSlide"]);
  float p[2] = {0, 0};
  [t.timingFunction getControlPointAtIndex:1 values:p];
  return [NSString stringWithFormat:@"push=%d spring=%d crossfade=%d", [t.type isEqual:kCATransitionPush], p[1] > 1.0f,
                                    [_themeGradient animationForKey:@"themeFade"] != nil];
}
- (void)popPageCard {
  if (ReduceMotion() || _sidebar.hidden) return;
  ++_cardPops;
  CABasicAnimation* a = [CABasicAnimation animationWithKeyPath:@"opacity"];
  a.fromValue = @0.85;
  a.toValue = @1.0;
  a.duration = 0.18;
  [_content.layer addAnimation:a forKey:@"pop"];
  CASpringAnimation* sc = [CASpringAnimation animationWithKeyPath:@"transform.scale"];
  sc.fromValue = @0.985;
  sc.toValue = @1.0;
  sc.damping = 18;
  sc.stiffness = 300;
  sc.duration = sc.settlingDuration;
  [_content.layer addAnimation:sc forKey:@"popScale"];
}
- (NSString*)lastSpaceSlide { return _lastSpaceSlide ?: @""; }
- (NSUInteger)cardPopCount { return _cardPops; }

- (void)switchToSpace:(ArcSpace*)space {
  [self hideLibrary];
  _todayHeaderHovered = NO;  // the Library closes when you pick a Space, as with Back
  if (!space || space == _space) return;
  [_extensionPopup closeBecause:@"space"];  // the popup runs in the old Space's profile
  NSUInteger from = _space ? [_spaces indexOfObject:_space] : 0, to = [_spaces indexOfObject:space];
  [self slideSidebarFromRight:to > from];
  NSArray* oldColors = _themeGradient.colors;
  float oldOpacity = _themeGradient.opacity;
  BOOL themeWasHidden = _themeView.hidden;
  _space = space;
  _splitItems = nil;
  [_spacePicker selectItemAtIndex:[_spaces indexOfObject:space]];
  [self reloadSidebar];
  [self applyTheme];
  [self crossFadeThemeFrom:oldColors opacity:oldOpacity wasHidden:themeWasHidden];
  [self rebuildSpaceBar];
  [self updateSpaceHeader];
  [self scheduleSave];
  ArcItem* first = [self lastShownInSpace:_space];
  if (first) [self showItem:first];
  else {
    _shown = nil;
    [self layoutPanes];
  }
}

- (void)selectSpaceAtIndex:(NSUInteger)index {
  if (index < _spaces.count) [self switchToSpace:_spaces[index]];
}

- (NSArray<ArcSpace*>*)spaces { return _spaces; }
- (ArcSpace*)currentSpace { return _space; }

// A new Space shares the current Space's profile, so it starts signed in to the same accounts
// (and shows the same Favorites), like Arc's default.
- (ArcSpace*)createSpaceNamed:(NSString*)name {
  ArcSpace* space = [ArcSpace new];
  space.spaceID = NSUUID.UUID.UUIDString;
  space.title = name.length ? name : @"New Space";
  space.profileDirectory = _space.profileDirectory ?: @"Default";
  space.pinned = NewSection(@"Pinned");
  space.unpinned = NewSection(@"Today");
  for (ArcSpace* s in _spaces)
    if ([s.profileDirectory isEqualToString:space.profileDirectory] && s.favorites) space.favorites = s.favorites;
  NSUInteger at = _space ? [_spaces indexOfObject:_space] + 1 : _spaces.count;
  [_spaces insertObject:space atIndex:at];
  [self rebuildSpacePicker];
  [self switchToSpace:space];
  [self scheduleSave];
  return space;
}

- (void)renameSpace:(ArcSpace*)space to:(NSString*)name {
  if (!space || !name.length) return;
  space.title = name;
  [self rebuildSpacePicker];
  [self scheduleSave];
}

// Deleting a Space archives its Today and Pinned tabs (nothing is lost) and closes their web views.
- (BOOL)deleteSpace:(ArcSpace*)space {
  if (!space || _spaces.count < 2) return NO;
  NSUInteger index = [_spaces indexOfObject:space];
  if (index == NSNotFound) return NO;
  NSMutableArray<ArcItem*>* owned = [NSMutableArray array];
  NSMutableArray<ArcItem*>* stack = [NSMutableArray arrayWithObjects:space.pinned, space.unpinned, nil];
  while (stack.count) {
    ArcItem* item = stack.lastObject;
    [stack removeLastObject];
    if (item.url.length) [owned addObject:item];
    [stack addObjectsFromArray:item.children];
  }
  for (ArcItem* item in owned) {
    [self archiveItem:item space:space reason:@"spaceDeleted"];
    [self unloadItem:item];
  }
  [_spaces removeObjectAtIndex:index];
  if (space == _space) {
    _space = nil;
    _shown = nil;
    [self rebuildSpacePicker];
    [self switchToSpace:_spaces[MIN(index, _spaces.count - 1)]];
  } else {
    [self rebuildSpacePicker];
  }
  [self scheduleSave];
  return YES;
}

- (void)moveSpace:(ArcSpace*)space by:(NSInteger)delta {
  NSInteger from = [_spaces indexOfObject:space];
  NSInteger to = from + delta;
  if (from == NSNotFound || to < 0 || to >= (NSInteger)_spaces.count) return;
  [_spaces removeObjectAtIndex:from];
  [_spaces insertObject:space atIndex:to];
  [self rebuildSpacePicker];
  [self scheduleSave];
}

- (NSString*)askForSpaceName:(NSString*)message initial:(NSString*)initial {
  ArcAlert* alert = [ArcAlert new];
  alert.messageText = message;
  [alert addButtonWithTitle:@"OK"];
  [alert addButtonWithTitle:@"Cancel"];
  NSTextField* field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)];
  field.stringValue = initial ?: @"";
  alert.accessoryView = field;
  alert.window.initialFirstResponder = field;
  if ([alert runModal] != NSAlertFirstButtonReturn) return nil;
  return [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
}

// Visual parity V54: Arc makes a Space from one card: icon and name, profile, and a theme colour.
static NSArray<NSString*>* NewSpaceSwatches() {
  return @[ @"", @"#F29BBB", @"#A6729D", @"#F25E6B", @"#FF3C19", @"#F2D66D", @"#73E59C", @"#7EB8D6", @"#66678A" ];
}
// Arc (arc-parity 4, shots/arc/4/new-space-form-*.png): New Space turns the sidebar into a "Create a Space" panel:
// a short title and line, the name field with an icon well at its left, the profile row, "Choose a Theme", and at the
// bottom "Create Space" (dimmed until there's a name) over "Cancel". Return creates, Esc cancels.
static NSView* NewSpaceRow(NSRect frame, BOOL dark, CGFloat alpha) {
  NSView* row = [[NSView alloc] initWithFrame:frame];
  row.wantsLayer = YES;
  row.layer.cornerRadius = 8;
  row.layer.backgroundColor = (dark ? [NSColor colorWithWhite:0 alpha:alpha] : [NSColor colorWithWhite:1 alpha:alpha]).CGColor;
  return row;
}
static NSColor* NewSpaceCreateColor(BOOL dark, BOOL enabled) {
  NSColor* c = dark ? [NSColor colorWithSRGBRed:0.26 green:0.31 blue:0.93 alpha:1]
                    : [NSColor colorWithSRGBRed:0.36 green:0.42 blue:0.96 alpha:1];
  return enabled ? c : [c colorWithAlphaComponent:0.55];
}
- (IBAction)newSpace:(id)sender {
  if (_newSpacePanel && !_newSpacePanel.hidden) {
    [self.window makeFirstResponder:_newSpaceFields[@"name"]];
    return;
  }
  if ([self sidebarCollapsed]) [self toggleSidebar:nil];
  [self hideLibrary];
  [_newSpacePanel removeFromSuperview];
  BOOL dark = IsDark(_sidebar);
  NSColor* text = dark ? NSColor.whiteColor : NSColor.blackColor;
  CGFloat W = NSWidth(_sidebar.bounds) - 16;
  NewSpacePanelView* panel = [[NewSpacePanelView alloc] initWithFrame:NSMakeRect(8, 42, W, 600)];
  panel.autoresizingMask = NSViewWidthSizable;
  CGFloat y = 30;
  NSImageView* art = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"rectangle.on.rectangle.angled"
                                                                   accessibilityDescription:nil]];
  art.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:34 weight:NSFontWeightRegular];
  art.contentTintColor = [text colorWithAlphaComponent:0.55];
  art.frame = NSMakeRect((W - 60) / 2, y, 60, 46);
  art.autoresizingMask = NSViewMinXMargin | NSViewMaxXMargin;
  y += 58;
  NSTextField* title = [NSTextField labelWithString:@"Create a Space"];
  title.font = [NSFont systemFontOfSize:17 weight:NSFontWeightSemibold];
  title.textColor = text;
  title.alignment = NSTextAlignmentCenter;
  title.frame = NSMakeRect(0, y, W, 22);
  title.autoresizingMask = NSViewWidthSizable;
  y += 30;
  NSTextField* sub = [NSTextField wrappingLabelWithString:@"Separate your tabs for life, work, projects, and more."];
  sub.font = [NSFont systemFontOfSize:14];
  sub.textColor = [text colorWithAlphaComponent:0.85];
  sub.alignment = NSTextAlignmentCenter;
  sub.frame = NSMakeRect(10, y, W - 20, 40);
  sub.autoresizingMask = NSViewWidthSizable;
  y += 58;
  NSView* field = NewSpaceRow(NSMakeRect(6, y, W - 12, 34), dark, dark ? 0.45 : 0.85);
  field.autoresizingMask = NSViewWidthSizable;
  NSTextField* emoji = [NSTextField textFieldWithString:@""];
  emoji.placeholderString = @"+";
  emoji.font = [NSFont systemFontOfSize:13];
  emoji.alignment = NSTextAlignmentCenter;
  emoji.bezeled = NO;
  emoji.drawsBackground = NO;
  emoji.focusRingType = NSFocusRingTypeNone;
  emoji.frame = NSMakeRect(7, 7, 20, 20);
  emoji.wantsLayer = YES;
  emoji.layer.cornerRadius = 4;
  emoji.layer.borderWidth = 1;
  emoji.layer.borderColor = [text colorWithAlphaComponent:0.35].CGColor;
  emoji.toolTip = @"Space icon: type or paste an emoji (Ctrl+Cmd+Space)";
  NSTextField* name = [NSTextField textFieldWithString:@""];
  name.placeholderString = @"Space name...";
  name.font = [NSFont systemFontOfSize:14];
  name.bezeled = NO;
  name.drawsBackground = NO;
  name.focusRingType = NSFocusRingTypeNone;
  name.textColor = text;
  name.frame = NSMakeRect(34, 8, W - 12 - 42, 19);
  name.autoresizingMask = NSViewWidthSizable;
  name.delegate = self;
  [field addSubview:emoji];
  [field addSubview:name];
  y += 42;
  NSView* profileRow = NewSpaceRow(NSMakeRect(6, y, W - 12, 35), dark, dark ? 0.2 : 0.35);
  profileRow.autoresizingMask = NSViewWidthSizable;
  NSImageView* face = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"face.smiling"
                                                                    accessibilityDescription:nil]];
  face.contentTintColor = text;
  face.frame = NSMakeRect(8, 9, 16, 16);
  NSTextField* profileLabel = [NSTextField labelWithString:@"Profile"];
  profileLabel.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
  profileLabel.textColor = text;
  profileLabel.frame = NSMakeRect(31, 9, 50, 17);
  NSPopUpButton* profile = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(82, 5, W - 12 - 90, 24) pullsDown:NO];
  profile.controlSize = NSControlSizeSmall;
  profile.font = [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold];
  profile.autoresizingMask = NSViewWidthSizable;
  for (NSString* dir in [self profileDirectories]) {
    [profile addItemWithTitle:[self nameOfProfile:dir]];
    profile.lastItem.representedObject = dir;
  }
  [profile.menu addItem:NSMenuItem.separatorItem];
  [profile addItemWithTitle:@"New Profile for This Space"];
  profile.lastItem.representedObject = @"";
  NSUInteger mine = [[self profileDirectories] indexOfObject:_space.profileDirectory ?: @"Default"];
  if (mine != NSNotFound) [profile selectItemAtIndex:(NSInteger)mine];
  for (NSView* v in @[ face, profileLabel, profile ]) [profileRow addSubview:v];
  y += 43;
  NSView* themeRow = NewSpaceRow(NSMakeRect(6, y, W - 12, 36), dark, dark ? 0.2 : 0.35);
  themeRow.autoresizingMask = NSViewWidthSizable;
  NSButton* themeButton = [NSButton buttonWithTitle:@"Choose a Theme" target:self action:@selector(newSpaceThemeClicked:)];
  themeButton.bordered = NO;
  themeButton.image = [NSImage imageWithSystemSymbolName:@"paintbrush.pointed" accessibilityDescription:nil];
  themeButton.imagePosition = NSImageLeading;
  themeButton.imageHugsTitle = YES;
  themeButton.alignment = NSTextAlignmentLeft;
  themeButton.contentTintColor = text;
  themeButton.attributedTitle = [[NSAttributedString alloc]
      initWithString:@"  Choose a Theme"
          attributes:@{NSFontAttributeName : [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold],
                       NSForegroundColorAttributeName : text}];
  themeButton.frame = NSMakeRect(6, 6, W - 24, 24);
  [themeRow addSubview:themeButton];
  // The colours, shown under "Choose a Theme" once it's clicked.
  NSView* swatchRow = [[NSView alloc] initWithFrame:NSMakeRect(6, y + 42, W - 12, 26)];
  swatchRow.hidden = YES;
  NSMutableArray* swatches = [NSMutableArray array];
  NSArray* hexes = NewSpaceSwatches();
  CGFloat step = MIN(24.0, (W - 12) / hexes.count);
  for (NSUInteger i = 0; i < hexes.count; ++i) {
    NSButton* b = [NSButton buttonWithTitle:@"" target:self action:@selector(newSpaceSwatchClicked:)];
    b.bordered = NO;
    b.tag = (NSInteger)i;
    b.wantsLayer = YES;
    b.layer.cornerRadius = 9;
    b.layer.backgroundColor = i ? ColorFromHex(hexes[i]).CGColor : NSColor.clearColor.CGColor;
    b.layer.borderColor = [NSColor colorWithWhite:0.5 alpha:0.5].CGColor;
    b.layer.borderWidth = i ? 0 : 1;  // the first one is "no colour" (the default theme)
    b.toolTip = i ? hexes[i] : @"Default";
    b.frame = NSMakeRect(2 + i * step, 4, 18, 18);
    [swatches addObject:b];
    [swatchRow addSubview:b];
  }
  NSButton* create = [NSButton buttonWithTitle:@"Create Space" target:self action:@selector(newSpaceCreateClicked:)];
  create.bordered = NO;
  create.wantsLayer = YES;
  create.layer.cornerRadius = 8;
  create.frame = NSMakeRect(6, 0, W - 12, 37);  // placed from the bottom in layoutNewSpacePanel
  create.autoresizingMask = NSViewWidthSizable;
  NSButton* cancel = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(newSpaceCancelClicked:)];
  cancel.bordered = NO;
  cancel.attributedTitle = [[NSAttributedString alloc]
      initWithString:@"Cancel"
          attributes:@{NSFontAttributeName : [NSFont systemFontOfSize:12 weight:NSFontWeightMedium],
                       NSForegroundColorAttributeName : [text colorWithAlphaComponent:0.75]}];
  cancel.frame = NSMakeRect(6, 0, W - 12, 20);
  cancel.autoresizingMask = NSViewWidthSizable;
  for (NSView* v in @[ art, title, sub, field, profileRow, themeRow, swatchRow, create, cancel ]) [panel addSubview:v];
  panel.identifier = @"NewSpacePanel";
  [_sidebar addSubview:panel];
  _newSpacePanel = panel;
  _newSpaceFields = @{
    @"emoji" : emoji, @"name" : name, @"profile" : profile, @"swatches" : swatches, @"title" : title, @"subtitle" : sub,
    @"field" : field, @"profileRow" : profileRow, @"profileLabel" : profileLabel, @"theme" : themeButton,
    @"themeRow" : themeRow, @"swatchRow" : swatchRow, @"create" : create, @"cancel" : cancel, @"dark" : @(dark)
  };
  _newSpaceSwatch = 0;
  [self newSpaceSwatchClicked:swatches.firstObject];
  [self layoutSidebar];
  [self layoutNewSpacePanel];
  [self updateNewSpaceCreateButton];
  [self.window makeFirstResponder:name];
}
- (void)layoutNewSpacePanel {
  CGFloat H = NSHeight(_newSpacePanel.bounds);
  NSButton* create = _newSpaceFields[@"create"];
  NSButton* cancel = _newSpaceFields[@"cancel"];
  [create setFrameOrigin:NSMakePoint(6, H - 70)];
  [cancel setFrameOrigin:NSMakePoint(6, H - 26)];
}
- (void)updateNewSpaceCreateButton {
  NSButton* create = _newSpaceFields[@"create"];
  if (!create) return;
  BOOL dark = [_newSpaceFields[@"dark"] boolValue];
  NSString* name = [((NSTextField*)_newSpaceFields[@"name"]).stringValue
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
  create.enabled = name.length > 0;
  create.layer.backgroundColor = NewSpaceCreateColor(dark, create.enabled).CGColor;
  create.attributedTitle = [[NSAttributedString alloc]
      initWithString:@"Create Space"
          attributes:@{NSFontAttributeName : [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold],
                       NSForegroundColorAttributeName : [NSColor colorWithWhite:1 alpha:create.enabled ? 1 : 0.6]}];
}
- (void)newSpaceThemeClicked:(id)sender {
  NSView* row = _newSpaceFields[@"swatchRow"];
  row.hidden = !row.hidden;
}
- (void)newSpaceCreateClicked:(id)sender { [self finishNewSpace:YES]; }
- (void)newSpaceCancelClicked:(id)sender { [self finishNewSpace:NO]; }
- (void)finishNewSpace:(BOOL)create {
  if (!_newSpacePanel || _newSpacePanel.hidden) return;
  if (create && ![_newSpaceFields[@"create"] isEnabled]) {
    NSBeep();
    return;
  }
  if (create) [self createSpaceFromCard];
  [_newSpacePanel removeFromSuperview];
  _newSpacePanel = nil;
  _newSpaceFields = nil;
  [self layoutSidebar];
  [self updateFavoritesGrid];
}
- (void)newSpaceSwatchClicked:(NSButton*)sender {
  _newSpaceSwatch = (NSUInteger)sender.tag;
  for (NSButton* b in _newSpaceFields[@"swatches"]) {
    BOOL on = b.tag == sender.tag;
    b.layer.borderWidth = on ? 2.5 : (b.tag ? 0 : 1);
    b.layer.borderColor = on ? NSColor.controlAccentColor.CGColor : [NSColor colorWithWhite:0.5 alpha:0.5].CGColor;
  }
}
- (ArcSpace*)createSpaceFromCard {
  NSString* name = [((NSTextField*)_newSpaceFields[@"name"]).stringValue
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
  NSString* emoji = ((NSTextField*)_newSpaceFields[@"emoji"]).stringValue;
  NSString* dir = ((NSPopUpButton*)_newSpaceFields[@"profile"]).selectedItem.representedObject;
  NSString* hex = NewSpaceSwatches()[MIN(_newSpaceSwatch, NewSpaceSwatches().count - 1)];
  ArcSpace* space = [self createSpaceNamed:name];
  if (emoji.length) [self setIcon:emoji forSpace:space];
  if ([dir isEqual:@""]) dir = [self createProfileNamed:space.title];
  if (dir.length && ![dir isEqual:space.profileDirectory]) [self assignSpace:space toProfile:dir];
  if (hex.length) [self setTheme:@[ hex ] intensity:0.6 forSpace:space];
  return space;
}
// Tests (V54): the card's parts, and filling it as a person would.
- (NSString*)newSpaceCardLook {
  return [NSString stringWithFormat:@"card=%d emoji=%d name=%d profiles=%ld swatches=%lu",
                                    _newSpacePanel && !_newSpacePanel.hidden,
                                    _newSpaceFields[@"emoji"] != nil, _newSpaceFields[@"name"] != nil,
                                    (long)((NSPopUpButton*)_newSpaceFields[@"profile"]).numberOfItems,
                                    (unsigned long)[_newSpaceFields[@"swatches"] count]];
}
- (NSDictionary*)newSpacePanelFactsForTest {
  BOOL shown = _newSpacePanel && !_newSpacePanel.hidden;
  NSMutableDictionary* f = [@{
    @"shown" : @(shown), @"listHidden" : @(_sidebarScroll.hidden && _favGrid.hidden && _spaceHeader.alphaValue < 0.5),
    @"addressHidden" : @(_addressPill.hidden)
  } mutableCopy];
  if (!shown) return f;
  NSDictionary* d = _newSpaceFields;
  f[@"inSidebar"] = @([_newSpacePanel isDescendantOf:_sidebar] && NSHeight(_newSpacePanel.frame) > 300 &&
                      _newSpacePanel.window == self.window);
  f[@"title"] = ((NSTextField*)d[@"title"]).stringValue;
  f[@"subtitle"] = ((NSTextField*)d[@"subtitle"]).stringValue;
  f[@"placeholder"] = ((NSTextField*)d[@"name"]).placeholderString ?: @"";
  f[@"createTitle"] = ((NSButton*)d[@"create"]).attributedTitle.string;
  f[@"cancelTitle"] = ((NSButton*)d[@"cancel"]).attributedTitle.string;
  f[@"createEnabled"] = @([d[@"create"] isEnabled]);
  f[@"iconWell"] = @([d[@"emoji"] isDescendantOf:d[@"field"]] && NSMinX(((NSView*)d[@"emoji"]).frame) <
                                                                    NSMinX(((NSView*)d[@"name"]).frame));
  f[@"profileLabel"] = ((NSTextField*)d[@"profileLabel"]).stringValue;
  f[@"profileTitle"] = ((NSPopUpButton*)d[@"profile"]).titleOfSelectedItem ?: @"";
  f[@"themeTitle"] = [((NSButton*)d[@"theme"]).attributedTitle.string
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
  CGFloat yt = NSMinY([d[@"title"] frame]), yf = NSMinY([d[@"field"] frame]), yp = NSMinY([d[@"profileRow"] frame]),
          yh = NSMinY([d[@"themeRow"] frame]), yc = NSMinY([d[@"create"] frame]), yx = NSMinY([d[@"cancel"] frame]);
  f[@"order"] = @(yt < yf && yf < yp && yp < yh && yh + 100 < yc && yc < yx &&
                  NSMaxY([d[@"cancel"] frame]) <= NSHeight(_newSpacePanel.bounds));
  f[@"frames"] = [NSString stringWithFormat:@"title=%.0f field=%.0f profile=%.0f theme=%.0f create=%.0f cancel=%.0f H=%.0f", yt,
                                            yf, yp, yh, yc, yx, NSHeight(_newSpacePanel.bounds)];
  return f;
}
- (void)typeNewSpaceNameForTest:(NSString*)name {
  ((NSTextField*)_newSpaceFields[@"name"]).stringValue = name;
  [self updateNewSpaceCreateButton];
}
- (void)finishNewSpaceForTest:(BOOL)create { [self finishNewSpace:create]; }
- (void)fillNewSpaceCard:(NSString*)name emoji:(NSString*)emoji swatch:(NSUInteger)swatch {
  ((NSTextField*)_newSpaceFields[@"name"]).stringValue = name ?: @"";
  ((NSTextField*)_newSpaceFields[@"emoji"]).stringValue = emoji ?: @"";
  NSArray* sw = _newSpaceFields[@"swatches"];
  if (swatch < sw.count) [self newSpaceSwatchClicked:sw[swatch]];
  [self updateNewSpaceCreateButton];
}

// Arc renames a Space in place: its title in the sidebar turns into a field with the name selected.
- (IBAction)renameCurrentSpace:(id)sender {
  if (_spaceTitleEditor) return;  // already editing
  BOOL wasHidden = _spaceHeader.hidden;  // a hidden title shows while it's renamed
  if (wasHidden) [self applySpaceHeader:YES];
  _spaceHeader.alphaValue = 1;
  ArcSpace* space = _space;
  NSTextField* f = _spaceHeaderTitle;
  _spaceTitleEditor = [SpaceTitleEditor new];
  __weak MainWindowController* weakSelf = self;
  _spaceTitleEditor.finish = ^(NSString* name) {
    MainWindowController* me = weakSelf;
    if (!me) return;
    f.editable = f.selectable = NO;
    f.delegate = nil;
    me->_spaceTitleEditor = nil;
    [me showSpaceTitleEditing:NO];
    if (wasHidden) [me applySpaceHeader:SettingBool(kSettingShowSpaceHeader)];
    NSString* trimmed = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (trimmed.length && ![trimmed isEqualToString:space.title])
      [me renameSpace:space to:trimmed];
    else
      [me updateSpaceHeader];
  };
  f.delegate = _spaceTitleEditor;
  f.stringValue = space.title ?: @"";
  f.editable = f.selectable = YES;
  f.focusRingType = NSFocusRingTypeNone;
  [self.window makeFirstResponder:f];
  // Arc (shots/arc/4/rename-space-*): the caret at the start of the name, the row filled (black 5% / white 10%,
  // rounded 8), and "Done" (11 pt semibold, grey) at its right end in place of the "..." button.
  f.currentEditor.selectedRange = NSMakeRange(0, 0);
  [self showSpaceTitleEditing:YES];
}
- (void)showSpaceTitleEditing:(BOOL)on {
  _spaceHeader.wantsLayer = YES;
  if (!_spaceTitleDone) {
    NSButton* d = [NSButton buttonWithTitle:@"Done" target:self action:@selector(finishSpaceTitleEditing:)];
    d.bordered = NO;
    NSColor* grey = [NSColor colorWithName:nil dynamicProvider:^NSColor*(NSAppearance* ap) {
      BOOL dark = [ap bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] ==
                  NSAppearanceNameDarkAqua;
      return [NSColor colorWithWhite:dark ? 1 : 0 alpha:dark ? 0.62 : 0.55];
    }];
    d.attributedTitle = [[NSAttributedString alloc]
        initWithString:@"Done"
            attributes:@{NSFontAttributeName : [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold],
                         NSForegroundColorAttributeName : grey}];
    [d sizeToFit];
    d.autoresizingMask = NSViewMinXMargin;
    _spaceTitleDone = d;
    [_spaceHeader addSubview:d];
  }
  NSRect hb = _spaceHeader.bounds;
  _spaceTitleDone.frame = NSMakeRect(NSMaxX(hb) - 6 - NSWidth(_spaceTitleDone.frame),
                                     round(NSMidY(hb) - NSHeight(_spaceTitleDone.frame) / 2),
                                     NSWidth(_spaceTitleDone.frame), NSHeight(_spaceTitleDone.frame));
  _spaceTitleDone.hidden = !on;
  ((SpaceHeaderView*)_spaceHeader).reveal.hidden = on;
  BOOL dark = IsDark(_spaceHeader);
  _spaceHeader.layer.cornerRadius = 8;
  _spaceHeader.layer.backgroundColor =
      on ? [NSColor colorWithWhite:dark ? 1 : 0 alpha:dark ? 0.10 : 0.05].CGColor : NSColor.clearColor.CGColor;
}
- (IBAction)finishSpaceTitleEditing:(id)sender { [self.window makeFirstResponder:nil]; }
- (NSButton*)spaceTitleDoneForTest { return _spaceTitleDone.hidden ? nil : _spaceTitleDone; }
- (CGFloat)spaceTitleFillAlphaForTest {
  return _spaceHeader.layer.backgroundColor ? CGColorGetAlpha(_spaceHeader.layer.backgroundColor) : 0;
}
- (BOOL)spaceTitleEditingForTest { return _spaceTitleEditor != nil && _spaceHeaderTitle.currentEditor != nil; }
- (NSTextView*)spaceTitleEditorForTest { return (NSTextView*)_spaceHeaderTitle.currentEditor; }

// Arc's words (Arc 1.x strings, shots/arc/4/delete-space-confirm-*): "Delete your “<name>” Space?" / "This will archive all the tabs and folders inside it."
- (ArcAlert*)deleteSpaceAlert:(ArcSpace*)space {
  ArcAlert* alert = [ArcAlert new];
  alert.messageText = [NSString stringWithFormat:@"Delete your \u201c%@\u201d Space?", space.title.length ? space.title : @"Space"];
  alert.informativeText = @"This will archive all the tabs and folders inside it.";
  [alert addButtonWithTitle:@"Delete"];
  [alert addButtonWithTitle:@"Cancel"];
  alert.buttons.firstObject.hasDestructiveAction = YES;
  return alert;
}

- (IBAction)deleteCurrentSpace:(id)sender {
  if (_spaces.count < 2) {
    NSBeep();
    return;
  }
  ArcAlert* alert = [self deleteSpaceAlert:_space];
  if ([alert runModal] == NSAlertFirstButtonReturn) [self deleteSpace:_space];
}

- (IBAction)moveSpaceUp:(id)sender { [self moveSpace:_space by:-1]; }
- (IBAction)moveSpaceDown:(id)sender { [self moveSpace:_space by:1]; }
- (IBAction)nextSpace:(id)sender {
  if (_spaces.count) [self selectSpaceAtIndex:([_spaces indexOfObject:_space] + 1) % _spaces.count];
}
- (IBAction)previousSpace:(id)sender {
  if (_spaces.count) [self selectSpaceAtIndex:([_spaces indexOfObject:_space] + _spaces.count - 1) % _spaces.count];
}
- (IBAction)selectSpaceFromMenu:(NSMenuItem*)sender { [self selectSpaceAtIndex:sender.tag]; }

#pragma mark Arc shortcuts

// Visual parity V66: Cmd+S slides the sidebar out to the left (or back in) while the page card grows into the room
// it leaves (or shrinks back), both on a spring. Nothing moves with Reduce Motion.
- (IBAction)toggleSidebar:(id)sender {
  if (_sidebarPeeking) [self endSidebarPeek];
  BOOL hiding = !_sidebar.hidden;
  NSRect oldCard = _content.frame;
  CALayer* ghost = nil;
  if (hiding && !ReduceMotion() && self.window.contentView.layer) {  // a picture of the sidebar slides out
    NSBitmapImageRep* rep = [_sidebar bitmapImageRepForCachingDisplayInRect:_sidebar.bounds];
    if (rep) {
      [_sidebar cacheDisplayInRect:_sidebar.bounds toBitmapImageRep:rep];
      ghost = [CALayer layer];
      ghost.frame = _sidebar.frame;
      ghost.contents = (__bridge id)rep.CGImage;
      ghost.contentsScale = self.window.backingScaleFactor;
      ghost.zPosition = 10;
    }
  }
  _sidebar.hidden = !_sidebar.hidden;
  [self layoutContentArea];
  [self positionWindowButtons];
  [self updateEdgeStrip];
  [self saveSidebarHidden];
  _lastSidebarMotion = @"none";
  if (ReduceMotion()) return;
  CASpringAnimation* (^spring)(NSString*, id, id) = ^CASpringAnimation*(NSString* key, id from, id to) {
    CASpringAnimation* a = [CASpringAnimation animationWithKeyPath:key];
    a.fromValue = from;
    a.toValue = to;
    a.damping = 26;
    a.stiffness = 260;
    a.mass = 1;
    a.duration = a.settlingDuration;
    return a;
  };
  CGFloat w = NSWidth(_sidebar.frame) ?: _sidebarWidth;
  BOOL slid = NO;
  if (ghost) {
    [self.window.contentView.layer addSublayer:ghost];
    CASpringAnimation* out = spring(@"transform.translation.x", @0, @(-w));
    out.removedOnCompletion = NO;
    out.fillMode = kCAFillModeForwards;
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{ [ghost removeFromSuperlayer]; }];
    [ghost addAnimation:out forKey:@"sidebarOut"];
    [CATransaction commit];
    slid = YES;
  } else if (!hiding) {
    _sidebar.wantsLayer = YES;
    [_sidebar.layer addAnimation:spring(@"transform.translation.x", @(-w), @0) forKey:@"sidebarIn"];
    slid = YES;
  }
  // The card: from its old place and size to the new one (the page itself is laid out at the end size already).
  NSRect newCard = _content.frame;
  if (_content.layer && NSWidth(newCard) > 0) {
    CGFloat sx = NSWidth(oldCard) / NSWidth(newCard);
    CGFloat dx = NSMinX(oldCard) - NSMinX(newCard) + (NSWidth(oldCard) - NSWidth(newCard)) / 2;
    CATransform3D from = CATransform3DScale(CATransform3DMakeTranslation(dx, 0, 0), sx, NSHeight(oldCard) / MAX(1, NSHeight(newCard)), 1);
    [_content.layer addAnimation:spring(@"transform", [NSValue valueWithCATransform3D:from],
                                        [NSValue valueWithCATransform3D:CATransform3DIdentity]) forKey:@"cardGrow"];
  }
  _lastSidebarMotion = [NSString stringWithFormat:@"slide=%d card=%d", slid, [_content.layer animationForKey:@"cardGrow"] != nil];
}
- (NSString*)lastSidebarMotion { return _lastSidebarMotion ?: @""; }  // tests (V66)
- (NSString*)sidebarRowMotion { return ((SidebarOutlineView*)_outline).lastRowMotion; }  // tests (V65)
// The sidebar takes no room: hidden, or only floating over the page.
- (BOOL)sidebarCollapsed { return _sidebar.hidden || _sidebarPeeking; }

// Arc: with the sidebar hidden, moving the pointer to the window's left edge slides it in as a floating panel over
// the page (rounded, with a shadow, in the Space's colour); moving away slides it out again.
- (void)updateEdgeStrip {
  NSView* root = self.window.contentView;
  BOOL want = _sidebar.hidden && !_sidebarPeeking && !_focusMode && !_pageFullscreen;  // a full-screen video: no peek
  if (!_edgeStrip) {
    _edgeStrip = [[NSView alloc] initWithFrame:NSZeroRect];
    _edgeStrip.autoresizingMask = NSViewHeightSizable;
    _edgeTracker = [HoverTracker new];
    __weak MainWindowController* weakSelf = self;
    _edgeTracker.entered = ^{  // only for the window in front (the strip may sit in its own panel, never key)
      MainWindowController* me = weakSelf;
      if (me.window.isKeyWindow) [me beginSidebarPeek];
    };
    [_edgeStrip addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                            options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInActiveApp |
                                                                    NSTrackingInVisibleRect
                                                              owner:_edgeTracker
                                                           userInfo:nil]];
  }
  _edgeStrip.frame = NSMakeRect(0, 0, 6, root.bounds.size.height);
  if (ChromePagesEnabled() && NSMinX(_content.frame) < 6) {
    // Chrome-style pages are windows above this one; when the page reaches the left edge (full screen, Arc), the
    // strip gets a sliver of a window of its own above them, or the edge could never be hovered.
    if (!_edgePanel) {
      _edgePanel = [[UnconstrainedPanel alloc] initWithContentRect:NSZeroRect
                                              styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
      _edgePanel.opaque = NO;
      _edgePanel.backgroundColor = [NSColor colorWithWhite:0 alpha:1.0 / 255];  // not clear: it has to catch the pointer
      _edgePanel.hasShadow = NO;
      _edgePanel.releasedWhenClosed = NO;
      _edgePanel.becomesKeyOnlyIfNeeded = YES;
      _edgePanel.contentView = [[NSView alloc] initWithFrame:NSZeroRect];
    }
    if (want) {
      [_edgePanel setFrame:[self.window convertRectToScreen:_edgeStrip.frame] display:NO];
      _edgeStrip.frame = _edgePanel.contentView.bounds;
      if (_edgeStrip.superview != _edgePanel.contentView) [_edgePanel.contentView addSubview:_edgeStrip];
      if (_edgePanel.parentWindow) [self.window removeChildWindow:_edgePanel];
      [self.window addChildWindow:_edgePanel ordered:NSWindowAbove];  // the last child added: above the pages
    } else {
      [_edgeStrip removeFromSuperview];
      if (_edgePanel.parentWindow) [self.window removeChildWindow:_edgePanel];
      [_edgePanel orderOut:nil];
    }
    return;
  }
  if (_edgePanel.parentWindow) [self.window removeChildWindow:_edgePanel];
  [_edgePanel orderOut:nil];
  if (want && _edgeStrip.superview != root) [root addSubview:_edgeStrip positioned:NSWindowAbove relativeTo:nil];
  if (!want) [_edgeStrip removeFromSuperview];
}
- (void)beginSidebarPeek {
  if (!_sidebar.hidden || _sidebarPeeking || _focusMode) return;
  _sidebarPeeking = YES;
  [_edgeStrip removeFromSuperview];
  if (_edgePanel.parentWindow) [self.window removeChildWindow:_edgePanel];
  [_edgePanel orderOut:nil];
  NSView* root = self.window.contentView;
  CGFloat H = root.bounds.size.height;
  [_sidebar removeFromSuperview];
  _sidebar.wantsLayer = YES;
  if (ChromePagesEnabled()) {
    // Chrome-style pages are windows of their own over this one: the floating sidebar gets a window above them
    // (in this window's view it was under the page, so it couldn't be seen or clicked).
    const CGFloat pad = 24;  // room for its shadow
    if (!_peekPanel) {
      _peekPanel = [[UnconstrainedPanel alloc] initWithContentRect:NSZeroRect
                                              styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
      _peekPanel.opaque = NO;
      _peekPanel.backgroundColor = NSColor.clearColor;
      _peekPanel.hasShadow = NO;
      _peekPanel.releasedWhenClosed = NO;
      _peekPanel.becomesKeyOnlyIfNeeded = YES;
      _peekPanel.acceptsMouseMovedEvents = YES;
      _peekPanel.contentView = [[NSView alloc] initWithFrame:NSZeroRect];
    }
    NSRect inWindow = NSMakeRect(6 - pad, 6 - pad, _sidebarWidth + 2 * pad, H - 12 + 2 * pad);
    [_peekPanel setFrame:[self.window convertRectToScreen:inWindow] display:NO];
    [_peekPanel.contentView addSubview:_sidebar];
    _sidebar.frame = NSMakeRect(pad, pad, _sidebarWidth, H - 12);
    [self placePeekWindowButtons:NSMakePoint(6 - pad, 6 - pad)];
    _peekButtons.hidden = [self inNativeFullScreen];  // full screen: macOS shows them only with the menu bar
    if (_peekPanel.parentWindow) [self.window removeChildWindow:_peekPanel];
    [self.window addChildWindow:_peekPanel ordered:NSWindowAbove];  // the last child added: above the pages
  } else {
    [root addSubview:_sidebar positioned:NSWindowAbove relativeTo:nil];  // above the page card
    _sidebar.frame = NSMakeRect(6, 6, _sidebarWidth, H - 12);
  }
  NSColor* bg = _space.themeColors.count ? ColorFromHex(_space.themeColors.firstObject) : nil;
  if (!bg) bg = IsDark(root) ? ColorFromHex(@"#120C39") : [NSColor colorWithSRGBRed:0.93 green:0.92 blue:0.97 alpha:1];
  _sidebar.layer.backgroundColor = bg.CGColor;
  _sidebar.layer.cornerRadius = 10;
  _sidebar.layer.borderWidth = 1;
  _sidebar.layer.borderColor = [NSColor colorWithWhite:IsDark(root) ? 1 : 0 alpha:0.10].CGColor;
  _sidebar.shadow = [NSShadow new];
  _sidebar.layer.shadowColor = NSColor.blackColor.CGColor;
  _sidebar.layer.shadowOpacity = 0.35;
  _sidebar.layer.shadowRadius = 18;
  _sidebar.layer.shadowOffset = CGSizeMake(0, -4);
  _sidebar.layer.masksToBounds = NO;
  _sidebar.hidden = NO;
  [self layoutSidebar];
  [self positionWindowButtons];
  if (!ReduceMotion()) {
    CABasicAnimation* slide = [CABasicAnimation animationWithKeyPath:@"transform.translation.x"];
    slide.fromValue = @(-(_sidebarWidth + 12));
    slide.toValue = @0;
    slide.duration = 0.22;
    slide.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.2 :0.9 :0.3 :1];
    [_sidebar.layer addAnimation:slide forKey:@"peekIn"];
  }
  if (!_peekTracker) {
    _peekTracker = [HoverTracker new];
    __weak MainWindowController* weakSelf = self;
    _peekTracker.exited = ^{
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        MainWindowController* me = weakSelf;
        if (!me || !me->_sidebarPeeking) return;
        if (![me pointIsOverPeek:NSEvent.mouseLocation] && !me->_commandBar.isVisible) [me endSidebarPeek];
      });
    };
  }
  if (_peekArea) [_sidebar removeTrackingArea:_peekArea];
  _peekArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                           options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
                                             owner:_peekTracker
                                          userInfo:nil];
  [_sidebar addTrackingArea:_peekArea];
}
// Arc's floating sidebar has the window's buttons in its top row. With Chrome-style pages it's a window of its own that
// covers this window's buttons, so it shows its own, in the same spots, acting on this window. `origin`: the floating
// window's bottom left in this window's coordinates. Called after the real buttons are placed for the peek.
- (void)placePeekWindowButtons:(NSPoint)origin {
  NSWindow* win = self.window;
  if (!_peekButtons) {
    _peekButtons = [[PeekWindowButtons alloc] initWithFrame:NSZeroRect];
    NSWindowButton kinds[3] = {NSWindowCloseButton, NSWindowMiniaturizeButton, NSWindowZoomButton};
    SEL acts[3] = {@selector(performClose:), @selector(performMiniaturize:), @selector(performZoom:)};
    for (int i = 0; i < 3; ++i) {
      NSButton* b = [NSWindow standardWindowButton:kinds[i] forStyleMask:win.styleMask];
      b.target = win;
      b.action = acts[i];
      b.tag = 900 + i;
      [_peekButtons addSubview:b];
    }
  }
  [_peekButtons removeFromSuperview];
  [self layoutSidebar];
  [self positionWindowButtons];
  NSRect all = NSZeroRect;
  NSRect frames[3];
  NSWindowButton kinds[3] = {NSWindowCloseButton, NSWindowMiniaturizeButton, NSWindowZoomButton};
  for (int i = 0; i < 3; ++i) {
    NSButton* real = [win standardWindowButton:kinds[i]];
    frames[i] = real.superview ? [real convertRect:real.bounds toView:nil] : NSZeroRect;
    frames[i].origin.x -= origin.x;
    frames[i].origin.y -= origin.y;
    all = i ? NSUnionRect(all, frames[i]) : frames[i];
  }
  all = NSInsetRect(all, -2, -2);
  _peekButtons.frame = all;
  for (int i = 0; i < 3; ++i) {
    NSButton* b = [_peekButtons viewWithTag:900 + i];
    b.frame = NSOffsetRect(frames[i], -NSMinX(all), -NSMinY(all));
  }
  ((PeekWindowButtons*)_peekButtons).pointerInside = NO;
  [_peekPanel.contentView addSubview:_peekButtons positioned:NSWindowAbove relativeTo:nil];
}
- (void)endSidebarPeek {
  if (!_sidebarPeeking) return;
  _sidebarPeeking = NO;
  if (_peekArea) [_sidebar removeTrackingArea:_peekArea];
  _peekArea = nil;
  _sidebar.hidden = YES;
  if (_peekPanel && _sidebar.window == _peekPanel) {  // back into this window, under the page card as at launch
    [_sidebar removeFromSuperview];
    [self.window.contentView addSubview:_sidebar positioned:NSWindowBelow relativeTo:_content];
    [self.window removeChildWindow:_peekPanel];
    [_peekPanel orderOut:nil];
  }
  _sidebar.layer.backgroundColor = nil;
  _sidebar.layer.cornerRadius = 0;
  _sidebar.layer.borderWidth = 0;
  _sidebar.layer.shadowOpacity = 0;
  _sidebar.shadow = nil;
  _sidebar.frame = NSMakeRect(0, 0, _sidebarWidth, self.window.contentView.bounds.size.height);
  [self layoutSidebar];
  [self positionWindowButtons];
  [self updateEdgeStrip];
}
// Arc: with the sidebar hidden, the pointer at the window's far left edge slides it out; moving off it hides it again.
// Watches pointer moves in this window and its page windows (a strip view's tracking area never fired over a
// Chrome-style page, which is a window of its own covering the edge).
- (void)startPointerMonitor {
  if (_pointerMonitor) return;
  self.window.acceptsMouseMovedEvents = YES;
  __weak MainWindowController* weakSelf = self;
  _pointerMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskMouseMoved | NSEventMaskLeftMouseDragged
                                                          handler:^NSEvent*(NSEvent* e) {
                                                            [weakSelf pointerMoved:e];
                                                            return e;
                                                          }];
}
- (void)stopPointerMonitor {
  if (_pointerMonitor) [NSEvent removeMonitor:_pointerMonitor];
  _pointerMonitor = nil;
}
- (BOOL)ownsWindow:(NSWindow*)w {
  for (NSWindow* p = w; p; p = p.parentWindow)
    if (p == self.window) return YES;
  return NO;
}
- (BOOL)pointIsOverPeek:(NSPoint)screen {
  NSRect r = [_sidebar.window convertRectToScreen:[_sidebar convertRect:_sidebar.bounds toView:nil]];
  return NSPointInRect(screen, NSInsetRect(r, -8, -8));
}
- (void)pointerMoved:(NSEvent*)e {
  if (!_sidebar.hidden && !_sidebarPeeking) return;  // docked: nothing to do
  if (_focusMode || ![self ownsWindow:e.window]) return;
  NSPoint p = [e.window convertPointToScreen:e.locationInWindow];
  NSRect f = self.window.frame;
  if (!_sidebarPeeking) {
    if (p.x <= NSMinX(f) + 6 && p.x >= NSMinX(f) - 1 && p.y >= NSMinY(f) && p.y <= NSMaxY(f)) [self beginSidebarPeek];
    return;
  }
  if ([self pointIsOverPeek:p] || _commandBar.isVisible) { _peekLeavePending = NO; return; }
  if (_peekLeavePending) return;
  _peekLeavePending = YES;  // a moment's grace, as Arc: crossing the gap back doesn't drop it
  __weak MainWindowController* weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    MainWindowController* me = weakSelf;
    if (!me || !me->_peekLeavePending) return;
    me->_peekLeavePending = NO;
    if (me->_sidebarPeeking) [me endSidebarPeek];
  });
}

// Hidden or docked is kept per window: the main window's in the settings, the others' in Windows.json.
- (void)saveSidebarHidden {
  if (_restoringWindowState || _focusMode) return;  // focus mode hides it for a while; that isn't the choice
  if ([self isMainWindowController]) SettingSetBool(@"sidebarHidden", _sidebar.hidden);
  else [MainWindowController saveWindowState];
}
- (void)applySavedSidebarHidden:(BOOL)hidden {
  if (hidden == [self sidebarCollapsed]) return;
  _restoringWindowState = YES;
  if (_sidebarPeeking) [self endSidebarPeek];
  _sidebar.hidden = hidden;
  [self layoutContentArea];
  [self positionWindowButtons];
  [self updateEdgeStrip];
  _restoringWindowState = NO;
}

- (NSString*)sidebarPeekState {  // tests (V23)
  return [NSString stringWithFormat:@"peeking=%d strip=%d floating=%d radius=%.0f shadow=%.2f cardFull=%d", _sidebarPeeking,
                                    _edgeStrip.superview != nil, _sidebarPeeking && !_sidebar.hidden, _sidebar.layer.cornerRadius,
                                    _sidebar.layer.shadowOpacity, NSMinX(_content.frame) <= kCardInsetSide + 0.5];
}
- (void)beginSidebarPeekForTest { [self beginSidebarPeek]; }
- (void)setNativeFullScreenForTest:(BOOL)on {
  _testNativeFullScreen = on;
  [self layoutContentArea];
  [self positionWindowButtons];
}
static NSString* HexOfColor(NSColor* c, NSAppearance* look) {
  __block NSString* out = @"";
  [(look ?: NSAppearance.currentDrawingAppearance) performAsCurrentDrawingAppearance:^{
    NSColor* r = [c colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    if (r) out = [NSString stringWithFormat:@"%02x%02x%02x", (int)lround(r.redComponent * 255), (int)lround(r.greenComponent * 255),
                                            (int)lround(r.blueComponent * 255)];
  }];
  return out;
}
static NSString* HexOfCGColor(CGColorRef c) {
  NSColor* n = c ? [[NSColor colorWithCGColor:c] colorUsingColorSpace:NSColorSpace.sRGBColorSpace] : nil;
  return n ? [NSString stringWithFormat:@"%02x%02x%02x", (int)lround(n.redComponent * 255), (int)lround(n.greenComponent * 255),
                                        (int)lround(n.blueComponent * 255)]
           : @"";
}
- (NSDictionary*)toolbarLookForTest {
  NSMutableDictionary* d = [NSMutableDictionary dictionary];
  NSView* root = self.window.contentView;
  [_toolbar displayIfNeeded];
  d[@"bounds"] = [NSValue valueWithRect:root.bounds];
  d[@"bar"] = [NSValue valueWithRect:[_toolbar convertRect:_toolbar.bounds toView:nil]];
  d[@"page"] = [NSValue valueWithRect:_content.frame];
  d[@"url"] = _shown ? ([self itemCurrentURL:_shown] ?: @"") : @"";
  NSMutableArray* btns = [NSMutableArray array];
  NSMutableArray* sorted = [NSMutableArray array];
  for (NSView* v in _toolbar.subviews)
    if ([v isKindOfClass:NSButton.class] && !v.hidden) [sorted addObject:v];
  [sorted sortUsingComparator:^NSComparisonResult(NSView* a, NSView* b) { return [@(NSMinX(a.frame)) compare:@(NSMinX(b.frame))]; }];
  for (NSButton* b in sorted)
    [btns addObject:@{@"action" : NSStringFromSelector(b.action) ?: @"", @"frame" : [NSValue valueWithRect:[b convertRect:b.bounds toView:nil]]}];
  d[@"buttons"] = btns;
  if (_toolbarDomain) {
    d[@"domain"] = _toolbarDomain.stringValue ?: @"";
    NSRect f = [_toolbarDomain convertRect:_toolbarDomain.bounds toView:nil];
    NSSize fit = _toolbarDomain.attributedStringValue.size;  // the text itself, centred in its field
    d[@"domainFrame"] = [NSValue valueWithRect:NSMakeRect(NSMidX(f) - fit.width / 2, NSMinY(f), fit.width, NSHeight(f))];
    d[@"domainInk"] = HexOfColor(_toolbarDomain.textColor, _toolbar.effectiveAppearance);
    d[@"iconFrame"] = [NSValue valueWithRect:[_toolbarLinkIcon convertRect:_toolbarLinkIcon.bounds toView:nil]];
  } else {
    d[@"domain"] = _address.stringValue ?: @"";
  }
  __block NSString* bar = @"";
  [_toolbar.effectiveAppearance performAsCurrentDrawingAppearance:^{ bar = HexOfCGColor(_toolbar.layer.backgroundColor); }];
  d[@"barColor"] = bar;
  d[@"lineColor"] = _toolbarLine ? HexOfCGColor(_toolbarLine.layer.backgroundColor) : @"";
  d[@"pillHidden"] = @(_addressPill.hidden || _addressPill.alphaValue < 0.01);
  d[@"navHidden"] = @(_navBack.hidden && _navForward.hidden && _navReload.hidden);
  d[@"toggleHidden"] = @(_navToggle.hidden || _sidebarNav.hidden);
  d[@"contentTop"] = @(NSHeight(_sidebar.bounds) - NSMaxY(_spaceHeader.frame));
  return d;
}
+ (NSArray<MainWindowController*>*)allWindowControllersForTest { return gWindows ? [gWindows copy] : @[]; }
- (NSString*)sidebarAddressPlaceholder {
  if (_addressPillText.stringValue.length) return @"";
  NSString* p = _addressPillText.placeholderAttributedString.string ?: @"";
  p = [p stringByReplacingOccurrencesOfString:@"\uFFFC" withString:@""];  // the magnifier
  return [p stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
}
- (BOOL)isIncognito { return _incognito; }
- (NSDictionary*)incognitoLookForTest {
  NSArray* colors = _themeGradient.colors;
  return @{
    @"frameColor" : colors.count && !_themeView.hidden ? HexOfCGColor((__bridge CGColorRef)colors.firstObject) : @"",
    @"frameCover" : @(_themeView.hidden ? 0 : _themeGradient.opacity),
    @"cardFill" : HexOfCGColor(_content.layer.backgroundColor),
    @"appearance" : self.window.appearance.name ?: @"",
    @"title" : _spaceHeader.hidden ? @"" : (_space.title ?: @""),
    @"favorites" : @(!_favGrid.hidden),
    @"pinned" : @([_outline rowForItem:_space.pinned] >= 0),
  };
}
- (BOOL)shownTabUsesIncognitoContextForTest {
  MainWindowController* main = gMainWindow ?: self;
  auto it = _browsers.find(_shown.browserId);
  if (it == _browsers.end() || !main->_incognitoContext) return NO;
  return it->second->GetHost()->GetRequestContext()->IsSame(main->_incognitoContext);
}
- (BOOL)incognitoContextAliveForTest { return (gMainWindow ?: self)->_incognitoContext != nullptr; }
- (NSWindow*)edgeStripWindowForTest { return _edgeStrip.window; }
- (CGFloat)sidebarPeekInsetForTest { return NSMinX([_sidebar convertRect:_sidebar.bounds toView:nil]); }
- (void)endSidebarPeekForTest { [self endSidebarPeek]; }

// Page area = window minus the sidebar (if shown) minus the toolbar (if shown).
- (void)layoutContentArea {
  NSRect b = self.window.contentView.bounds;
  CGFloat x = [self sidebarCollapsed] ? 0 : _sidebarWidth;
  BOOL bar = SettingBool(kSettingShowToolbar) && !_focusMode && !_pageFullscreen;
  BOOL barChanged = _toolbar.hidden == bar;
  _toolbar.hidden = !bar;
  // Card insets; with no sidebar (and in focus mode) the page fills the window, as in Arc.
  // Arc 1.169: with the sidebar hidden the card keeps an even margin all round (kCardInsetSide); only focus mode
  // lets the page fill the window.
  // Arc 1.177 in macOS full screen with the sidebar hidden: the page fills the screen edge to edge, no card.
  BOOL card = !_focusMode && !_pageFullscreen && !([self inNativeFullScreen] && [self sidebarCollapsed]),
       alone = [self sidebarCollapsed];
  [self updateEdgeStrip];
  CGFloat left = card && alone ? kCardInsetSide : 0, right = card ? kCardInsetSide : 0,
          bottom = card ? (alone ? kCardInsetSide : kCardInsetBottom) : 0;
  CGFloat topInset = card ? (alone ? kCardInsetSide : kCardInsetTop) : 0;
  NSRect whole = NSMakeRect(x + left, bottom, b.size.width - x - left - right, b.size.height - topInset - bottom);
  CGFloat top = bar ? kToolbarHeight : 0;
  // The toolbar is the card's top: the card's top corners are its, the page keeps the bottom ones.
  _toolbar.frame = NSMakeRect(NSMinX(whole), NSMaxY(whole) - kToolbarHeight, NSWidth(whole), kToolbarHeight);
  _toolbar.layer.cornerRadius = card ? kCardRadius : 0;
  [self layoutToolbarControls];
  _content.layer.cornerRadius = card ? kCardRadius : 0;
  _content.layer.maskedCorners = bar ? kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner
                                     : kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner | kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
  _content.frame = NSMakeRect(NSMinX(whole), NSMinY(whole), NSWidth(whole), NSHeight(whole) - top);
  _pageCardFullFrame = _content.frame;
  if (_pageDropSide > 0) {
    NSRect pane = [self pageDropPaneRectForSide:_pageDropSide - 1];
    NSRect keep = _pageCardFullFrame;
    const CGFloat gap = 10;
    switch (_pageDropSide - 1) {
      case 0: keep.size.width = NSMinX(pane) - gap - NSMinX(keep); break;  // pane on the right
      case 1: keep.size.width = NSMaxX(keep) - NSMaxX(pane) - gap; keep.origin.x = NSMaxX(pane) + gap; break;
      case 2: keep.size.height = NSMaxY(keep) - NSMaxY(pane) - gap; keep.origin.y = NSMaxY(pane) + gap; break;  // bottom
      default: keep.size.height = NSMinY(pane) - gap - NSMinY(keep); break;  // top
    }
    _content.frame = keep;
    _pageDropPane.frame = pane;
  }
  _cardEdge.frame = bar && _pageDropSide <= 0 ? whole : _content.frame;  // the shadow goes round the toolbar too
  _cardEdge.hidden = !card;
  _sidebarEdge.frame = NSMakeRect(x - 4, 0, 8, b.size.height - 40);  // not over the window's top bar icons
  _sidebarEdge.hidden = [self sidebarCollapsed] || _focusMode || _pageFullscreen;
  if (_sidebarEdge.superview && _sidebarEdge != _sidebarEdge.superview.subviews.lastObject && !_sidebarPeeking)
    [_sidebarEdge.superview addSubview:_sidebarEdge positioned:NSWindowAbove relativeTo:nil];
  [self.window invalidateCursorRectsForView:_sidebarEdge];
  _cardEdge.needsDisplay = YES;
  [self updateToolbarAddress];
  [self layoutPanes];
  if (barChanged) [self layoutSidebar];  // Arc: the toolbar takes the sidebar's address pill and buttons
}

// The toolbar's buttons and site, as in Arc 1.177 (measured from shots/arc/2/toolbar-mode-light.png at 1x).
- (void)layoutToolbarControls {
  CGFloat W = NSWidth(_toolbar.bounds), mid = kToolbarHeight / 2;
  // With no sidebar the window buttons sit over the toolbar's left end.
  CGFloat shift = [self sidebarCollapsed] && ![self.window standardWindowButton:NSWindowCloseButton].hidden ? 72 : 0;
  NSMutableArray<NSButton*>* btns = [NSMutableArray array];
  for (NSView* v in _toolbar.subviews)
    if ([v isKindOfClass:NSButton.class]) [btns addObject:(NSButton*)v];
  CGFloat centres[5] = {21 + shift, 58 + shift, 95 + shift, W - 58, W - 21};
  for (NSUInteger i = 0; i < btns.count && i < 5; ++i) btns[i].frame = NSMakeRect(round(centres[i] - 16), mid - 12, 32, 24);
  [_toolbarDomain sizeToFit];
  CGFloat tw = MIN(NSWidth(_toolbarDomain.frame), MAX(40, W - 2 * 140));
  _toolbarDomain.frame = NSMakeRect(round(W / 2 - tw / 2), round(mid - NSHeight(_toolbarDomain.frame) / 2), tw, NSHeight(_toolbarDomain.frame));
  NSSize is = _toolbarLinkIcon.fittingSize;
  CGFloat textW = MIN(_toolbarDomain.attributedStringValue.size.width, tw);  // the text, not its field's padding
  _toolbarLinkIcon.frame = NSMakeRect(round(W / 2 - textW / 2 - 10 - is.width), round(mid - is.height / 2), is.width, is.height);
  _address.frame = NSMakeRect(130 + shift, mid - 12, MAX(80, W - 2 * (130 + shift)), 24);
  _toolbarLine.frame = NSMakeRect(0, 0, W, 1);
}

// A click on the toolbar's site edits the full address in place (Arc's toolbar URL field).
- (void)beginToolbarAddressEdit:(id)sender {
  _address.stringValue = _shown ? ([self itemCurrentURL:_shown] ?: @"") : @"";
  _address.hidden = NO;
  _toolbarDomain.hidden = _toolbarLinkIcon.hidden = YES;
  [self.window makeFirstResponder:_address];
  [_address.currentEditor selectAll:nil];
}
- (void)endToolbarAddressEdit {
  _address.hidden = YES;
  _toolbarDomain.hidden = _toolbarLinkIcon.hidden = NO;
  [self updateToolbarAddress];
}

- (IBAction)toggleToolbar:(id)sender {
  SettingSetBool(kSettingShowToolbar, !SettingBool(kSettingShowToolbar));
  [self layoutContentArea];
}
- (BOOL)toolbarShown { return !_toolbar.hidden; }
- (NSString*)toolbarAddress { return _address.stringValue; }

- (NSString*)sidebarAddressText { return _addressPillText.stringValue; }
- (NSRect)sidebarAddressFrame { return [_addressPill convertRect:_addressPill.bounds toView:nil]; }

// Arc shows just the site (host without "www.") in the sidebar pill; the full address is in the command bar.
// Developer Mode (#68): the full address with its port, and a Developer Tools button in the pill.
- (void)updateSidebarAddress {
  NSString* url = _shown ? ([self itemCurrentURL:_shown] ?: @"") : @"";
  NSString* host = SidebarAddressTextForURL(url);
  BOOL dev = _shown && !_shown.noteID && !_shown.easelID && DeveloperModeOnForURL(url);
  if (_devToolsButton.hidden == dev) {
    _devToolsButton.hidden = !dev;
    [self layoutPillButtons];
  }
  if (![_pillExtensionsProfile isEqualToString:_space.profileDirectory ?: @""]) [self rebuildPillExtensions];  // per profile
  if (_shown.noteID) host = @"Note";
  if (_shown.easelID) host = @"Easel";
  BOOL wasEmpty = !_addressPillText.stringValue.length;
  _addressPillText.stringValue = host ?: @"";
  if (wasEmpty != !_addressPillText.stringValue.length) [self layoutPillButtons];
  _addressPill.toolTip = url;
  [self updateBoostIndicator];
  [self updateNavButtons];
  [self updateLoadingGlow];
}
// Arc: a loading tab shows a small spinner where its icon was, and a soft glow runs along the top of the page card
// while the shown page loads.
- (void)browser:(int)browserId loading:(BOOL)loading {
  ArcItem* item = [self itemForBrowserId:browserId];
  if (!item || item.loading == loading) return;
  item.loading = loading;
  NSInteger row = [_outline rowForItem:item];
  if (row >= 0) [_outline reloadItem:item];
  ArcItem* group = [self parentOfItem:item];
  if (group.isSplit && [_outline rowForItem:group] >= 0) [_outline reloadItem:group];
  [self updateNavButtons];
  [self updateLoadingGlow];
}
- (void)updateLoadingGlow {
  // Arc 1.177: a short capsule centred over the page card, in the margin above it, that sways while the page loads
  // (shots/arc/2/page-loading-*.png: ~46 x 4 pt, 3 pt below the window's top edge, white ~50% on a dark frame).
  BOOL on = _shown.loading && !_sidebarPeeking;
  NSView* bar = _loadingBarView;
  if (!on) {
    [_loadingGlow removeAllAnimations];
    [bar removeFromSuperview];
    return;
  }
  NSView* host = self.window.contentView;
  if (!bar) {
    bar = [[NSView alloc] initWithFrame:NSZeroRect];
    bar.wantsLayer = YES;
    bar.layer.cornerRadius = 2;
    _loadingBarView = bar;
    _loadingGlow = bar.layer;
  }
  NSRect card = [self pageCardFrame];
  NSRect b = host.bounds;
  CGFloat W = 46, H = 4, top = 3;
  bar.frame = NSMakeRect(round(NSMidX(card) - W / 2), NSMaxY(b) - top - H, W, H);
  NSColor* c = [self sidebarIsDark] ? [NSColor colorWithWhite:1 alpha:0.5] : [NSColor colorWithWhite:0 alpha:0.3];
  bar.layer.backgroundColor = c.CGColor;
  if (bar.superview != host) [host addSubview:bar positioned:NSWindowAbove relativeTo:nil];
  if (![bar.layer animationForKey:@"sway"] && !ReduceMotion()) {
    CABasicAnimation* a = [CABasicAnimation animationWithKeyPath:@"transform.translation.x"];
    a.fromValue = @(-22);
    a.toValue = @(22);
    a.duration = 0.8;
    a.autoreverses = YES;
    a.repeatCount = HUGE_VALF;
    a.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [bar.layer addAnimation:a forKey:@"sway"];
  }
}
- (NSString*)splitRowStateForItem:(ArcItem*)split {  // tests (V19): segments, slashes, the dimmed pane count
  NSInteger row = [_outline rowForItem:split];
  NSTableCellView* cell = row >= 0 ? [_outline viewAtColumn:0 row:row makeIfNecessary:YES] : nil;
  NSView* segs = nil;
  for (NSView* v in cell.subviews)
    if ([v.identifier isEqual:@"splitSegments"]) segs = v;
  NSUInteger labels = 0, slashes = 0, dim = 0;
  for (NSView* v in segs.subviews) {
    if ([v isKindOfClass:SplitSlashView.class]) ++slashes;
    else if ([v isKindOfClass:NSTextField.class]) {
      ++labels;
      if (v.alphaValue < 0.9) ++dim;
    }
  }
  return [NSString stringWithFormat:@"segments=%lu slashes=%lu dim=%lu single=%d", (unsigned long)labels, (unsigned long)slashes,
                                    (unsigned long)dim, segs && !segs.hidden && cell.textField.hidden];
}
- (NSString*)folderRowStateForItem:(ArcItem*)folder {  // tests (V18)
  NSInteger row = [_outline rowForItem:folder];
  NSTableCellView* cell = row >= 0 ? [_outline viewAtColumn:0 row:row makeIfNecessary:YES] : nil;
  BOOL open = [_outline isItemExpanded:folder];
  NSFont* f = cell.textField.font;
  BOOL bold = f && [f isEqual:[NSFont systemFontOfSize:f.pointSize weight:NSFontWeightSemibold]];
  NSInteger childRow = open && folder.children.count ? [_outline rowForItem:folder.children.firstObject] : -1;
  CGFloat indent = childRow >= 0 ? NSMinX([_outline frameOfCellAtColumn:0 row:childRow]) - NSMinX([_outline frameOfCellAtColumn:0 row:row]) : -1;
  return [NSString stringWithFormat:@"glyph=%d chevron=%d bold=%d indent=%.0f", IsFolderGlyph(cell.imageView.image, open),
                                    ![cell viewWithTag:77].hidden, bold, indent];
}
- (NSString*)folderGlyphInkForTest:(ArcItem*)folder {  // tests: "stroke=r,g,b fill=r,g,b" of the folder row's glyph
  NSInteger row = [_outline rowForItem:folder];
  NSTableCellView* cell = row >= 0 ? [_outline viewAtColumn:0 row:row makeIfNecessary:YES] : nil;
  NSImage* img = cell.imageView.image;
  if (!img) return @"-";
  NSBitmapImageRep* rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:32 pixelsHigh:32 bitsPerSample:8
                                                             samplesPerPixel:4 hasAlpha:YES isPlanar:NO
                                                              colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
  rep.size = NSMakeSize(16, 16);
  [NSGraphicsContext saveGraphicsState];
  NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
  [img drawInRect:NSMakeRect(0, 0, 16, 16)];
  [NSGraphicsContext restoreGraphicsState];
  // stroke: the left edge (x 1.7 pt, mid height); fill: inside the body (x 8, y 5)
  NSColor* st = [[rep colorAtX:3 y:16] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
  NSColor* fi = [[rep colorAtX:16 y:22] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
  return [NSString stringWithFormat:@"stroke=%.0f,%.0f,%.0f,%.2f fill=%.0f,%.0f,%.0f,%.2f", st.redComponent * 255, st.greenComponent * 255,
                                    st.blueComponent * 255, st.alphaComponent, fi.redComponent * 255, fi.greenComponent * 255,
                                    fi.blueComponent * 255, fi.alphaComponent];
}
- (NSString*)todayClearState {  // tests (V17): "hidden/shown" before and while the Today header is hovered
  NSInteger hr = [_outline rowForItem:_space.unpinned];
  NSTableCellView* cell = hr >= 0 ? [_outline viewAtColumn:0 row:hr makeIfNecessary:YES] : nil;
  NSButton* c = [cell viewWithTag:83];
  BOOL before = c && !c.hidden;
  [self setSidebarHoverRow:hr];
  BOOL during = c && !c.hidden && c.action == @selector(clearToday:) && NSMaxX(c.frame) <= NSWidth(cell.bounds);
  [self setSidebarHoverRow:-1];
  return [NSString stringWithFormat:@"before=%d during=%d after=%d", before, during, c && !c.hidden];
}
- (NSString*)loadingIndicatorStateForItem:(ArcItem*)item {  // tests (V9)
  NSInteger row = [_outline rowForItem:item];
  NSTableCellView* cell = row >= 0 ? [_outline viewAtColumn:0 row:row makeIfNecessary:YES] : nil;
  NSProgressIndicator* spin = nil;
  for (NSView* v in cell.subviews)
    if ([v.identifier isEqual:@"spinner"]) spin = (NSProgressIndicator*)v;
  return [NSString stringWithFormat:@"spinner=%d icon=%d glow=%d", spin && !spin.hidden, !cell.imageView.hidden,
                                    _loadingBarView.superview != nil];
}
- (void)setItem:(ArcItem*)item loadingForTest:(BOOL)loading {
  item.loading = !loading;
  [self browser:item.browserId loading:loading];
  if (!item.browserId) {
    item.loading = loading;
    [_outline reloadItem:item];
    [self updateLoadingGlow];
    [self updateNavButtons];
  }
}

// Arc dims back / forward when there's nowhere to go (white ~25% against ~60%).
- (void)updateNavButtons {
  BOOL back = [self canGoBack], fwd = [self currentBrowser] && [self currentBrowser]->CanGoForward();
  for (NSButton* b in @[ _navBack ?: [NSNull null], _navForward ?: [NSNull null] ]) {
    if (![b isKindOfClass:NSButton.class]) continue;
    BOOL on = b == _navBack ? back : fwd;
    b.enabled = on;
    b.contentTintColor = on ? SidebarIconColor() : SidebarIconDimColor();
  }
  BOOL stop = _shown.loading;  // Arc: reload turns into Stop (an X) while the page loads
  if (_navReload && (_navReload.action == @selector(stopLoadingPage:)) != stop) {
    _navReload.image = [NSImage imageWithSystemSymbolName:stop ? @"xmark" : @"arrow.clockwise"
                                 accessibilityDescription:stop ? @"Stop" : @"Reload"];
    _navReload.action = stop ? @selector(stopLoadingPage:) : @selector(reloadPage:);
    _navReload.toolTip = stop ? @"Stop loading this page  \u2318." : @"Reload this page  \u2318R";
  }
}
- (BOOL)spaceDotsAreArcStyle {  // tests: every dot filled, the current one brighter
  NSUInteger cur = [_spaces indexOfObject:_space];
  __block BOOL ok = YES;
  [self.window.effectiveAppearance performAsCurrentDrawingAppearance:^{
    for (NSButton* b in self->_spaceIcons.subviews) {
      if (!b.image) continue;  // an emoji Space
      CGFloat alpha = [b.contentTintColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace].alphaComponent;
      if ((NSUInteger)b.tag == cur ? alpha < 0.4 : alpha > 0.25) ok = NO;
    }
  }];
  return ok;
}
- (NSString*)navButtonState {  // tests
  return [NSString stringWithFormat:@"back=%d forward=%d", _navBack.enabled, _navForward.enabled];
}

- (void)updateToolbarAddress {
  [self updateSidebarAddress];
  if (_toolbar.hidden || _address.currentEditor) return;  // don't overwrite what the user is typing
  NSString* url = _shown ? ([self itemCurrentURL:_shown] ?: @"") : @"";
  _address.stringValue = url;
  NSString* host = [NSURL URLWithString:url].host ?: @"";
  if ([host hasPrefix:@"www."]) host = [host substringFromIndex:4];
  if (![_toolbarDomain.stringValue isEqual:host]) {
    _toolbarDomain.stringValue = host;
    [self layoutToolbarControls];
  }
}

- (void)addressEntered:(NSTextField*)sender { [self submitToolbarAddress:sender.stringValue]; }
- (void)submitToolbarAddress:(NSString*)text {
  NSString* url = ResolveCommandBarInput(text);
  if (!url.length) return;
  [self.window makeFirstResponder:nil];
  if (_shown) [self loadURL:url inItem:_shown];
  else [self openInNewTab:url];
  _address.stringValue = url;
  if (!_toolbarDomain.hidden || !_address.hidden) [self endToolbarAddressEdit];
  _address.stringValue = url;
}

- (IBAction)toggleSpaceHeader:(id)sender {
  BOOL show = !SettingBool(kSettingShowSpaceHeader);
  SettingSetBool(kSettingShowSpaceHeader, show);
  [self applySpaceHeader:show];
}
- (BOOL)spaceHeaderShown { return !_spaceHeader.hidden; }
// arc-parity 4 test hooks: the Space header's look.
- (NSDictionary*)spaceHeaderStateForTest {
  NSView* chev = [_spaceHeader respondsToSelector:NSSelectorFromString(@"chevron")] ? [_spaceHeader valueForKey:@"chevron"] : nil;
  NSView* more = ((SpaceHeaderView*)_spaceHeader).reveal;
  CALayer* tint = [_spaceHeader respondsToSelector:NSSelectorFromString(@"tintLayer")] ? [_spaceHeader valueForKey:@"tintLayer"] : nil;
  return @{
    @"tint" : @(tint != nil && !tint.hidden && tint.opacity > 0.5),
    @"tintRadius" : @(tint.cornerRadius),
    @"chevronAlpha" : @(chev ? chev.alphaValue : 0),
    @"chevronMidX" : @(chev ? NSMidX(chev.frame) : 0),
    @"chevronDown" : @(!_space.pinnedCollapsed),
    @"moreAlpha" : @(more.alphaValue),
    @"nameX" : @(NSMinX(_spaceHeaderTitle.frame)),
  };
}
- (NSDictionary*)spaceTitleStateForTest {
  SpaceHeaderView* h = (SpaceHeaderView*)_spaceHeader;
  NSView* sb = _spaceHeader.superview;
  CGFloat SH = NSHeight(sb.bounds);
  [sb layoutSubtreeIfNeeded];
  auto mid = ^NSString*(NSView* v) {
    NSRect r = [v.superview convertRect:v.frame toView:sb];
    return [NSString stringWithFormat:@"%g,%g", NSMidX(r), SH - NSMidY(r)];
  };
  auto ink = ^NSString*(NSColor* c) {
    NSColor* g = [c colorUsingColorSpace:NSColorSpace.genericGrayColorSpace];
    return g ? [NSString stringWithFormat:@"%.2f", g.alphaComponent] : @"-";
  };
  NSMutableDictionary* d = [NSMutableDictionary dictionary];
  NSRect hr = [h.superview convertRect:h.frame toView:sb];
  d[@"row"] = [NSString stringWithFormat:@"%g,%g,%g,%g", NSMinX(hr), SH - NSMaxY(hr), NSWidth(hr), NSHeight(hr)];
  NSView* icon = [h respondsToSelector:NSSelectorFromString(@"icon")] ? [h valueForKey:@"icon"] : nil;
  BOOL hasIcon = icon && !icon.hidden && [(NSImageView*)icon image];
  d[@"icon"] = hasIcon ? [NSString stringWithFormat:@"%@ %.2f", mid(icon), icon.alphaValue] : @"none";
  NSButton* chev = h.chevron;
  d[@"chevron"] = chev ? [NSString stringWithFormat:@"%@ %.2f %@", mid(chev), chev.alphaValue, ink(chev.contentTintColor)] : @"none";
  NSButton* more = (NSButton*)h.reveal;
  d[@"more"] = [NSString stringWithFormat:@"%@ %.2f %@", mid(more), more.alphaValue, ink(more.contentTintColor)];
  NSTextField* t = _spaceHeaderTitle;
  NSRect tf = [t.superview convertRect:t.frame toView:sb];
  d[@"nameX"] = @(NSMinX(tf) + 2);  // the label draws its text 2 pt in
  d[@"nameFont"] = FontLookForTest(t.font);
  d[@"nameInk"] = ink(t.textColor);
  NSFont* f = t.font;
  d[@"capTop"] = @(SH - NSMaxY(tf) + f.ascender - f.capHeight);  // a label draws from its top
  NSRect gr = [_favGrid.superview convertRect:_favGrid.frame toView:sb];
  d[@"gridBottom"] = @(SH - NSMinY(gr));
  if (_space.pinned.children.count) {
    NSInteger r = [_outline rowForItem:_space.pinned.children.firstObject];
    if (r >= 0) {
      SidebarRowView* rv = (SidebarRowView*)[_outline rowViewAtRow:r makeIfNecessary:YES];
      NSRect pr = [rv convertRect:[rv pillRect] toView:sb];
      d[@"firstPinnedMid"] = @(SH - NSMidY(pr));
    }
  }
  return d;
}
- (void)setSpaceHeaderHoveredForTest:(BOOL)hovered {
  if (hovered) [_spaceHeader mouseEntered:[NSEvent new]];
  else [_spaceHeader mouseExited:[NSEvent new]];
}
- (void)clickSpaceHeaderChevronForTest {
  NSButton* chev = [_spaceHeader respondsToSelector:NSSelectorFromString(@"chevron")] ? [_spaceHeader valueForKey:@"chevron"] : nil;
  [chev performClick:nil];
}
// Arc's View > Collapse / Expand Pinned Section and the Space header's chevron: hide or show the Space's pinned tabs.
// Each Space remembers it.
- (void)setPinnedCollapsed:(BOOL)collapsed {
  if (!_space || _space.pinnedCollapsed == collapsed) return;
  _space.pinnedCollapsed = collapsed;
  if (collapsed) [_outline collapseItem:_space.pinned];
  else [_outline expandItem:_space.pinned];
  [self updateSpaceHeaderChevron];
  [self scheduleSave];
}
- (IBAction)collapsePinnedSection:(id)sender { [self setPinnedCollapsed:YES]; }
- (IBAction)expandPinnedSection:(id)sender { [self setPinnedCollapsed:NO]; }
- (IBAction)togglePinnedSection:(id)sender { [self setPinnedCollapsed:!_space.pinnedCollapsed]; }
- (void)updateSpaceHeaderChevron {
  NSButton* chev = ((SpaceHeaderView*)_spaceHeader).chevron;
  chev.image = [[NSImage imageWithSystemSymbolName:_space.pinnedCollapsed ? @"chevron.right" : @"chevron.down"
                            accessibilityDescription:_space.pinnedCollapsed ? @"Expand Pinned Section" : @"Collapse Pinned Section"]
      imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:10 weight:NSFontWeightBold]];
  chev.toolTip = _space.pinnedCollapsed ? @"Expand Pinned Section" : @"Collapse Pinned Section";
}

- (void)applySpaceHeader:(BOOL)show {
  if (_spaceHeader.hidden == !show) return;
  _spaceHeader.hidden = !show;
  [self layoutSidebar];
}


- (BOOL)sidebarHidden { return [self sidebarCollapsed]; }
- (NSRect)pageCardFrame { return _content.frame; }
// Arc keeps Chromium's status bubble: pointing at a link shows its address in a small capsule at the page's
// bottom-left. Only the shown page's links count (a background tab's status never shows).
- (void)browser:(int)browserId statusText:(NSString*)text {
  [self maxLinkHovered:text browser:browserId];
  if (!_statusBubble) _statusBubble = [StatusBubble new];
  BOOL onScreen = browserId == _shown.browserId;
  for (ArcItem* pane in _splitItems) onScreen = onScreen || pane.browserId == browserId;
  if (!onScreen) return;
  NSRect card = [self.window convertRectToScreen:[_content convertRect:_content.bounds toView:nil]];
  [_statusBubble showURL:text inCard:card parent:self.window];
}
- (int)shownBrowserIdForTest { return _shown.browserId; }
static NSString* gTitleBarActionForTest;  // nil: macOS's own setting
static NSUInteger gTitleBarDoubleClicks;
+ (void)setTitleBarDoubleClickActionForTest:(NSString*)action { gTitleBarActionForTest = [action copy]; }
+ (NSRect)restoredFrameForTest:(NSRect)f {
  if (f.size.width < 100 || f.size.height < 100) return NSZeroRect;  // not a real frame: keep the default
  f.size.width = MAX(f.size.width, kWindowMinSize.width);  // never smaller than Arc lets a window be
  f.size.height = MAX(f.size.height, kWindowMinSize.height);
  return f;
}
- (NSString*)lastTitleBarDoubleClickForTest {
  return [NSString stringWithFormat:@"%lu:%@", (unsigned long)gTitleBarDoubleClicks, _lastTitleBarDoubleClick ?: @""];
}
// Arc's WindowDraggableView: a double-click does what System Settings > Desktop & Dock > "Double-click a window's
// title bar to" says (AppleActionOnDoubleClick: Maximize, Minimize or None; macOS zooms when it isn't set). Newer
// macOS also has "Fill", which Arc doesn't name; it zooms here, its nearest match.
- (IBAction)performTitleBarDoubleClick {
  NSString* pref = gTitleBarActionForTest ?: [NSUserDefaults.standardUserDefaults stringForKey:@"AppleActionOnDoubleClick"];
  NSString* action = [pref isEqualToString:@"Minimize"] ? @"minimize" : [pref isEqualToString:@"None"] ? @"none" : @"zoom";
  _lastTitleBarDoubleClick = action;
  ++gTitleBarDoubleClicks;
  if (self.selfTestProfiles) return;  // hidden test windows record it; they never zoom or go to the Dock
  if ([action isEqualToString:@"minimize"]) [self.window performMiniaturize:nil];
  else if ([action isEqualToString:@"zoom"]) [self.window performZoom:nil];
}
- (NSPoint)emptySidebarTopPointForTest {
  NSRect nav = [_sidebarNav convertRect:_sidebarNav.bounds toView:nil];
  return NSMakePoint(NSMinX(nav) + 115, NSMidY(nav));  // between the toggle (77-109) and back (122-154)
}
- (NSPoint)emptySidebarSpacePointForTest {
  NSInteger n = _outline.numberOfRows;
  if (!n) return NSZeroPoint;
  NSRect last = [_outline rectOfRow:n - 1];
  NSRect visible = _outline.visibleRect;
  CGFloat y = NSMaxY(last) + 40;  // the outline is flipped
  if (y > NSMaxY(visible) - 4) return NSZeroPoint;
  return [_outline convertPoint:NSMakePoint(NSMidX(last), y) toView:nil];
}
// Tests: how strongly a button's icon is drawn, as the strongest pixel's alpha when it's drawn alone on a clear
// background (Arc's icons are measured the same way: their darkest pixel over the sidebar).
- (CGFloat)iconInkAlphaForTest:(NSButton*)b {
  NSBitmapImageRep* rep = [b bitmapImageRepForCachingDisplayInRect:b.bounds];
  if (!rep) return 0;
  BOOL hidden = NO;
  for (CALayer* l in b.layer.sublayers)
    if ([l.name isEqual:@"hoverSquare"]) { hidden = l.hidden; l.hidden = YES; }
  [b cacheDisplayInRect:b.bounds toBitmapImageRep:rep];
  for (CALayer* l in b.layer.sublayers)
    if ([l.name isEqual:@"hoverSquare"]) l.hidden = hidden;
  CGFloat best = 0;
  for (NSInteger y = 0; y < rep.pixelsHigh; ++y)
    for (NSInteger x = 0; x < rep.pixelsWide; ++x) best = MAX(best, [rep colorAtX:x y:y].alphaComponent);
  return best;
}
static NSString* InkSizeOfButton(NSButton* b) {
  // The icon's drawn size: render the button and measure what's inked (alpha over 12%), in points.
  if (!b) return @"";
  NSBitmapImageRep* rep = [b bitmapImageRepForCachingDisplayInRect:b.bounds];
  [b cacheDisplayInRect:b.bounds toBitmapImageRep:rep];
  NSInteger W = rep.pixelsWide, H = rep.pixelsHigh, x0 = W, x1 = -1, y0 = H, y1 = -1;
  for (NSInteger y = 0; y < H; ++y)
    for (NSInteger x = 0; x < W; ++x)
      if ([rep colorAtX:x y:y].alphaComponent > 0.12) {  // as Arc's screenshots were measured (a 40/765 change)
        x0 = MIN(x0, x), x1 = MAX(x1, x), y0 = MIN(y0, y), y1 = MAX(y1, y);
      }
  CGFloat scale = W / MAX(1.0, NSWidth(b.bounds));
  if (x1 < 0) return @"0,0";
  return [NSString stringWithFormat:@"%.0f,%.0f", (x1 - x0 + 1) / scale, (y1 - y0 + 1) / scale];
}
- (NSColor*)libraryAccentColor { return [self commandSpaceColor] ?: LibraryDefaultAccent(); }
- (NSDictionary*)tabRowStateForTest:(ArcItem*)item hovered:(BOOL)hovered closeHovered:(BOOL)closeHovered {
  NSInteger row = [_outline rowForItem:item];
  if (row < 0) return @{};
  [self setSidebarHoverRow:hovered ? row : -1];
  SidebarRowView* rv = (SidebarRowView*)[_outline rowViewAtRow:row makeIfNecessary:YES];
  NSTableCellView* cell = [_outline viewAtColumn:0 row:row makeIfNecessary:YES];
  RowCloseButton* close = [cell viewWithTag:81];
  close.mouseInside = closeHovered;
  close.needsDisplay = YES;
  [cell layoutSubtreeIfNeeded];
  NSView* sb = _sidebar;
  CGFloat SH = NSHeight(sb.bounds);
  auto top = ^NSString*(NSView* v, NSRect r) {
    NSRect q = [v convertRect:r toView:sb];
    return [NSString stringWithFormat:@"%g,%g,%g,%g", NSMinX(q), SH - NSMaxY(q), NSWidth(q), NSHeight(q)];
  };
  NSMutableDictionary* d = [NSMutableDictionary dictionary];
  d[@"pill"] = top(rv, [rv pillRect]);
  d[@"listWidth"] = [NSString stringWithFormat:@"%g/%g", NSWidth(_outline.frame), _outline.outlineTableColumn.width];
  d[@"radius"] = @(kRowRadius);
  // The icon's drawn box: the image scaled into its view, centred.
  NSImageView* iv = cell.imageView;
  NSSize is = iv.image.size;
  NSRect ib = iv.bounds;
  CGFloat k = is.width > 0 && is.height > 0 ? MIN(1.0, MIN(NSWidth(ib) / is.width, NSHeight(ib) / is.height)) : 0;
  if (iv.imageScaling == NSImageScaleProportionallyUpOrDown && is.width > 0) k = MIN(NSWidth(ib) / is.width, NSHeight(ib) / is.height);
  NSRect drawn = NSMakeRect(NSMidX(ib) - is.width * k / 2, NSMidY(ib) - is.height * k / 2, is.width * k, is.height * k);
  d[@"favicon"] = top(iv, drawn);
  NSTextField* l = cell.textField;
  CGFloat inset = l.cell ? [l.cell titleRectForBounds:l.bounds].origin.x : 2;
  d[@"titleX"] = @([l convertPoint:NSMakePoint(inset + 2, 0) toView:sb].x);  // where the text starts (2 pt padding)
  d[@"titleFont"] = FontLookForTest(l.font);
  d[@"titleText"] = l.stringValue ?: @"";
  d[@"titleEnd"] = @([l convertPoint:NSMakePoint(NSWidth(l.bounds), 0) toView:sb].x);
  d[@"fades"] = @([l respondsToSelector:@selector(fadesForTest)] && [(id)l fadesForTest]);
  d[@"truncates"] = @(l.lineBreakMode == NSLineBreakByTruncatingTail);
  auto rgba = ^NSString*(NSColor* c) {
    NSColor* q = [c colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    return q ? [NSString stringWithFormat:@"%.0f,%.0f,%.0f,%.2f", q.redComponent * 255, q.greenComponent * 255, q.blueComponent * 255,
                                          q.alphaComponent]
             : @"none";
  };
  d[@"fills"] = [NSString stringWithFormat:@"light sel=%@ hov=%@ dark sel=%@ hov=%@", rgba(SidebarRowFill(NO, YES, NO)),
                                           rgba(SidebarRowFill(NO, NO, YES)), rgba(SidebarRowFill(YES, YES, NO)),
                                           rgba(SidebarRowFill(YES, NO, YES))];
  d[@"close"] = close && !close.hidden ? top(close, [close hoverSquareForTest]) : @"hidden";
  d[@"cross"] = close ? [close crossLookForTest] : @"";
  if (row + 1 < _outline.numberOfRows) d[@"pitch"] = @(NSMinY([_outline rectOfRow:row + 1]) - NSMinY([_outline rectOfRow:row]));
  if (!hovered) [self setSidebarHoverRow:-1];
  return d;
}
- (NSDictionary*)todayHoverAtLine:(BOOL)atLine {
  NSInteger hr = [_outline rowForItem:_space.unpinned];
  SidebarRowView* rv = hr >= 0 ? (SidebarRowView*)[_outline rowViewAtRow:hr makeIfNecessary:YES] : nil;
  if (![rv isKindOfClass:SidebarRowView.class]) return @{};
  NSRect pill = [rv pillRect];
  NSPoint p = atLine ? NSMakePoint(NSMidX(rv.bounds), rv.flipped ? 6 : NSHeight(rv.bounds) - 6) : NSMakePoint(NSMidX(pill), NSMidY(pill));
  NSPoint w = [rv convertPoint:p toView:nil];
  NSEvent* e = [NSEvent mouseEventWithType:NSEventTypeMouseMoved location:w modifierFlags:0 timestamp:0
                              windowNumber:self.window.windowNumber context:nil eventNumber:0 clickCount:0 pressure:0];
  [self mouseMoved:e];
  NSTableCellView* cell = [_outline viewAtColumn:0 row:hr makeIfNecessary:NO];
  NSDictionary* d = @{@"clear" : @([cell viewWithTag:83] && ![cell viewWithTag:83].hidden), @"pill" : @(rv.hovered)};
  [self setSidebarHoverRow:-1];
  return d;
}
- (NSDictionary*)todayHeaderStateForTest:(BOOL)hovered clearHovered:(BOOL)clearHovered {
  NSInteger hr = [_outline rowForItem:_space.unpinned];
  if (hr < 0) return @{};
  [self setSidebarHoverRow:hovered ? hr : -1];
  [self setTodayHeaderHoveredForTest:hovered];
  SidebarRowView* rv = [_outline rowViewAtRow:hr makeIfNecessary:YES];
  NSTableCellView* cell = [_outline viewAtColumn:0 row:hr makeIfNecessary:YES];
  TodayTextButton* clear = [cell viewWithTag:83];
  clear.mouseInside = clearHovered;
  [cell layoutSubtreeIfNeeded];
  NSView* sb = _sidebar;
  auto sx = ^CGFloat(NSView* v, CGFloat x) { return [v convertPoint:NSMakePoint(x, 0) toView:sb].x; };
  NSMutableDictionary* d = [NSMutableDictionary dictionary];
  d[@"height"] = @(NSHeight(rv.frame));
  d[@"divider"] = [NSString stringWithFormat:@"%g,%g", sx(rv, 10), sx(rv, [rv todayLineEnd])];
  // The line's y (10 pt down the row) against the New Tab text's middle.
  NSRect lf = cell.textField.frame;
  CGFloat lineY = rv.flipped ? 10.5 : NSHeight(rv.bounds) - 10.5;
  CGFloat textMid = [rv convertPoint:NSMakePoint(0, NSMidY(lf)) fromView:cell].y;
  d[@"dividerToNewTab"] = @(fabs(textMid - lineY));
  d[@"lineInk"] = [NSString stringWithFormat:@"%.2f/%.2f", SidebarDividerColor(NO).alphaComponent, SidebarDividerColor(YES).alphaComponent];
  // From the line's top to the first Today pill's top (Arc: 52.5).
  if (_space.unpinned.children.count) {
    NSInteger fr = [_outline rowForItem:_space.unpinned.children.firstObject];
    SidebarRowView* frv = fr >= 0 ? (SidebarRowView*)[_outline rowViewAtRow:fr makeIfNecessary:YES] : nil;
    if ([frv isKindOfClass:SidebarRowView.class]) {
      NSRect pr = [_outline convertRect:[frv pillRect] fromView:frv];
      NSRect hrr = [_outline rectOfRow:hr];
      CGFloat lineTop = _outline.flipped ? NSMinY(hrr) + 10 : NSMaxY(hrr) - 11;
      d[@"lineToPill"] = @(_outline.flipped ? NSMinY(pr) - lineTop : lineTop - NSMaxY(pr));
    }
  }
  if ([clear isKindOfClass:TodayTextButton.class] && !clear.hidden)
    d[@"clear"] = [NSString stringWithFormat:@"%g,%g", sx(cell, NSMaxX(clear.frame) - [clear textWidth]), sx(cell, NSMaxX(clear.frame))];
  else
    d[@"clear"] = clear.hidden ? @"hidden" : @"";
  if ([clear isKindOfClass:TodayTextButton.class]) {
    d[@"clearLook"] = [NSString stringWithFormat:@"%@ image=%d", FontLookForTest([TodayTextButton textFont]), clear.image != nil];
    d[@"clearInk"] = @([clear inkAlpha]);
  } else if (clear) {
    d[@"clearLook"] = [NSString stringWithFormat:@"%g ? image=%d", clear.font.pointSize, clear.image != nil];
  }
  d[@"newTabTextX"] = @(sx(cell, NSMinX(lf) + 2));
  d[@"newTabIconMid"] = @(sx(cell, NSMidX(cell.imageView.frame)));
  d[@"newTabInk"] = @([cell.textField.textColor colorUsingColorSpace:NSColorSpace.genericGrayColorSpace].alphaComponent);
  // The ink follows light and dark as drawn, whatever mode the row was made in: black in light, white in dark.
  NSColor* ink = cell.textField.textColor;
  __block CGFloat inLight = -1, inDark = -1;
  [[NSAppearance appearanceNamed:NSAppearanceNameAqua] performAsCurrentDrawingAppearance:^{
    inLight = [ink colorUsingColorSpace:NSColorSpace.genericGrayColorSpace].whiteComponent;
  }];
  [[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua] performAsCurrentDrawingAppearance:^{
    inDark = [ink colorUsingColorSpace:NSColorSpace.genericGrayColorSpace].whiteComponent;
  }];
  d[@"newTabInkFollows"] = @(inLight >= 0 && inLight < 0.1 && inDark > 0.9);
  d[@"newTabFont"] = FontLookForTest(cell.textField.font);
  if (!hovered) [self setSidebarHoverRow:-1];
  return d;
}
- (NSDictionary*)libraryRailStateForTest {
  NSView* root = self.window.contentView;
  CGFloat RH = NSHeight(root.bounds);
  auto fromTop = ^NSString*(NSRect r) {  // r in root coordinates
    return [NSString stringWithFormat:@"%g,%g,%g,%g", NSMinX(r), RH - NSMaxY(r), NSWidth(r), NSHeight(r)];
  };
  NSMutableDictionary* d = [NSMutableDictionary dictionary];
  d[@"windowHeight"] = @(RH);
  d[@"width"] = @(NSWidth(_sidebar.frame));
  NSRect page = [_content convertRect:_content.bounds toView:root];
  d[@"pageGap"] = @(round(NSMinX(page) - NSMaxX(_sidebar.frame)));
  d[@"pageGapClosed"] = @(_libraryShown ? _pageGapBeforeLibrary : round(NSMinX(page) - NSMaxX(_sidebar.frame)));
  NSColor* accent = [[self libraryAccentColor] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
  d[@"spaceColor"] = [NSString stringWithFormat:@"%d,%d,%d,%.2f", (int)lround(accent.redComponent * 255),
                                                (int)lround(accent.greenComponent * 255), (int)lround(accent.blueComponent * 255),
                                                accent.alphaComponent];
  if (_libraryShown && _library) {
    NSDictionary* R = [_library railStateForTest];
    [d addEntriesFromDictionary:R];
    NSMutableArray* frames = [NSMutableArray array];
    for (NSValue* v in R[@"frames"]) [frames addObject:fromTop([_library convertRect:v.rectValue toView:root])];
    d[@"frames"] = frames;
    d[@"search"] = fromTop([_library convertRect:[R[@"search"] rectValue] toView:root]);
    d[@"section"] = _library.section ?: @"";
  }
  NSMutableArray* chrome = [NSMutableArray array];
  if (!_addressPill.hidden) [chrome addObject:@"pill"];
  if (!_sidebarNav.hidden) [chrome addObject:@"nav"];
  if (!_spaceBar.hidden) [chrome addObject:@"bottomRow"];
  d[@"chrome"] = [chrome componentsJoinedByString:@","];
  if (_libraryExit && !_libraryExit.hidden) {
    NSRect e = [_libraryExit convertRect:_libraryExit.bounds toView:_sidebar];
    d[@"exit"] = [NSString stringWithFormat:@"%g,%g,%g,%g %@ %@", NSMinX(e), NSMinY(e), NSWidth(e), NSHeight(e), _libraryExit.toolTip,
                                            [_libraryExit.image.accessibilityDescription isEqual:@"Exit Library"] ? @"arrow.left" : @"?"];
  } else {
    d[@"exit"] = @"hidden";
  }
  return d;
}
- (void)libraryClickTileForTest:(NSString*)title { [_library clickTileForTest:title]; }
- (void)libraryExitForTest { [_libraryExit performClick:nil]; }
- (void)resetLibraryTileForTest { _lastLibraryTile = nil; }
- (NSDictionary*)bottomBarStateForTest {
  [_sidebar layoutSubtreeIfNeeded];
  auto frame = ^NSString*(NSView* v) {
    NSRect r = [v convertRect:v.bounds toView:_sidebar];
    return [NSString stringWithFormat:@"%g,%g,%g,%g", NSMinX(r), NSMinY(r), NSWidth(r), NSHeight(r)];
  };
  return @{
    @"lib" : frame(_libraryButton),
    @"plus" : frame(_plusButton),
    @"libInk" : InkSizeOfButton(_libraryButton),
    @"plusInk" : InkSizeOfButton(_plusButton),
    @"listBottom" : @(NSMinY([_sidebarScroll convertRect:_sidebarScroll.bounds toView:_sidebar])),
  };
}
- (NSDictionary*)addressPillStateForTest:(BOOL)hovered {
  _addressPill.hovered = hovered;
  _addressPill.needsDisplay = YES;
  [_addressPill displayIfNeeded];
  NSRect f = [_addressPill convertRect:_addressPill.bounds toView:_sidebar];
  __block CGFloat fill = 0, ink = 0, iconInk = 0;
  [_addressPill.effectiveAppearance performAsCurrentDrawingAppearance:^{
    [_addressPill updateLayer];
    fill = _addressPill.layer.backgroundColor ? CGColorGetAlpha(_addressPill.layer.backgroundColor) : 0;
    ink = [_addressPillText.textColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace].alphaComponent;
    iconInk = [_copyURLButton.contentTintColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace].alphaComponent;
  }];
  return @{
    @"frame" : [NSString stringWithFormat:@"%.0f,%.0f,%.0f,%.0f", NSMinX(f), NSHeight(_sidebar.bounds) - NSMaxY(f), NSWidth(f), NSHeight(f)],
    @"radius" : @(_addressPill.layer.cornerRadius),
    @"fill" : @(fill),
    @"text" : _addressPillText.stringValue ?: @"",
    @"font" : @(_addressPillText.font.pointSize),
    @"ink" : @(ink),
    @"weight" : @([[_addressPillText.font.fontDescriptor objectForKey:NSFontTraitsAttribute][NSFontWeightTrait] doubleValue]),
    @"siteIcon" : @([_siteControlsButton.image.TIFFRepresentation
        isEqual:[NSImage imageWithSystemSymbolName:@"slider.horizontal.2.square" accessibilityDescription:@"Site Controls"]
                    .TIFFRepresentation]),
    @"iconInk" : @(iconInk),
    @"buttons" : [NSString stringWithFormat:@"copy@%.1f site@%.1f", NSMidX(_copyURLButton.frame) - NSWidth(_addressPill.bounds),
                                            NSMidX(_siteControlsButton.frame) - NSWidth(_addressPill.bounds)],
  };
}
- (NSDictionary*)navButtonStateForTest:(NSString*)name hovered:(BOOL)hovered {
  NSButton* b = [name isEqual:@"toggle"] ? _navToggle : [name isEqual:@"back"] ? _navBack
              : [name isEqual:@"forward"] ? _navForward : [name isEqual:@"reload"] ? _navReload : nil;
  if (!b) return @{};
  SEL setHover = NSSelectorFromString(@"setHoveredForTest:");
  if ([b respondsToSelector:setHover]) ((void (*)(id, SEL, BOOL))[b methodForSelector:setHover])(b, setHover, hovered);
  NSRect f = [b convertRect:b.bounds toView:_sidebar];
  CGFloat top = NSHeight(_sidebar.bounds) - NSMaxY(f);
  CALayer* sq = nil;
  for (CALayer* l in b.layer.sublayers)
    if ([l.name isEqual:@"hoverSquare"]) sq = l;
  __block CGFloat alpha = 0;
  [self.window.effectiveAppearance performAsCurrentDrawingAppearance:^{
    if (sq && !sq.hidden && sq.backgroundColor) alpha = CGColorGetAlpha(sq.backgroundColor) * sq.opacity;
  }];
  return @{
    @"frame" : [NSString stringWithFormat:@"%.0f,%.0f,%.0f,%.0f", NSMinX(f), top, NSWidth(f), NSHeight(f)],
    @"enabled" : @(b.enabled),
    @"tip" : b.toolTip ?: @"",
    @"square" : @(alpha > 0.01),
    @"radius" : @(sq.cornerRadius),
    @"alpha" : @(alpha),
    @"iconAlpha" : @([self iconInkAlphaForTest:b]),
  };
}
- (NSString*)navButtonsLayoutForTest {
  NSMutableArray* parts = [NSMutableArray array];
  NSArray* views = [_sidebarNav.subviews sortedArrayUsingComparator:^NSComparisonResult(NSView* a, NSView* b) {
    return [@(NSMinX(a.frame)) compare:@(NSMinX(b.frame))];
  }];
  for (NSView* v in views) {
    if (![v isKindOfClass:NSButton.class] || v.hidden) continue;
    SEL a = ((NSButton*)v).action;
    NSString* name = a == @selector(toggleSidebar:) ? @"toggle" : a == @selector(goBack:) ? @"back"
                   : a == @selector(goForward:) ? @"forward" : (a == @selector(reloadPage:) || a == @selector(stopLoadingPage:)) ? @"reload"
                   : a == @selector(showNavOverflowMenu:) ? @"more" : nil;
    if (name) [parts addObject:[NSString stringWithFormat:@"%@@%.0f-%.0f", name, NSMinX(v.frame), NSMaxX(v.frame)]];
  }
  return [parts componentsJoinedByString:@" "];
}
- (void)dragSidebarEdgeForTest:(CGFloat)dx {
  if (_sidebarEdge.began) _sidebarEdge.began();
  if (_sidebarEdge.moved) _sidebarEdge.moved(dx);
  if (_sidebarEdge.ended) _sidebarEdge.ended();
}
- (NSRect)loadingBarFrameForTest {
  NSView* bar = _loadingBarView;
  if (!bar.superview || bar.hidden) return NSZeroRect;
  return [bar convertRect:bar.bounds toView:nil];
}
- (NSString*)reloadButtonStateForTest {
  NSButton* r = _navReload;
  return [NSString stringWithFormat:@"%@ %@", r.image.accessibilityDescription ?: @"?", NSStringFromSelector(r.action)];
}
- (BOOL)rowSpinnerShownForItem:(ArcItem*)item {
  NSInteger row = [_outline rowForItem:item];
  NSTableCellView* cell = row >= 0 ? [_outline viewAtColumn:0 row:row makeIfNecessary:YES] : nil;
  for (NSView* v in cell.subviews)
    if ([v.identifier isEqual:@"spinner"] && !v.hidden) return YES;
  return NO;
}
- (NSPoint)dragProbePointForTest:(NSString*)name {
  NSRect b = self.window.contentView.bounds;
  NSRect card = [self pageCardFrame];
  if ([name isEqual:@"topStrip"]) return NSMakePoint(NSMidX(card), NSMaxY(b) - 4);
  if ([name isEqual:@"sidebarTopGap"]) {  // between the sidebar toggle and back
    NSButton* toggle = [self sidebarToggleButton];
    NSRect t = [toggle convertRect:toggle.bounds toView:nil], k = [_navBack convertRect:_navBack.bounds toView:nil];
    return toggle && _navBack ? NSMakePoint(round((NSMaxX(t) + NSMinX(k)) / 2), NSMidY(t)) : NSZeroPoint;
  }
  if ([name isEqual:@"pill"]) {
    NSRect p = [self sidebarAddressFrame];
    return NSMakePoint(NSMinX(p) + 40, NSMidY(p));
  }
  if ([name isEqual:@"emptyList"]) return [self emptySidebarSpacePointForTest];
  if ([name isEqual:@"bottomBarGap"]) {
    NSRect bar = [_spaceBar convertRect:_spaceBar.bounds toView:nil];
    return NSMakePoint(NSMinX(bar) + NSMaxX(_libraryButton.frame) + 4, NSMidY(bar));
  }
  if ([name isEqual:@"rightMargin"]) return NSMakePoint(NSMaxX(b) - 4, NSMidY(card));
  if ([name isEqual:@"bottomMargin"]) return NSMakePoint(NSMidX(card), NSMinY(b) + 4);
  if ([name isEqual:@"page"]) return NSMakePoint(NSMidX(card), NSMidY(card));
  return NSZeroPoint;
}
- (BOOL)commandBarOpenForNewTabForTest { return _commandBar.isVisible && _commandOpensNewTab; }
- (NSRect)sidebarRowFrameForTest:(ArcItem*)item {
  NSInteger r = item ? [_outline rowForItem:item] : -1;
  return r < 0 ? NSZeroRect : [_outline convertRect:[_outline rectOfRow:r] toView:nil];
}
- (StatusBubble*)statusBubbleForTest {
  if (!_statusBubble) _statusBubble = [StatusBubble new];
  return _statusBubble;
}
- (CGFloat)pageCardRadius { return _content.layer.cornerRadius; }
- (NSString*)pageCardEdgeStyle {  // tests: "border=<alpha> shadow=<opacity>" after the window has drawn
  CGFloat a = _content.layer.borderWidth > 0 ? CGColorGetAlpha(_content.layer.borderColor) : 0;
  [_cardEdge displayIfNeeded];
  return [NSString stringWithFormat:@"border=%.2f shadow=%.2f", a, _cardEdge.hidden ? 0 : _cardEdge.layer.shadowOpacity];
}
// Tests: does the shown page fill its card exactly? edge=1: the white backing under the card has the card's frame (else
// it sticks out as a white bar or border). page=1: the page's view (or Chrome-style placeholder) fills the card.
// window=1: a Chrome-style page's own window sits exactly over the card, attached, with the card's corner radius.
// glow=1: no loading glow left on a page that finished loading.
- (NSString*)pageFitState {
  NSView* page = _shown ? [self webViewForItem:_shown] : nil;
  BOOL edge = _cardEdge.hidden || NSEqualRects(_cardEdge.frame, _content.frame);
  BOOL fills = page && !page.hidden && page.superview == _content && NSEqualRects(page.frame, _content.bounds);
  ChromePageHost* host = _shown ? _chromePages[@(_shown.browserId)] : nil;
  BOOL window = YES;
  NSRect pw = NSZeroRect, want = NSZeroRect;
  if (host) {
    NSWindow* p = host.pageWindow;
    want = [self.window convertRectToScreen:[_content convertRect:_content.bounds toView:nil]];
    pw = p.frame;
    window = p.isVisible && p.parentWindow == self.window && NSEqualRects(pw, want) &&
             fabs(p.contentView.layer.cornerRadius - _content.layer.cornerRadius) < 0.01;
  }
  NSUInteger others = 0;  // other page windows left showing over the card (they'd cover the shown page)
  NSRect cardOnScreen = [self.window convertRectToScreen:[_content convertRect:_content.bounds toView:nil]];
  for (NSWindow* c in self.window.childWindows)
    if (c != host.pageWindow && c.isVisible && [NSStringFromClass(c.class) hasPrefix:@"Cef"] &&
        NSIntersectsRect(c.frame, cardOnScreen))
      ++others;
  for (NSNumber* bid in _chromePages)
    if (_chromePages[bid] != host && _chromePages[bid].pageWindow.isVisible && !_chromePages[bid].pageWindow.parentWindow) ++others;
  for (auto& kv : _browsers) {  // another tab's page view (or placeholder) not hidden in the card
    NSView* v = [self pageViewForBrowser:kv.second];
    if (v && v != page && !v.hidden && v.superview == _content && ![_splitItems containsObject:[self itemForBrowserId:kv.first]])
      ++others;
  }
  BOOL glow = _shown.loading || _loadingBarView.superview == nil;
  return [NSString stringWithFormat:@"edge=%d page=%d window=%d glow=%d others=%d card=%.0fx%.0f chrome=%d | edgeFrame=%@ cardFrame=%@ "
                                    @"pageWin=%@ want=%@ radius=%.1f/%.1f",
                                    edge, fills, window, glow, others == 0, NSWidth(_content.frame), NSHeight(_content.frame), host != nil,
                                    NSStringFromRect(_cardEdge.frame), NSStringFromRect(_content.frame), NSStringFromRect(pw),
                                    NSStringFromRect(want), host.pageWindow.contentView.layer.cornerRadius,
                                    _content.layer.cornerRadius];
}
- (NSString*)devToolsSelectedPanelForTest {
  CefRefPtr<CefRequestContext> ctx = [self contextForSpace:_space];
  CefRefPtr<CefValue> v = ctx ? ctx->GetPreference("devtools.preferences") : nullptr;
  CefRefPtr<CefDictionaryValue> d = v && v->GetType() == VTYPE_DICTIONARY ? v->GetDictionary() : nullptr;
  if (!d || !d->HasKey("panel-selected-tab")) return nil;
  return [NSString stringWithUTF8String:d->GetString("panel-selected-tab").ToString().c_str()];
}
- (ChromePageHost*)chromePageOfShownForTest { return _shown ? _chromePages[@(_shown.browserId)] : nil; }
- (ChromePageHost*)makeChromePageInCardForTest:(NSString*)url {
  if (!_client || !_content) return nil;
  ChromePageHost* host = [[ChromePageHost alloc] initWithClient:_client url:url context:[self contextForSpace:_space] hostView:_content];
  if (host.browser) return host;
  [host close];
  return nil;
}
- (NSString*)pageCardEdgeDebug {
  return [NSString stringWithFormat:@"hidden=%d dark=%d radius=%.0f layerShadow=%.2f super=%d", _cardEdge.hidden, IsDark(_cardEdge),
                                    _content.layer.cornerRadius, _cardEdge.layer.shadowOpacity, _cardEdge.superview != nil];
}

// A page's own full screen, as in Arc ("web content" full screen): the window goes into macOS full screen in its own
// Space (unless it's there already), the sidebar, toolbar and window buttons go, and the page fills the whole screen
// with square corners. Leaving it (Esc, the page's own button, or the window leaving full screen) puts everything
// back as it was, including the window's own size when the page took it into full screen.
- (void)browser:(int)browserId pageFullscreen:(BOOL)on {
  if (on == _pageFullscreen) return;
  if (!on && browserId != _pageFullscreenBrowser) return;
  _pageFullscreen = on;
  _pageFullscreenBrowser = on ? browserId : 0;
  BOOL native = [self inNativeFullScreen];
  if (on) {
    if (_sidebarPeeking) [self endSidebarPeek];
    _pageFullscreenSidebarWasHidden = _sidebar.hidden;
    _sidebar.hidden = YES;  // not toggleSidebar: no slide, and the saved choice stays as it was
    _pageFullscreenEnteredNative = !native;
    if (!native) [self toggleNativeFullScreen];
  } else {
    _sidebar.hidden = _pageFullscreenSidebarWasHidden;
    if (_pageFullscreenEnteredNative && native) [self toggleNativeFullScreen];
    _pageFullscreenEnteredNative = NO;
  }
  [self layoutContentArea];
  [self positionWindowButtons];
  [self updateEdgeStrip];
}
- (void)toggleNativeFullScreen {
  ++_nativeFullScreenTogglesForTest;
  if (self.selfTestProfiles) {  // a hidden test window never takes over a screen; it only keeps the state
    _testNativeFullScreen = !_testNativeFullScreen;
    return;
  }
  [self.window toggleFullScreen:nil];
}
- (BOOL)inNativeFullScreen {
  return (self.window.styleMask & NSWindowStyleMaskFullScreen) != 0 || _testNativeFullScreen;
}
- (BOOL)pageFullscreen { return _pageFullscreen; }
- (NSUInteger)nativeFullScreenTogglesForTest { return _nativeFullScreenTogglesForTest; }
// The card's margin depends on full screen (none with the sidebar hidden, as in Arc).
- (void)windowDidEnterFullScreen:(NSNotification*)note {
  if (_sidebarPeeking) [self endSidebarPeek];
  [self layoutContentArea];
}
- (void)windowDidExitFullScreen:(NSNotification*)note {
  if (_sidebarPeeking) [self endSidebarPeek];
  [self layoutContentArea];
  [self positionWindowButtons];
  if (_pageFullscreen) {  // the window left full screen (green button, Ctrl-Cmd-F): the page leaves its own too
    _pageFullscreenEnteredNative = NO;
    auto it = _browsers.find(_pageFullscreenBrowser);
    if (it != _browsers.end()) it->second->GetHost()->ExitFullscreen(true);
    [self browser:_pageFullscreenBrowser pageFullscreen:NO];
  }
}

- (IBAction)toggleFocusMode:(id)sender {
  if (_sidebarPeeking) [self endSidebarPeek];
  _focusMode = !_focusMode;
  if (_focusMode) {
    _sidebarWasHidden = _sidebar.hidden;
    if (!_sidebar.hidden) [self toggleSidebar:nil];
  } else if (_sidebar.hidden && !_sidebarWasHidden) {
    [self toggleSidebar:nil];
  }
  [self layoutContentArea];
  [self positionWindowButtons];  // the window buttons: hidden in focus mode and with the sidebar
}
// View > Exit (Esc), as in Arc (exit:): leaves the context the window is in, the innermost first: a Peek, a page in
// its own full screen, focus mode, the sidebar peeking in. With none of them, or while a field is being typed in
// (the Command Bar, Find, a rename), the item is off, so Esc goes to the page or the field as usual.
- (NSString*)exitContext {
  if (_peek) return @"peek";
  NSResponder* fr = self.window.firstResponder;
  if (self.commandBarWindow.isVisible || ([fr isKindOfClass:NSTextView.class] && ((NSTextView*)fr).isFieldEditor)) return nil;
  if (_pageFullscreen) return @"page";
  if (_focusMode) return @"focus";
  if (_sidebarPeeking) return @"sidebarPeek";
  return nil;
}
- (IBAction)exit:(id)sender {
  NSString* c = [self exitContext];
  if ([c isEqualToString:@"peek"]) {
    [_peek.window close];
  } else if ([c isEqualToString:@"page"]) {
    auto it = _browsers.find(_pageFullscreenBrowser);
    if (it != _browsers.end()) it->second->GetHost()->ExitFullscreen(true);
    else [self browser:_pageFullscreenBrowser pageFullscreen:NO];
  } else if ([c isEqualToString:@"focus"]) {
    [self toggleFocusMode:nil];
  } else if ([c isEqualToString:@"sidebarPeek"]) {
    [self endSidebarPeek];
  }
}
- (ArcItem*)shownItem { return _shown; }

- (void)selectTabAtIndex:(NSUInteger)index {
  NSArray<ArcItem*>* tabs = _space.allTabs;
  if (index == 8 && tabs.count) index = tabs.count - 1;  // Cmd+9 = last item, as in Arc and Chrome
  if (index < tabs.count) [self showItem:tabs[index]];
}

- (IBAction)switchToRecentTab:(id)sender {
  // From the keyboard with Ctrl (or the user's own modifier) still held: open the switcher, as in Arc. Releasing
  // the modifier switches; a quick press-and-release ends up on the same tab as before, without the panel.
  NSEvent* e = NSApp.currentEvent;
  NSEventModifierFlags held = e.type == NSEventTypeKeyDown
                                  ? e.modifierFlags & (NSEventModifierFlagControl | NSEventModifierFlagCommand | NSEventModifierFlagOption)
                                  : 0;
  if (sender && held && (NSEvent.modifierFlags & held) == held) {
    _switcherKey = e.keyCode;
    [self openTabSwitcherHolding:held];
    return;
  }
  ArcItem* best = nil;
  for (ArcItem* t in _space.allTabs) {
    if (t == _shown || !t.lastActiveAt) continue;
    if (!best || [t.lastActiveAt compare:best.lastActiveAt] == NSOrderedDescending) best = t;
  }
  if (best) [self showItem:best];
}

#pragma mark Tab thumbnails (#65)

// Items holding a picture, oldest copy first (weak: closed tabs drop out). Main thread only. Keeps memory bounded
// however many tabs are open: past kTabThumbnailMax pictures, the oldest are thrown away.
static void RememberThumbnailOf(ArcItem* item) {
  static NSPointerArray* order = [NSPointerArray weakObjectsPointerArray];
  for (NSUInteger i = order.count; i-- > 0;)
    if ([order pointerAtIndex:i] == (__bridge void*)item || ![order pointerAtIndex:i]) [order removePointerAtIndex:i];
  [order addPointer:(__bridge void*)item];
  while (order.count > kTabThumbnailMax) {
    ArcItem* oldest = (__bridge ArcItem*)[order pointerAtIndex:0];
    oldest.thumbnail = nil;
    [order removePointerAtIndex:0];
  }
}

// The picture is copied from NotArc's own window by ScreenCaptureKit, asynchronously (tab_thumbnails.mm): the main
// thread only starts the copy. Copies happen 1 s after a tab comes on screen or finishes loading (each switch or load
// restarts the wait, so flipping through tabs copies nothing), when the pointer moves over the sidebar (a hover card
// may follow) and when the Ctrl+Tab switcher opens, at most once every 2 s for the same tab.
- (void)scheduleThumbnailOfShown {
  if (!TabThumbnailsAvailable()) return;
  [_thumbTimer invalidate];
  __weak MainWindowController* weakSelf = self;
  _thumbTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:NO block:^(NSTimer*) {
    MainWindowController* me = weakSelf;
    if (!me) return;
    me->_thumbTimer = nil;
    [me takeThumbnailOf:me->_shown];
  }];
}

- (void)thumbnailAfterLoadOfBrowser:(int)browserId {
  if (_shown && _shown.browserId == browserId) [self scheduleThumbnailOfShown];
}

- (void)refreshThumbnailOfShownIfOlderThan:(NSTimeInterval)age {
  if (!_shown || _thumbTimer) return;  // a copy is already due
  if (_shown.thumbnailTaken && -_shown.thumbnailTaken.timeIntervalSinceNow < age) return;
  [self takeThumbnailOf:_shown];
}

- (void)takeThumbnailOf:(ArcItem*)item {
  if (!TabThumbnailsAvailable() || !item || item != _shown) return;
  if (_thumbPendingSince && -_thumbPendingSince.timeIntervalSinceNow < 5) return;  // one copy at a time
  if (!item.browserId || item.noteID || item.easelID || item.crashed) return;
  NSView* web = [self webViewForItem:item];
  NSWindow* win = web.window;
  if (!win || win != self.window || web.isHiddenOrHasHiddenAncestor || !win.isVisible || win.isMiniaturized || NSApp.isHidden ||
      !(win.occlusionState & NSWindowOcclusionStateVisible))
    return;
  if (web.bounds.size.width < 50 || web.bounds.size.height < 50) return;
  // The top of the page, 4:3, 480 pixels wide (sharp enough for a 280 pt card; about 20-40 KB as JPEG).
  NSRect inWin = [web convertRect:web.bounds toView:nil];
  CGFloat h = MIN(inWin.size.height, inWin.size.width * 0.75);
  NSRect top = NSMakeRect(inWin.origin.x, NSMaxY(inWin) - h, inWin.size.width, h);
  NSUInteger gen = _showGeneration;
  _thumbPendingSince = [NSDate date];
  item.thumbnailTaken = _thumbPendingSince;
  __weak MainWindowController* weakSelf = self;
  __weak ArcItem* weakItem = item;
  TabThumbnailCapture(win, top, 480, ^(NSImage* image) {
    MainWindowController* me = weakSelf;
    if (!me) return;
    me->_thumbPendingSince = nil;
    ArcItem* it = weakItem;
    // A tab switch while the copy was being made may have put another page in the picture: drop it.
    if (!image || !it || me->_showGeneration != gen) return;
    it.thumbnail = image;
    RememberThumbnailOf(it);
    [me updateTabSwitcherTileFor:it];
  });
}

#pragma mark Recent-tab switcher (Ctrl+Tab)

static const CGFloat kSwitcherTileW = 168, kSwitcherThumbH = 126, kSwitcherGap = 10, kSwitcherPad = 14;

// Tabs of this Space, the shown one first, then most recently used first.
- (NSArray<ArcItem*>*)recentTabsForSwitcherMax:(NSUInteger)max {
  ArcItem* shown = _shown;
  NSMutableArray<ArcItem*>* tabs = [NSMutableArray array];
  for (ArcItem* t in _space.allTabs)
    if (t.url.length && (t == shown || t.lastActiveAt)) [tabs addObject:t];
  [tabs sortUsingComparator:^NSComparisonResult(ArcItem* a, ArcItem* b) {
    if (a == shown) return NSOrderedAscending;
    if (b == shown) return NSOrderedDescending;
    return [b.lastActiveAt compare:a.lastActiveAt];
  }];
  if (tabs.count > max) [tabs removeObjectsInRange:NSMakeRange(max, tabs.count - max)];
  return tabs;
}

- (void)fillSwitcherTile:(NSView*)tile item:(ArcItem*)item {
  NSImageView* iv = (NSImageView*)[tile viewWithTag:1];
  if (item.thumbnail) {
    iv.image = item.thumbnail;
    iv.imageScaling = NSImageScaleProportionallyUpOrDown;
    iv.identifier = @"thumbnail";
  } else {  // no picture yet (never shown since launch): the site's icon
    iv.image = [self iconImageForItem:item];
    iv.imageScaling = NSImageScaleNone;
    iv.identifier = @"icon";
  }
}

- (void)openTabSwitcherHolding:(NSEventModifierFlags)mods {
  if (_switcher) {
    [self stepTabSwitcher:1];
    return;
  }
  CGFloat avail = _content.bounds.size.width - 2 * kSwitcherPad;
  NSUInteger fit = (NSUInteger)MAX(2.0, floor((avail + kSwitcherGap) / (kSwitcherTileW + kSwitcherGap)));
  NSArray<ArcItem*>* items = [self recentTabsForSwitcherMax:MIN((NSUInteger)8, fit)];
  if (items.count < 2) return;  // nothing to switch to
  [self hideHoverCard];
  [self refreshThumbnailOfShownIfOlderThan:1];  // the panel is its own window, so it never shows up in the copy
  _switcherItems = items;
  _switcherMods = mods;
  CGFloat w = items.count * kSwitcherTileW + (items.count - 1) * kSwitcherGap + 2 * kSwitcherPad;
  CGFloat h = kSwitcherThumbH + 30 + 2 * kSwitcherPad;
  _switcher = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, w, h)
                                         styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                           backing:NSBackingStoreBuffered
                                             defer:NO];
  _switcher.backgroundColor = NSColor.clearColor;
  _switcher.opaque = NO;
  _switcher.hasShadow = YES;
  if (self.selfTestProfiles) {  // hidden test runs: never on screen, never clickable
    _switcher.alphaValue = 0.01;
    _switcher.ignoresMouseEvents = YES;
  }
  NSVisualEffectView* card = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, w, h)];
  card.material = NSVisualEffectMaterialHUDWindow;
  _switcher.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];  // always the dark HUD, as in Arc
  card.state = NSVisualEffectStateActive;
  card.wantsLayer = YES;
  card.layer.cornerRadius = 14;
  card.layer.masksToBounds = YES;
  _switcher.contentView = card;
  _switcherTiles = [NSMutableArray array];
  for (NSUInteger i = 0; i < items.count; ++i) {
    NSView* tile = [[NSView alloc] initWithFrame:NSMakeRect(kSwitcherPad + i * (kSwitcherTileW + kSwitcherGap), kSwitcherPad - 4,
                                                            kSwitcherTileW, kSwitcherThumbH + 34)];
    tile.wantsLayer = YES;
    tile.layer.cornerRadius = 10;
    NSImageView* iv = [[NSImageView alloc] initWithFrame:NSMakeRect(6, 30, kSwitcherTileW - 12, kSwitcherThumbH - 2)];
    iv.tag = 1;
    iv.wantsLayer = YES;
    iv.layer.cornerRadius = 6;
    iv.layer.masksToBounds = YES;
    iv.layer.backgroundColor = [NSColor.labelColor colorWithAlphaComponent:0.06].CGColor;
    // each picture floats with a small shadow (a holder carries it; the image itself is clipped to its corners)
    NSView* holder = [[NSView alloc] initWithFrame:iv.frame];
    holder.wantsLayer = YES;
    holder.layer.shadowColor = NSColor.blackColor.CGColor;
    holder.layer.shadowOpacity = 0.35;
    holder.layer.shadowRadius = 6;
    holder.layer.shadowOffset = CGSizeMake(0, -2);
    CGPathRef sp = CGPathCreateWithRoundedRect(CGRectMake(0, 0, iv.frame.size.width, iv.frame.size.height), 6, 6, NULL);
    holder.layer.shadowPath = sp;
    CGPathRelease(sp);
    holder.identifier = @"switcherShadow";
    [tile addSubview:holder];
    [tile addSubview:iv];
    // under each picture: the site's icon and the title, centred, in white (the panel is always the dark HUD)
    NSTextField* title = [NSTextField labelWithString:items[i].displayTitle ?: items[i].url];
    title.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    title.textColor = [NSColor colorWithWhite:1 alpha:0.9];
    title.lineBreakMode = NSLineBreakByTruncatingTail;
    NSImageView* fav = [NSImageView imageViewWithImage:[self iconImageForItem:items[i]] ?: [NSImage imageWithSystemSymbolName:@"globe" accessibilityDescription:nil]];
    fav.imageScaling = NSImageScaleProportionallyUpOrDown;
    fav.frame = NSMakeRect(0, 0, 14, 14);
    fav.identifier = @"switcherIcon";
    CGFloat tw = MIN(ceil(title.fittingSize.width), kSwitcherTileW - 12 - 20);
    CGFloat x0 = round((kSwitcherTileW - (14 + 6 + tw)) / 2);
    fav.frame = NSMakeRect(x0, 8, 14, 14);
    title.frame = NSMakeRect(x0 + 20, 6, tw, 18);
    [tile addSubview:fav];
    [tile addSubview:title];
    [self fillSwitcherTile:tile item:items[i]];
    NSClickGestureRecognizer* click = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(switcherTileClicked:)];
    [tile addGestureRecognizer:click];
    [card addSubview:tile];
    [_switcherTiles addObject:tile];
  }
  _switcherIndex = 1;
  [self updateSwitcherSelection];
  NSRect c = [self.window convertRectToScreen:[_content convertRect:_content.bounds toView:nil]];
  [_switcher setFrameOrigin:NSMakePoint(round(NSMidX(c) - w / 2), round(NSMidY(c) - h / 2))];
  if (!mods) {
    [self revealTabSwitcher];
    return;
  }
  __weak MainWindowController* weakSelf = self;
  _switcherMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown | NSEventMaskFlagsChanged | NSEventMaskLeftMouseDown
                                                            handler:^NSEvent*(NSEvent* ev) {
    MainWindowController* me = weakSelf;
    if (!me || !me->_switcher) return ev;
    if (ev.type == NSEventTypeFlagsChanged) {
      if ((ev.modifierFlags & me->_switcherMods) != me->_switcherMods) [me commitTabSwitcher];  // let go: switch
      return ev;
    }
    if (ev.type == NSEventTypeLeftMouseDown) {
      if (ev.window != me->_switcher) [me cancelTabSwitcher];
      return ev;
    }
    BOOL back = (ev.modifierFlags & NSEventModifierFlagShift) != 0;
    switch (ev.keyCode) {
      case 53: [me cancelTabSwitcher]; break;                               // Esc
      case 36: case 76: [me commitTabSwitcher]; break;                      // Return, Enter
      case 123: case 126: [me stepTabSwitcher:-1]; break;                   // Left, Up
      case 124: case 125: [me stepTabSwitcher:1]; break;                    // Right, Down
      default:
        if (ev.keyCode == 48 || ev.keyCode == me->_switcherKey) [me stepTabSwitcher:back ? -1 : 1];  // Tab again
        break;
    }
    return nil;  // keys never reach the page while the switcher is up
  }];
  _switcherResignObserver = [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidResignActiveNotification
                                                                            object:nil
                                                                             queue:NSOperationQueue.mainQueue
                                                                        usingBlock:^(NSNotification*) { [weakSelf cancelTabSwitcher]; }];
  // A quick press-and-release switches without the panel ever flashing up.
  _switcherRevealTimer = [NSTimer scheduledTimerWithTimeInterval:0.12 repeats:NO block:^(NSTimer*) {
    MainWindowController* me = weakSelf;
    if (!me || !me->_switcher) return;
    me->_switcherRevealTimer = nil;
    if ((NSEvent.modifierFlags & me->_switcherMods) != me->_switcherMods) [me commitTabSwitcher];  // release we missed
    else [me revealTabSwitcher];
  }];
}

- (void)revealTabSwitcher {
  if (!_switcher || _switcher.parentWindow) return;
  [self.window addChildWindow:_switcher ordered:NSWindowAbove];
  [_switcher orderFront:nil];
}

- (void)updateSwitcherSelection {
  for (NSUInteger i = 0; i < _switcherTiles.count; ++i) {
    CALayer* l = _switcherTiles[i].layer;
    BOOL on = (NSInteger)i == _switcherIndex;
    // Arc's switcher (like the macOS app switcher): the chosen item sits on a soft light rounded plate, no accent.
    l.backgroundColor = on ? [NSColor colorWithWhite:1 alpha:0.16].CGColor : NSColor.clearColor.CGColor;
    l.borderWidth = 0;
  }
}

- (NSString*)tabSwitcherStyle {  // tests (V33)
  NSUInteger shadows = 0, icons = 0;
  for (NSView* t in _switcherTiles)
    for (NSView* v in t.subviews) {
      if ([v.identifier isEqual:@"switcherShadow"]) ++shadows;
      if ([v.identifier isEqual:@"switcherIcon"]) ++icons;
    }
  BOOL neutral = NO;
  if (_switcherIndex >= 0 && (NSUInteger)_switcherIndex < _switcherTiles.count) {
    CALayer* l = _switcherTiles[_switcherIndex].layer;
    neutral = l.borderWidth == 0 && l.backgroundColor != nil;
  }
  return [NSString stringWithFormat:@"tiles=%lu shadows=%lu icons=%lu neutral=%d", (unsigned long)_switcherTiles.count,
                                    (unsigned long)shadows, (unsigned long)icons, neutral];
}
- (void)updateTabSwitcherTileFor:(ArcItem*)item {
  NSUInteger i = [_switcherItems indexOfObjectIdenticalTo:item];
  if (_switcher && i != NSNotFound) [self fillSwitcherTile:_switcherTiles[i] item:item];
}

- (void)stepTabSwitcher:(NSInteger)delta {
  if (!_switcher) return;
  NSInteger n = (NSInteger)_switcherItems.count;
  _switcherIndex = ((_switcherIndex + delta) % n + n) % n;
  [self updateSwitcherSelection];
}

- (void)switcherTileClicked:(NSClickGestureRecognizer*)g {
  NSUInteger i = [_switcherTiles indexOfObjectIdenticalTo:g.view];
  if (i == NSNotFound) return;
  _switcherIndex = (NSInteger)i;
  [self commitTabSwitcher];
}

- (void)closeTabSwitcher {
  if (_switcherMonitor) [NSEvent removeMonitor:_switcherMonitor];
  _switcherMonitor = nil;
  if (_switcherResignObserver) [NSNotificationCenter.defaultCenter removeObserver:_switcherResignObserver];
  _switcherResignObserver = nil;
  [_switcherRevealTimer invalidate];
  _switcherRevealTimer = nil;
  if (_switcher.parentWindow) [self.window removeChildWindow:_switcher];
  [_switcher orderOut:nil];
  _switcher = nil;
  _switcherItems = nil;
  _switcherTiles = nil;
}

- (void)commitTabSwitcher {
  if (!_switcher) return;
  ArcItem* pick = _switcherIndex >= 0 && _switcherIndex < (NSInteger)_switcherItems.count ? _switcherItems[_switcherIndex] : nil;
  [self closeTabSwitcher];
  if (pick && pick != _shown && [_space.allTabs containsObject:pick]) [self showItem:pick];
}

- (void)cancelTabSwitcher { [self closeTabSwitcher]; }

- (BOOL)tabSwitcherShown { return _switcher != nil && _switcher.isVisible; }
- (NSArray<ArcItem*>*)tabSwitcherItems { return _switcherItems; }
- (ArcItem*)tabSwitcherSelection {
  return _switcher && _switcherIndex < (NSInteger)_switcherItems.count ? _switcherItems[_switcherIndex] : nil;
}
- (BOOL)tabSwitcherShowsThumbnailFor:(ArcItem*)item {
  NSUInteger i = [_switcherItems indexOfObjectIdenticalTo:item];
  if (!_switcher || i == NSNotFound) return NO;
  NSImageView* iv = (NSImageView*)[_switcherTiles[i] viewWithTag:1];
  return [iv.identifier isEqualToString:@"thumbnail"] && iv.image == item.thumbnail;
}

- (IBAction)pasteAndGo:(id)sender {
  NSString* text = [[NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString]
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  if (text.length) [self openInNewTab:text];
}

- (IBAction)printPage:(id)sender {
  if (auto b = [self currentBrowser]) b->GetHost()->Print();
}
- (IBAction)selectTabFromMenu:(NSMenuItem*)sender { [self selectTabAtIndex:sender.tag]; }

- (void)stepTab:(NSInteger)delta {
  NSArray<ArcItem*>* tabs = _space.allTabs;
  if (!tabs.count) return;
  NSInteger i = _shown ? (NSInteger)[tabs indexOfObject:_shown] : -1;
  if (i == NSNotFound) i = -1;
  i = (i + delta + (NSInteger)tabs.count) % (NSInteger)tabs.count;
  [self showItem:tabs[i]];
}
- (IBAction)nextTab:(id)sender { [self stepTab:1]; }
- (IBAction)previousTab:(id)sender { [self stepTab:-1]; }

// Archives every Today tab in the current Space (Arc: "Clear unpinned tabs").
- (IBAction)clearToday:(id)sender {
  NSMutableArray* flying = [NSMutableArray array];  // V65: archived rows fly to the Library button
  for (ArcItem* item in _space.unpinned.children)
    if (!item.isFolder) [flying addObject:item];
  [(SidebarOutlineView*)_outline flyItemsToLibrary:flying];
  for (ArcItem* item in [_space.unpinned.children copy]) {
    if (item.isFolder) continue;
    if (item.isSplit) {
      for (ArcItem* pane in item.children) {
        [self archiveItem:pane space:_space reason:@"manual"];
        [self unloadItem:pane];
        if (pane == _shown) _shown = nil;
      }
      [_space.unpinned.children removeObject:item];
      continue;
    }
    [self archiveItem:item space:_space reason:@"manual"];
    [self unloadItem:item];
    [_space.unpinned.children removeObject:item];
    if (item == _shown) _shown = nil;
  }
  [_outline reloadItem:_space.unpinned reloadChildren:YES];
  [self scheduleSave];
  if (!_shown) {
    ArcItem* first = _space.allTabs.firstObject;
    if (first) [self showItem:first];
    else [self layoutPanes];
  }
}

- (IBAction)focusPaneFromMenu:(NSMenuItem*)sender {
  if (![_splitItems containsObject:_shown] || (NSUInteger)sender.tag >= _splitItems.count) return;
  [self showItem:_splitItems[sender.tag]];
  if (auto b = [self currentBrowser]) b->GetHost()->SetFocus(true);
}

// Arc closes Peek when you click outside it.
- (void)windowDidBecomeKey:(NSNotification*)note {
  if (note.object == self.window && _peek) [_peek.window close];
}
// Arc dims the sidebar's text and icons while its window isn't the active one; the Space colour stays.
- (void)windowDidResignMain:(NSNotification*)note {
  [self positionWindowButtons];  // AppKit lays the title bar out again on main changes
  [self applyWindowActive];
  [self watchActiveWindowChanges];
}
// The main/key window changes after this window's own resign note (a page window becomes main a moment later), and
// another app coming in front changes nothing in this window: look again on each of those.
- (void)watchActiveWindowChanges {
  if (_activeWatchers) return;
  __weak MainWindowController* weakSelf = self;
  void (^again)(NSNotification*) = ^(NSNotification*) {
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf applyWindowActive]; });
  };
  NSNotificationCenter* nc = NSNotificationCenter.defaultCenter;
  _activeWatchers = @[
    [nc addObserverForName:NSWindowDidBecomeMainNotification object:nil queue:nil usingBlock:again],
    [nc addObserverForName:NSWindowDidBecomeKeyNotification object:nil queue:nil usingBlock:again],
    [nc addObserverForName:NSApplicationDidResignActiveNotification object:nil queue:nil usingBlock:again],
    [nc addObserverForName:NSApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:again],
  ];
}
// Arc dims the sidebar only when its window really isn't the active one (another app or another window in front).
// A Chrome-style page is a child window of its own and becomes main and key when it's clicked (Omar, Dec 15: clicking
// into the page dimmed the sidebar); a page window of this window counts as this window.
BOOL WindowLooksActive(NSWindow* window, NSWindow* mainWindow, NSWindow* keyWindow, BOOL appActive) {
  if (!appActive || !window) return NO;
  for (NSWindow* w in @[ mainWindow ?: (id)NSNull.null, keyWindow ?: (id)NSNull.null ]) {
    if (![w isKindOfClass:NSWindow.class]) continue;
    for (NSWindow* p = w; p; p = p.parentWindow)
      if (p == window) return YES;
  }
  return NO;
}

- (void)applyWindowActive {
  [self applyWindowActiveMain:NSApp.mainWindow key:NSApp.keyWindow appActive:NSApp.isActive];
}
- (BOOL)sidebarDimmedForMain:(NSWindow*)main key:(NSWindow*)key appActive:(BOOL)appActive {  // tests
  [self applyWindowActiveMain:main key:key appActive:appActive];
  BOOL dimmed = _sidebarScroll.alphaValue < 0.9 && _addressPill.alphaValue < 0.9 && _spaceBar.alphaValue < 0.9;
  [self applyWindowActive];
  return dimmed;
}
- (void)applyWindowActiveMain:(NSWindow*)main key:(NSWindow*)key appActive:(BOOL)appActive {
  BOOL active = WindowLooksActive(self.window, main, key, appActive) || (self.selfTestProfiles && !_testInactive &&
                                                                         main == NSApp.mainWindow && key == NSApp.keyWindow);
  CGFloat a = active ? 1 : 0.55;
  for (NSView* v in @[ _sidebarNav ?: [NSNull null], _addressPill ?: [NSNull null], _favGrid ?: [NSNull null],
                       _spaceHeader ?: [NSNull null], _sidebarScroll ?: [NSNull null], _spaceBar ?: [NSNull null],
                       _mediaBar ?: [NSNull null], _library ?: [NSNull null] ])
    if ([v isKindOfClass:NSView.class]) v.alphaValue = a;
}
- (BOOL)sidebarDimmedForTest:(BOOL)inactive {  // tests (V8): returns whether the sidebar dimmed
  _testInactive = inactive;
  [self applyWindowActive];
  BOOL dimmed = _sidebarScroll.alphaValue < 0.9 && _addressPill.alphaValue < 0.9 && _spaceBar.alphaValue < 0.9;
  return dimmed;
}

- (BOOL)windowDragsFromPoint:(NSPoint)p {
  if ([self inNativeFullScreen] || _pageFullscreen) return NO;  // a full-screen window doesn't move
  NSView* frame = self.window.contentView.superview;
  NSView* hit = [frame hitTest:p];
  if (!hit) return NO;
  // As in Arc 1.177 (recorded Dec 15 2026): the bare parts of the sidebar (its top, the empty list below the last tab)
  // and the strip above the page card move the window. The margin beside and below the card doesn't, nor does the
  // left-edge peek strip when the sidebar is hidden.
  if (hit == _sidebar || hit == _sidebarNav || hit == _sidebarScroll || hit == _sidebarScroll.contentView) return YES;
  if (hit == frame || hit == self.window.contentView || hit == _themeView ||
      ([hit isKindOfClass:NSVisualEffectView.class] && hit.superview == self.window.contentView)) {
    NSRect card = [_content convertRect:_content.bounds toView:nil];
    return p.y >= NSMaxY(card);
  }
  if (hit == _outline) return [_outline rowAtPoint:[_outline convertPoint:p fromView:nil]] < 0;
  return NO;
}

// Whether a press at `p` lands on the page card (the page's own: never a window drag, also in the title bar strip).
- (BOOL)pressIsOnPage:(NSPoint)p {
  NSView* hit = [self.window.contentView.superview hitTest:p];
  return hit && (hit == _content || [hit isDescendantOf:_content]);
}

- (NSDictionary<NSString*, NSValue*>*)windowDragPointsForTest {
  NSView* root = self.window.contentView;
  NSRect b = root.bounds, card = _content.frame;
  NSMutableDictionary* d = [NSMutableDictionary dictionary];
  auto put = ^(NSString* name, CGFloat x, CGFloat y) { d[name] = [NSValue valueWithPoint:[root convertPoint:NSMakePoint(x, y) toView:nil]]; };
  if (!_sidebar.hidden) {
    // Between the window buttons' line and the address pill, clear of the nav buttons.
    put(@"sidebarTop", 130, NSMaxY(b) - 4);
    // Below the last row of the tab list.
    NSRect last = _outline.numberOfRows ? [_outline rectOfRow:_outline.numberOfRows - 1] : NSZeroRect;
    NSRect lastIn = [root convertRect:last fromView:_outline];
    NSRect list = [root convertRect:_sidebarScroll.bounds fromView:_sidebarScroll];
    // Only when the list has room below its last tab (a full list has no empty space to press).
    CGFloat y = _outline.numberOfRows ? NSMinY(lastIn) - 20 : NSMidY(list);
    if (y > NSMinY(list) + 6) put(@"sidebarEmpty", NSMidX(list), MIN(y, NSMaxY(list) - 6));
    put(@"cardLeft", NSMinX(card) - 1, NSMidY(card));
    // The reload button itself (the nav row also holds the toggle and the narrow sidebar's "..." button).
    NSRect reload = [root convertRect:_navReload.frame fromView:_sidebarNav];
    put(@"button", NSMidX(reload), NSMidY(reload));
    NSRect pill = [root convertRect:_addressPill.bounds fromView:_addressPill];
    put(@"pill", NSMidX(pill) - 30, NSMidY(pill));
  } else {
    put(@"cardLeft", NSMinX(card) / 2 + 3.5, NSMidY(card));  // the margin, clear of the 6 pt peek strip
  }
  put(@"cardTop", NSMidX(card), (NSMaxY(card) + NSMaxY(b)) / 2);
  put(@"cardRight", (NSMaxX(card) + NSMaxX(b)) / 2, NSMidY(card));
  put(@"cardBottom", NSMidX(card), NSMinY(card) / 2);
  put(@"page", NSMidX(card), NSMidY(card));
  put(@"pageTop", NSMidX(card), NSMaxY(card) - 6);
  return d;
}

- (void)setCountsWindowDragsForTest:(BOOL)on {
  ((NotArcBrowserWindow*)self.window).countsWindowDrags = on;
}
- (NSInteger)windowDragsForTest {
  return [self.window isKindOfClass:NotArcBrowserWindow.class] ? ((NotArcBrowserWindow*)self.window).windowDrags : -1;
}

#pragma mark Context menus

- (void)handleLinkCommand:(int)command url:(NSString*)url fromBrowser:(int)browserId {
  [self handleLinkCommand:command url:url text:nil fromBrowser:browserId];
}
- (void)handleLinkCommand:(int)command url:(NSString*)url text:(NSString*)text fromBrowser:(int)browserId {
  [self handleLinkCommand:command url:url text:text at:NSMakePoint(-1, -1) fromBrowser:browserId];
}
- (NSString*)lastLookUpForTest { return _lastLookUp; }
- (NSString*)lastSpokenForTest { return _lastSpoken; }
- (NSData*)lastCaptureForTest { return _lastCapture; }
- (void)rightClickPageForTest:(ArcItem*)item x:(int)x y:(int)y {
  auto it = _browsers.find(item.browserId);
  if (it == _browsers.end()) return;
  CefMouseEvent m;
  m.x = x;
  m.y = y;
  it->second->GetHost()->SendMouseMoveEvent(m, false);
  it->second->GetHost()->SendMouseClickEvent(m, MBT_RIGHT, false, 1);
  it->second->GetHost()->SendMouseClickEvent(m, MBT_RIGHT, true, 1);
}
// Speech > Start Speaking / Stop Speaking, one voice for the whole app as in macOS. Never aloud in self-tests.
static NSSpeechSynthesizer* PageSpeech(void) {
  static NSSpeechSynthesizer* speech;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  if (!speech) speech = [[NSSpeechSynthesizer alloc] initWithVoice:nil];
#pragma clang diagnostic pop
  return speech;
}
// Arc's page menu commands that aren't about one address (shots/arc/16/ctx-*): YES when handled.
- (BOOL)handlePageMenuCommand:(int)command url:(NSString*)url text:(NSString*)text at:(NSPoint)at from:(ArcItem*)from
                      browser:(CefRefPtr<CefBrowser>)b {
  switch (command) {
    case BrowserClient::kPageBack: if (b && b->CanGoBack()) b->GoBack(); return YES;
    case BrowserClient::kPageForward: if (b && b->CanGoForward()) b->GoForward(); return YES;
    case BrowserClient::kPageReload: if (b) b->Reload(); return YES;
    case BrowserClient::kPagePrint: if (b) b->GetHost()->Print(); return YES;
    case BrowserClient::kSelectionCopy: if (b && b->GetFocusedFrame()) b->GetFocusedFrame()->Copy(); return YES;
    case BrowserClient::kPageSaveAs:
    case BrowserClient::kPageCast:
      if (from && from != _shown) [self showItem:from];
      if (command == BrowserClient::kPageCast) [self castPage:nil];
      else [self savePageAs:nil];
      return YES;
    case BrowserClient::kInspect:
      if (!b || self.selfTestProfiles) return YES;  // no Developer Tools window in test runs
      {
        CefWindowInfo info;
        CefBrowserSettings settings;
        b->GetHost()->ShowDevTools(info, nullptr, settings, at.x >= 0 ? CefPoint((int)at.x, (int)at.y) : CefPoint());
      }
      return YES;
    case BrowserClient::kSelectionLookUp: {
      _lastLookUp = [text copy];
      if (self.selfTestProfiles || !text.length) return YES;
      NSView* v = [self webViewForItem:from ?: _shown];
      NSPoint p = NSMakePoint(MAX(at.x, 0), v.isFlipped ? MAX(at.y, 0) : NSHeight(v.bounds) - MAX(at.y, 0));
      [v showDefinitionForAttributedString:[[NSAttributedString alloc] initWithString:text] atPoint:p];
      return YES;
    }
    case BrowserClient::kSpeechStart: {
      _lastSpoken = [text copy];
      if (self.selfTestProfiles || !text.length) return YES;
      NSSpeechSynthesizer* speech = PageSpeech();
      [speech stopSpeaking];
      BrowserClient::SetSpeaking([speech startSpeakingString:text]);
      __block id watch = nil;  // the menu greys Stop Speaking again once it has finished
      watch = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer* timer) {
        if (PageSpeech().isSpeaking) return;
        BrowserClient::SetSpeaking(false);
        [timer invalidate];
        watch = nil;
      }];
      return YES;
    }
    case BrowserClient::kSpeechStop:
      [PageSpeech() stopSpeaking];
      BrowserClient::SetSpeaking(false);
      return YES;
  }
  return NO;
}
// Capture Image…: a capture of just the image under the pointer, like Capture Area around it.
- (void)captureImageAt:(NSPoint)at in:(ArcItem*)from {
  if (from && from != _shown) [self showItem:from];
  ArcItem* page = _shown;
  NSString* js = [NSString stringWithFormat:@"(()=>{let e=document.elementFromPoint(%d,%d);while(e&&e.tagName!=='IMG')"
                                            @"e=e.parentElement;if(!e)return null;const r=e.getBoundingClientRect();"
                                            @"return [r.left,r.top,r.width,r.height];})()",
                                            (int)at.x, (int)at.y];
  __weak MainWindowController* weakSelf = self;
  [self devtools:page method:@"Runtime.evaluate" params:@{@"expression" : js, @"returnByValue" : @YES}
            done:^(NSDictionary* r) {
              NSArray* v = r[@"result"][@"value"];
              MainWindowController* me = weakSelf;
              if (!me || ![v isKindOfClass:NSArray.class] || v.count != 4) { NSBeep(); return; }
              NSRect rect = NSMakeRect([v[0] doubleValue], [v[1] doubleValue], [v[2] doubleValue], [v[3] doubleValue]);
              [me capture:@"area" rect:rect done:^(NSData* png) { [weakSelf deliverCapture:png]; }];
            }];
}
// Right-click actions on links, images, the page and selected text (#70), as Arc 1.177 has them.
- (void)handleLinkCommand:(int)command url:(NSString*)url text:(NSString*)text at:(NSPoint)at fromBrowser:(int)browserId {
  {
    auto bit = _browsers.find(browserId);
    CefRefPtr<CefBrowser> b = bit != _browsers.end() ? bit->second : nullptr;
    if ([self handlePageMenuCommand:command url:url text:text at:at from:[self itemForBrowser:browserId] browser:b]) return;
  }
  if (command == BrowserClient::kSelectionSearch) {
    NSString* q = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    q = [q stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet];
    q = [[q stringByReplacingOccurrencesOfString:@"&" withString:@"%26"] stringByReplacingOccurrencesOfString:@"+" withString:@"%2B"];
    if (q.length) [self openInNewTab:SearchURLForQuery(q)];
    return;
  }
  if (!url.length) return;
  ArcItem* from = [self itemForBrowser:browserId];
  NSPasteboard* pb = [self copyPasteboard];
  switch (command) {
    case BrowserClient::kImageOpen: [self openInNewTab:url]; return;
    case BrowserClient::kLinkCopyAddress:
      [pb clearContents];
      [pb setString:url forType:NSPasteboardTypeString];
      return;
    case BrowserClient::kLinkSaveAs: {  // Save Link As…: the download asks where (OnBeforeDownload)
      BrowserClient::AskWhereToSave(url.UTF8String);
      auto it = _browsers.find(browserId);
      if (it != _browsers.end() && !self.selfTestProfiles) it->second->GetHost()->StartDownload(url.UTF8String);
      return;
    }
    case BrowserClient::kLinkNewWindow: {
      NSUInteger before = _space.unpinned.children.count;
      [self openInNewTab:url background:YES];
      if (_space.unpinned.children.count == before + 1) [self openNewWindowShowing:_space.unpinned.children.firstObject];
      return;
    }
    case BrowserClient::kLinkIncognito: [self openIncognitoWindow:url]; return;
    case BrowserClient::kPageViewSource:
      if ([url hasPrefix:@"http"]) [self openInNewTab:[@"view-source:" stringByAppendingString:url]];
      return;
    case BrowserClient::kImageCapture: [self captureImageAt:at in:from]; return;
    case BrowserClient::kImageSearch: {
      NSString* enc = [url stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.alphanumericCharacterSet];
      [self openInNewTab:[SearchEngineName() isEqual:@"Bing"]
                             ? [@"https://www.bing.com/images/search?view=detailv2&iss=sbi&q=imgurl:" stringByAppendingString:enc]
                             : [@"https://lens.google.com/uploadbyurl?url=" stringByAppendingString:enc]];
      return;
    }
    case BrowserClient::kImageCopyAddress:
    case BrowserClient::kPageCopyURL:
      [pb clearContents];
      [pb setString:url forType:NSPasteboardTypeString];
      return;
    case BrowserClient::kPageCopyMarkdown: {
      NSString* title = [(from.displayTitle ?: url) stringByReplacingOccurrencesOfString:@"]" withString:@"\\]"];
      [pb clearContents];
      [pb setString:[NSString stringWithFormat:@"[%@](%@)", title, url] forType:NSPasteboardTypeString];
      return;
    }
    case BrowserClient::kImageSave: {  // Save Image As…: the download asks where (OnBeforeDownload)
      BrowserClient::AskWhereToSave(url.UTF8String);
      auto it = _browsers.find(browserId);
      if (it != _browsers.end() && !self.selfTestProfiles) it->second->GetHost()->StartDownload(url.UTF8String);
      return;
    }
    case BrowserClient::kImageCopy: {
      auto it = _browsers.find(browserId);
      CefRefPtr<CefRequestContext> ctx = it != _browsers.end() ? it->second->GetHost()->GetRequestContext() : nullptr;
      __weak MainWindowController* weakSelf = self;
      void (^got)(NSInteger, NSData*, NSString*) = ^(NSInteger status, NSData* body, NSString*) {
        NSImage* img = status == 200 && body.length ? [[NSImage alloc] initWithData:body] : nil;
        MainWindowController* me = weakSelf;
        if (!img || !me) { NSBeep(); return; }
        NSPasteboard* p = [me copyPasteboard];
        [p clearContents];
        [p writeObjects:@[ img ]];
        me->_lastCopiedImageSize = img.size;
      };
      if ([url hasPrefix:@"data:"]) {  // inline images: no request needed
        NSData* d = [NSData dataWithContentsOfURL:[NSURL URLWithString:url]];
        got(d ? 200 : 0, d, url);
      } else {
        SpaceFetch(ctx, url, nil, got);
      }
      return;
    }
    case BrowserClient::kPageCapture:
      if (from && from != _shown) [self showItem:from];
      [self captureVisiblePage:nil];
      return;
    case BrowserClient::kPageTranslate:
      if (from && from != _shown) [self showItem:from];
      [self translatePage:nil];
      return;
    case BrowserClient::kPageBoost:
      if (from && from != _shown) [self showItem:from];
      [self editBoost:nil];
      return;
  }
  switch (command) {
    case BrowserClient::kLinkNewTab: [self openInNewTab:url]; break;
    case BrowserClient::kLinkBackgroundTab: [self openInNewTab:url background:YES]; break;
    case BrowserClient::kLinkSplit: {
      ArcItem* from = [self itemForBrowser:browserId];
      if (from && from != _shown) [self showItem:from];
      [self openInSplit:url horizontal:NO before:NO];
      break;
    }
    case BrowserClient::kLinkPeek: [self openPeek:url]; break;
    case BrowserClient::kLinkLittle: [self openLittleWindow:url]; break;
    case BrowserClient::kLinkCopyMarkdown: {
      [NSPasteboard.generalPasteboard clearContents];
      [NSPasteboard.generalPasteboard setString:[NSString stringWithFormat:@"[%@](%@)", url, url]
                                        forType:NSPasteboardTypeString];
      break;
    }
  }
}

- (void)menuNeedsUpdate:(NSMenu*)menu {
  if (menu != _outline.menu) return;
  [menu removeAllItems];
  ArcItem* item = _outline.clickedRow >= 0 ? [_outline itemAtRow:_outline.clickedRow] : nil;
  NSArray<ArcItem*>* selected = [self selectedSidebarItems];
  NSMenu* built = item && selected.count > 1 && [selected containsObject:item] ? [self sidebarMenuForItems:selected]
                  : (item ? [self sidebarMenuForItem:item] : nil);
  for (NSMenuItem* mi in [built.itemArray copy]) {
    [built removeItem:mi];
    [menu addItem:mi];
  }
}

#pragma mark Multi-select

- (NSArray<ArcItem*>*)selectedSidebarItems {
  NSMutableArray<ArcItem*>* out = [NSMutableArray array];
  [_outline.selectedRowIndexes enumerateIndexesUsingBlock:^(NSUInteger row, BOOL*) {
    ArcItem* it = [_outline itemAtRow:row];
    if (it && !it.isSection) [out addObject:it];
  }];
  return out;
}

- (void)selectSidebarItems:(NSArray<ArcItem*>*)items {
  NSMutableIndexSet* rows = [NSMutableIndexSet indexSet];
  for (ArcItem* it in items) {
    NSInteger r = [_outline rowForItem:it];
    if (r >= 0) [rows addIndex:r];
  }
  [_outline selectRowIndexes:rows byExtendingSelection:NO];
}

// Tabs inside selected folders/splits count too, once each.
- (NSArray<ArcItem*>*)tabsIn:(NSArray<ArcItem*>*)items {
  NSMutableOrderedSet<ArcItem*>* tabs = [NSMutableOrderedSet orderedSet];
  NSMutableArray* stack = [items.reverseObjectEnumerator.allObjects mutableCopy];
  while (stack.count) {
    ArcItem* t = stack.lastObject;
    [stack removeLastObject];
    if (t.url.length) [tabs addObject:t];
    [stack addObjectsFromArray:t.children.reverseObjectEnumerator.allObjects];
  }
  return tabs.array;
}

- (NSString*)linksForItems:(NSArray<ArcItem*>*)items markdown:(BOOL)markdown {
  NSMutableArray* lines = [NSMutableArray array];
  for (ArcItem* t in [self tabsIn:items]) {
    NSString* url = [self itemCurrentURL:t];
    if (!markdown) [lines addObject:url];
    else
      [lines addObject:[NSString stringWithFormat:@"- [%@](%@)",
                        [t.displayTitle ?: url stringByReplacingOccurrencesOfString:@"]" withString:@"\\]"], url]];
  }
  return [lines componentsJoinedByString:@"\n"];
}

- (void)archiveItems:(NSArray<ArcItem*>*)items {
  for (ArcItem* item in [self tabsIn:items]) {
    BOOL isToday = Contains(_space.unpinned, item);
    if ([self parentOfItem:item].isSplit) [self detachFromSplit:item keep:!isToday];
    if (isToday) [self archiveItem:item space:_space reason:@"manual"];
    [self unloadItem:item];
    if (!isToday && item.pinnedURL.length) {
      item.url = item.pinnedURL;
      item.liveTitle = nil;
    }
    if (isToday) RemoveItem(_space.unpinned, item);
    if (item == _shown) _shown = nil;
  }
  // Folders left empty in Today go too (Today folders only exist when imported from Arc).
  [_outline reloadData];
  for (ArcItem* section in [self sectionsOfSpace:_space]) [_outline expandItem:section];
  [self scheduleSave];
  if (!_shown) {
    ArcItem* next = nil;
    for (ArcItem* t in _space.allTabs)
      if (!next && t.browserId) next = t;
    if (next) [self showItem:next];
    else [_outline deselectAll:nil];
  } else {
    [self selectSidebarRowFor:_shown];
  }
}

- (ArcItem*)newFolderWithItems:(NSArray<ArcItem*>*)items {
  if (!items.count || !_space) return nil;
  ArcItem* folder = [ArcItem new];
  folder.itemID = NSUUID.UUID.UUIDString;
  folder.title = @"New Folder";
  folder.isFolder = YES;
  folder.children = [NSMutableArray array];
  // Put it where the first pinned item sits, else at the end of Pinned.
  ArcItem* parent = _space.pinned;
  NSUInteger index = _space.pinned.children.count;
  for (ArcItem* it in items) {
    ArcItem* p = [self parentOfItem:it];
    if ([self sectionContaining:it] == _space.pinned && (p.isSection || p.isFolder)) {
      parent = p;
      index = [p.children indexOfObject:it];
      break;
    }
  }
  [parent.children insertObject:folder atIndex:index];
  for (ArcItem* it in items) {
    if (it == folder || Contains(it, folder)) continue;
    BOOL wasToday = Contains(_space.unpinned, it);
    if ([self parentOfItem:it].isSplit) continue;  // panes move with their split
    if ([self moveItem:it toParent:folder index:folder.children.count] && wasToday) [self markPinnedURLs:it];
  }
  [_outline reloadData];
  for (ArcItem* section in [self sectionsOfSpace:_space]) [_outline expandItem:section];
  [_outline expandItem:folder];
  [self scheduleSave];
  return folder;
}

- (ArcItem*)newNestedFolderIn:(ArcItem*)parent {
  if (!parent.isFolder) return nil;
  ArcItem* folder = [ArcItem new];
  folder.itemID = NSUUID.UUID.UUIDString;
  folder.title = @"New Folder";
  folder.isFolder = YES;
  folder.children = [NSMutableArray array];
  [parent.children insertObject:folder atIndex:0];
  [_outline reloadItem:parent reloadChildren:YES];
  [_outline expandItem:parent];
  [_outline expandItem:folder];
  [self scheduleSave];
  return folder;
}
- (void)menuNewNestedFolder:(NSMenuItem*)sender {
  ArcItem* folder = [self newNestedFolderIn:sender.representedObject];
  NSInteger row = [_outline rowForItem:folder];
  if (row >= 0) [_outline editColumn:0 row:row withEvent:nil select:YES];
}

static void ApplyArcMenuIcons(NSMenu* menu);
// Arc's menu for several selected rows (shots/arc/16/ctx-multi-select-*).
- (NSMenu*)sidebarMenuForItems:(NSArray<ArcItem*>*)items {
  NSMenu* m = [[NSMenu alloc] initWithTitle:@"Sidebar"];
  m.autoenablesItems = NO;
  NSMenuItem* (^add)(NSString*, SEL) = ^NSMenuItem*(NSString* title, SEL action) {
    NSMenuItem* mi = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:@""];
    mi.target = self;
    mi.representedObject = items;
    [m addItem:mi];
    return mi;
  };
  NSArray<ArcItem*>* tabs = [self tabsIn:items];
  NSMenuItem* copy = add(@"Copy Links", @selector(bulkCopyLinks:));
  NSMenuItem* md = add(@"Copy Links as Markdown", @selector(bulkCopyMarkdown:));
  md.keyEquivalentModifierMask = copy.keyEquivalentModifierMask | NSEventModifierFlagOption;
  md.alternate = YES;
  add([NSString stringWithFormat:@"Share %lu Items…", (unsigned long)items.count], @selector(menuShareItems:));
  [m addItem:NSMenuItem.separatorItem];
  add(@"Change Icon…", nil).enabled = NO;
  BOOL anyPlaying = NO;
  for (ArcItem* t in tabs) anyPlaying = anyPlaying || t.mediaPlaying || t.audioMuted;
  add(@"Mute", @selector(bulkMute:)).enabled = anyPlaying;
  [m addItem:NSMenuItem.separatorItem];
  add(@"Open in Split View", @selector(bulkSplit:)).enabled = tabs.count > 1;
  add(@"Duplicate", @selector(bulkDuplicate:));
  [m addItem:[self arcMoveToItemFor:items single:NO]];
  add([NSString stringWithFormat:@"New Folder with %lu Items", (unsigned long)items.count], @selector(bulkNewFolder:));
  [m addItem:NSMenuItem.separatorItem];
  add(@"Archive Tabs", @selector(bulkArchive:));
  NSUInteger lowest = 0;
  BOOL anyToday = NO;
  for (ArcItem* it in items) {
    NSUInteger at = [_space.unpinned.children indexOfObject:it];
    if (at == NSNotFound) continue;
    anyToday = YES;
    lowest = MAX(lowest, at);
  }
  add(@"Archive Tabs Below", @selector(bulkArchiveBelow:)).enabled = anyToday && lowest + 1 < _space.unpinned.children.count;
  return m;
}
- (void)bulkMute:(NSMenuItem*)sender {
  for (ArcItem* t in [self tabsIn:sender.representedObject])
    if (t.mediaPlaying || t.audioMuted) [self toggleMuteItem:t];
}
- (void)bulkSplit:(NSMenuItem*)sender {
  NSArray<ArcItem*>* tabs = [self tabsIn:sender.representedObject];
  if (tabs.count < 2) return;
  [self showItem:tabs.firstObject];
  for (NSUInteger i = 1; i < MIN(tabs.count, (NSUInteger)4); ++i) [self placeInSplit:tabs[i] horizontal:NO before:NO];
}
- (void)bulkDuplicate:(NSMenuItem*)sender {
  for (ArcItem* it in sender.representedObject) [self duplicateItem:it];
}
- (void)bulkArchiveBelow:(NSMenuItem*)sender {
  ArcItem* lowest = nil;
  for (ArcItem* it in sender.representedObject)
    if ([_space.unpinned.children containsObject:it] &&
        (!lowest || [_space.unpinned.children indexOfObject:it] > [_space.unpinned.children indexOfObject:lowest]))
      lowest = it;
  if (lowest) [self archiveTodayTabsRelativeTo:lowest mode:2];
}

- (void)bulkCopyLinks:(NSMenuItem*)sender {
  [NSPasteboard.generalPasteboard clearContents];
  [NSPasteboard.generalPasteboard setString:[self linksForItems:sender.representedObject markdown:NO]
                                    forType:NSPasteboardTypeString];
}
- (void)bulkCopyMarkdown:(NSMenuItem*)sender {
  [NSPasteboard.generalPasteboard clearContents];
  [NSPasteboard.generalPasteboard setString:[self linksForItems:sender.representedObject markdown:YES]
                                    forType:NSPasteboardTypeString];
}
- (void)bulkNewFolder:(NSMenuItem*)sender {
  ArcItem* folder = [self newFolderWithItems:sender.representedObject];
  NSInteger row = [_outline rowForItem:folder];
  if (row >= 0) [_outline editColumn:0 row:row withEvent:nil select:YES];
}
- (void)bulkPin:(NSMenuItem*)sender {
  for (ArcItem* it in sender.representedObject)
    if ([self sectionContaining:it] == _space.unpinned && ![self parentOfItem:it].isSplit &&
        [self moveItem:it toParent:_space.pinned index:_space.pinned.children.count])
      [self markPinnedURLs:it];
}
- (void)bulkUnpin:(NSMenuItem*)sender {
  NSUInteger i = 0;
  for (ArcItem* it in sender.representedObject)
    if ([self sectionContaining:it] == _space.pinned && ![self parentOfItem:it].isSplit &&
        [self moveItem:it toParent:_space.unpinned index:i++])
      [self clearPinnedURLs:it];
}
- (void)bulkMoveToSpace:(NSMenuItem*)sender {
  NSArray* args = sender.representedObject;
  for (ArcItem* it in args[0]) [self moveItem:it toSpace:args[1] pinned:[args[2] boolValue]];
}
- (void)bulkArchive:(NSMenuItem*)sender { [self archiveItems:sender.representedObject]; }

- (NSMenuItem*)menuItem:(NSString*)title action:(SEL)action item:(ArcItem*)item {
  NSMenuItem* mi = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:@""];
  mi.target = self;
  mi.representedObject = item;
  return mi;
}

- (void)menuToggleUnreadBadge:(NSMenuItem*)sender {
  ArcItem* item = sender.representedObject;
  item.hideUnreadBadge = !item.hideUnreadBadge;
  [self updateFavoritesGrid];
  [self scheduleSave];
}

// Arc 1.177's sidebar menus, row for row (shots/arc/16/ctx-tab-today-*, ctx-tab-pinned-*, ctx-folder-*,
// ctx-multi-select-*): its groups and words, no icons. NotArc's extras that had no other home stay as Option alternates
// (they show while Option is held): Copy Link as Markdown, Use Page Title / Tidy Title, Pause Media, Open in Little
// Window, Move to New Window, Archive Other Tabs, Archive Tabs Above, Copy Links as Markdown. Favorites, splits and Live
// Folders keep NotArc's own menus until Arc's are recorded.
static NSMenuItem* ArcAlternate(NSMenuItem* alt, NSMenuItem* of) {
  alt.keyEquivalent = of.keyEquivalent;
  alt.keyEquivalentModifierMask = of.keyEquivalentModifierMask | NSEventModifierFlagOption;
  alt.alternate = YES;
  return alt;
}
static BOOL ArcShareable(NSString* url) {
  NSString* scheme = [NSURL URLWithString:url ?: @""].scheme.lowercaseString;
  return [scheme isEqual:@"http"] || [scheme isEqual:@"https"];
}
- (NSMenuItem*)arcShareItemForURLs:(NSArray<NSString*>*)urls {
  NSMutableArray* items = [NSMutableArray array];
  for (NSString* u in urls)
    if (ArcShareable(u)) [items addObject:[NSURL URLWithString:u]];
  NSMenuItem* share = [[NSMenuItem alloc] initWithTitle:@"Share" action:nil keyEquivalent:@""];
  share.submenu = [[NSMenu alloc] initWithTitle:@"Share"];
  share.submenu.autoenablesItems = NO;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  for (NSSharingService* svc in items.count ? [NSSharingService sharingServicesForItems:items] : @[]) {
#pragma clang diagnostic pop
    NSMenuItem* mi = [[NSMenuItem alloc] initWithTitle:svc.menuItemTitle action:@selector(menuShareVia:) keyEquivalent:@""];
    mi.image = svc.image;
    mi.target = self;
    mi.representedObject = @[ svc, items ];
    [share.submenu addItem:mi];
  }
  share.enabled = items.count > 0;  // grey on a data: or file page, as in Arc
  return share;
}
- (void)menuShareVia:(NSMenuItem*)sender {
  NSArray* a = sender.representedObject;
  [(NSSharingService*)a[0] performWithItems:a[1]];
}
// Share Folder… / Share 2 Items…: the system share sheet for their links, from the sidebar.
- (void)menuShareItems:(NSMenuItem*)sender {
  NSMutableArray* urls = [NSMutableArray array];
  for (ArcItem* t in [self tabsIn:sender.representedObject])
    if (ArcShareable(t.url)) [urls addObject:[NSURL URLWithString:t.url]];
  if (!urls.count) return;
  NSSharingServicePicker* picker = [[NSSharingServicePicker alloc] initWithItems:urls];
  NSPoint at = [_outline convertPoint:self.window.mouseLocationOutsideOfEventStream fromView:nil];
  [picker showRelativeToRect:NSMakeRect(at.x, at.y, 1, 1) ofView:_outline preferredEdge:NSRectEdgeMaxX];
}
- (NSMenuItem*)arcMoveToItemFor:(NSArray<ArcItem*>*)items single:(BOOL)single {
  NSMenuItem* move = [[NSMenuItem alloc] initWithTitle:@"Move to" action:nil keyEquivalent:@""];
  move.submenu = [[NSMenu alloc] initWithTitle:@"Move to"];
  ArcItem* item = items.firstObject;
  ArcItem* section = [self sectionContaining:item];
  BOOL canFavorite = single && item.url.length && !item.isSplit && _space.favorites && ![self parentOfItem:item].isSplit &&
                     (section == _space.unpinned || section == _space.pinned);
  if (canFavorite) [move.submenu addItem:[self menuItem:@"Favorites" action:@selector(menuMoveToFavorites:) item:item]];
  for (ArcSpace* sp in _spaces) {
    if (sp == _space) continue;
    if (canFavorite && move.submenu.numberOfItems == 1) [move.submenu addItem:NSMenuItem.separatorItem];
    for (int pinned = 0; pinned < 2; ++pinned) {
      NSMenuItem* mi = [[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"%@ in %@", pinned ? @"Pinned" : @"Today", sp.title]
                                                  action:single ? @selector(menuMoveToSpace:) : @selector(bulkMoveToSpace:)
                                           keyEquivalent:@""];
      mi.target = self;
      mi.representedObject = @[ single ? item : items, sp, @(pinned) ];
      [move.submenu addItem:mi];
    }
  }
  move.enabled = move.submenu.numberOfItems > 0;
  return move;
}
- (NSMenu*)arcSidebarMenuForItem:(ArcItem*)item {
  ArcItem* section = [self sectionContaining:item];
  BOOL isToday = section == _space.unpinned, isPinned = section == _space.pinned;
  ArcItem* parent = [self parentOfItem:item];
  if (!(isToday || isPinned) || item.isSplit || parent.isSplit || parent.liveKind || item.liveKind) return nil;
  BOOL isTab = item.url.length > 0, isFolder = item.isFolder;
  if (!isTab && !isFolder) return nil;
  NSMenu* m = [[NSMenu alloc] initWithTitle:@"Sidebar"];
  m.autoenablesItems = NO;
  NSMenuItem* (^add)(NSString*, SEL) = ^NSMenuItem*(NSString* title, SEL action) {
    NSMenuItem* mi = [self menuItem:title action:action item:item];
    [m addItem:mi];
    return mi;
  };
  void (^line)(void) = ^{ [m addItem:NSMenuItem.separatorItem]; };
  if (isFolder) {
    add(@"Share Folder…", @selector(menuShareItems:)).representedObject = @[ item ];
    m.itemArray.lastObject.enabled = [self tabsIn:@[ item ]].count > 0;
    line();
    add(@"New Nested Folder…", @selector(menuNewNestedFolder:));
    add([NSString stringWithFormat:@"Turn “%@” into Space", item.displayTitle ?: item.title ?: @"Folder"],
        @selector(menuFolderToSpace:));
    line();
    add(@"Change Icon…", @selector(menuChangeIcon:));
    add(@"Rename…", @selector(menuRename:));
    line();
    add(@"Duplicate", @selector(menuDuplicate:));
    [m addItem:[self arcMoveToItemFor:@[ item ] single:YES]];
    line();
    add(@"Delete", @selector(menuDeleteItem:));
    return m;
  }
  BOOL current = item == _shown;
  NSMenuItem* copy = add(@"Copy Link", @selector(menuCopyURL:));
  if (current) {
    copy.keyEquivalent = @"c";
    copy.keyEquivalentModifierMask = NSEventModifierFlagShift | NSEventModifierFlagCommand;
  }
  [m addItem:ArcAlternate([self menuItem:@"Copy Link as Markdown" action:@selector(menuCopyMarkdown:) item:item], copy)];
  [m addItem:[self arcShareItemForURLs:@[ item.url ]]];
  line();
  add(@"Change Icon…", @selector(menuChangeIcon:));
  NSMenuItem* rename = add(@"Rename…", @selector(menuRename:));
  if (item.renamed && item.liveTitle.length)
    [m addItem:ArcAlternate([self menuItem:@"Use Page Title" action:@selector(menuUsePageTitle:) item:item], rename)];
  else if (MaxTidyTitlesUseModel() || ![[self ruleTidyTitleOfItem:item] isEqualToString:item.displayTitle])
    [m addItem:ArcAlternate([self menuItem:@"Tidy Title" action:@selector(menuTidyTitle:) item:item], rename)];
  NSMenuItem* mute = add(item.audioMuted ? @"Unmute" : @"Mute", @selector(menuToggleMute:));
  mute.enabled = item.browserId && (item.mediaPlaying || item.audioMuted);  // grey when the tab is silent
  if (item.browserId && (item.mediaPlaying || item.mediaPaused))
    [m addItem:ArcAlternate([self menuItem:item.mediaPlaying ? @"Pause Media" : @"Play Media" action:@selector(menuTogglePlay:)
                                      item:item], mute)];
  if (isPinned) {
    NSMenuItem* edit = [[NSMenuItem alloc] initWithTitle:@"Edit Pinned Page" action:nil keyEquivalent:@""];
    edit.submenu = [[NSMenu alloc] initWithTitle:@"Edit Pinned Page"];
    edit.submenu.autoenablesItems = NO;
    [edit.submenu addItem:[self menuItem:@"Reset to Pinned URL" action:@selector(menuResetPinned:) item:item]];
    [edit.submenu addItem:[self menuItem:@"Replace Pinned URL with Current" action:@selector(menuReplacePinned:) item:item]];
    for (NSMenuItem* mi in edit.submenu.itemArray) mi.enabled = item.pinnedURL.length > 0;
    [m addItem:edit];
  }
  line();
  NSMenuItem* split = current ? add(@"Add Split View", @selector(addVerticalSplit:)) : add(@"Open in Split View", @selector(menuOpenInSplit:));
  [m addItem:ArcAlternate([self menuItem:@"Open in Little Window" action:@selector(menuOpenLittle:) item:item], split)];
  NSMenuItem* dup = add(@"Duplicate", @selector(menuDuplicate:));
  [m addItem:ArcAlternate([self menuItem:@"Move to New Window" action:@selector(menuMoveToNewWindow:) item:item], dup)];
  [m addItem:[self arcMoveToItemFor:@[ item ] single:YES]];
  line();
  if (isPinned) {
    add(@"Remove Pin", @selector(menuTogglePin:));
    return m;
  }
  NSMenuItem* archive = add(@"Archive Tab", @selector(menuClose:));
  [m addItem:ArcAlternate([self menuItem:@"Archive Other Tabs" action:@selector(menuArchiveOthers:) item:item], archive)];
  NSUInteger at = [_space.unpinned.children indexOfObject:item];
  NSMenuItem* below = add(@"Archive Tabs Below", @selector(menuArchiveBelow:));
  below.enabled = at != NSNotFound && at + 1 < _space.unpinned.children.count;
  [m addItem:ArcAlternate([self menuItem:@"Archive Tabs Above" action:@selector(menuArchiveAbove:) item:item], below)];
  return m;
}
- (void)menuDeleteItem:(NSMenuItem*)sender { [self deleteSidebarItem:sender.representedObject]; }
- (void)menuFolderToSpace:(NSMenuItem*)sender { [self turnFolderIntoSpace:sender.representedObject]; }
// Arc's Turn "<folder>" into Space: a new Space named for the folder, its tabs pinned there, the folder gone.
- (ArcSpace*)turnFolderIntoSpace:(ArcItem*)folder {
  if (!folder.isFolder) return nil;
  ArcSpace* from = _space;
  NSArray<ArcItem*>* kids = [folder.children copy];
  NSString* name = folder.displayTitle.length ? folder.displayTitle : folder.title;
  ArcSpace* made = [self createSpaceNamed:name];
  if (folder.iconEmoji.length) made.iconEmoji = folder.iconEmoji;
  NSInteger i = 0;
  for (ArcItem* k in kids) [self moveItem:k fromSpace:from toSpace:made pinned:YES index:i++];
  for (ArcItem* section in [self sectionsOfSpace:from])
    if (RemoveItem(section, folder)) break;
  [_outline reloadData];
  for (ArcItem* section in [self sectionsOfSpace:_space]) [_outline expandItem:section];
  [self rebuildSpacePicker];
  [self scheduleSave];
  return made;
}

- (NSMenu*)sidebarMenuForItem:(ArcItem*)item {
  NSMenu* m = [[NSMenu alloc] initWithTitle:@"Sidebar"];
  if (!item || item.isSection) return m;
  if (NSMenu* arcMenu = [self arcSidebarMenuForItem:item]) return arcMenu;
  ArcItem* section = [self sectionContaining:item];
  BOOL isToday = section == _space.unpinned, isPinned = section == _space.pinned;
  BOOL isTab = item.url.length > 0;
  if (isTab || item.isSplit) [m addItem:[self menuItem:@"Open" action:@selector(menuOpen:) item:item]];
  if (item.isSplit) {  // Arc's split view menu: flip the layout, separate the tabs
    [m addItem:[self menuItem:item.splitHorizontal ? @"Show Side by Side" : @"Show Top and Bottom"
                       action:@selector(menuFlipSplit:) item:item]];
    [m addItem:[self menuItem:@"Separate All Tabs" action:@selector(menuSeparateAll:) item:item]];
  }
  if ([self parentOfItem:item].isSplit)
    [m addItem:[self menuItem:@"Separate from Split View" action:@selector(menuSeparateOne:) item:item]];
  if (isTab) {
    [m addItem:[self menuItem:@"Open in Split View" action:@selector(menuOpenInSplit:) item:item]];
    [m addItem:[self menuItem:@"Open in Little Window" action:@selector(menuOpenLittle:) item:item]];
    [m addItem:[NSMenuItem separatorItem]];
    [m addItem:[self menuItem:@"Copy URL" action:@selector(menuCopyURL:) item:item]];
    [m addItem:[self menuItem:@"Copy URL as Markdown" action:@selector(menuCopyMarkdown:) item:item]];
    [m addItem:[self menuItem:@"Copy Clean Link" action:@selector(menuCopyClean:) item:item]];
    if (item.browserId) {
      [m addItem:[self menuItem:item.audioMuted ? @"Unmute Tab" : @"Mute Tab" action:@selector(menuToggleMute:) item:item]];
      if (item.mediaPlaying || item.mediaPaused)
        [m addItem:[self menuItem:item.mediaPlaying ? @"Pause Media" : @"Play Media" action:@selector(menuTogglePlay:) item:item]];
    }
  }
  [m addItem:[NSMenuItem separatorItem]];
  if (isTab || item.isFolder) [m addItem:[self menuItem:@"Rename..." action:@selector(menuRename:) item:item]];
  if (isTab && item.renamed && item.liveTitle.length)
    [m addItem:[self menuItem:@"Use Page Title" action:@selector(menuUsePageTitle:) item:item]];
  else if (isTab && (MaxTidyTitlesUseModel() || ![[self ruleTidyTitleOfItem:item] isEqualToString:item.displayTitle]))
    [m addItem:[self menuItem:@"Tidy Title" action:@selector(menuTidyTitle:) item:item]];
  if (isTab && section == _space.favorites) {
    [m addItem:[self menuItem:@"Remove from Favorites" action:@selector(menuRemoveFromFavorites:) item:item]];
    [m addItem:[self menuItem:@"Move to Pinned" action:@selector(menuFavoriteToPinned:) item:item]];
    if (UnreadBadgeSiteForURL(item.url)) {  // Arc: only on the sites it badges
      NSMenuItem* u = [self menuItem:@"Show Unread Badge" action:@selector(menuToggleUnreadBadge:) item:item];
      u.state = item.hideUnreadBadge ? NSControlStateValueOff : NSControlStateValueOn;
      [m addItem:u];
    }
  }
  if (item.liveKind) [m addItem:[self menuItem:@"Refresh Live Folder" action:@selector(menuRefreshLive:) item:item]];
  if ([self parentOfItem:item].liveKind)  // Arc: liveFolderChildItemManuallyDeleted
    [m addItem:[self menuItem:@"Remove from Live Folder" action:@selector(menuDismissLive:) item:item]];
  if (item.isFolder && !item.liveKind) [m addItem:[self menuItem:@"New Nested Folder" action:@selector(menuNewNestedFolder:) item:item]];
  if (isTab || (!item.url.length && !item.isSection && !item.isSplit))
    [m addItem:[self menuItem:@"Duplicate" action:@selector(menuDuplicate:) item:item]];
  if (isToday) [m addItem:[self menuItem:@"Pin" action:@selector(menuTogglePin:) item:item]];
  if (isPinned && [_space.pinned.children containsObject:item])
    [m addItem:[self menuItem:@"Unpin" action:@selector(menuTogglePin:) item:item]];
  if (!isToday && item.pinnedURL.length) {  // Arc groups these under "Edit Pinned Page"
    NSMenuItem* edit = [[NSMenuItem alloc] initWithTitle:@"Edit Pinned Page" action:nil keyEquivalent:@""];
    edit.submenu = [[NSMenu alloc] initWithTitle:@"Edit Pinned Page"];
    [edit.submenu addItem:[self menuItem:@"Reset to Pinned URL" action:@selector(menuResetPinned:) item:item]];
    [edit.submenu addItem:[self menuItem:@"Replace Pinned URL with Current" action:@selector(menuReplacePinned:) item:item]];
    [m addItem:edit];
  }
  BOOL canFavorite = isTab && !item.isSplit && (isToday || isPinned) && _space.favorites && ![self parentOfItem:item].isSplit;
  if ((isToday || isPinned) && (_spaces.count > 1 || canFavorite)) {
    NSMenuItem* move = [[NSMenuItem alloc] initWithTitle:@"Move to" action:nil keyEquivalent:@""];
    NSMenu* sub = [[NSMenu alloc] initWithTitle:@"Move to"];
    if (canFavorite) {
      [sub addItem:[self menuItem:@"Favorites" action:@selector(menuMoveToFavorites:) item:item]];
      if (_spaces.count > 1) [sub addItem:[NSMenuItem separatorItem]];
    }
    for (ArcSpace* sp in _spaces) {
      if (sp == _space) continue;
      for (int pinned = 0; pinned < 2; ++pinned) {
        NSMenuItem* mi = [self menuItem:[NSString stringWithFormat:@"%@ in %@", pinned ? @"Pinned" : @"Today", sp.title]
                                 action:@selector(menuMoveToSpace:) item:item];
        mi.representedObject = @[ item, sp, @(pinned) ];
        [sub addItem:mi];
      }
    }
    move.submenu = sub;
    [m addItem:move];
  }
  if (isTab) {
    [m addItem:[self menuItem:@"Move to New Window" action:@selector(menuMoveToNewWindow:) item:item]];
    if (gMainWindow && gMainWindow != self)
      [m addItem:[self menuItem:@"Move to Main Window" action:@selector(menuMoveToMainWindow:) item:item]];
  }
  if (isToday && [_space.unpinned.children containsObject:item]) {
    [m addItem:[NSMenuItem separatorItem]];
    [m addItem:[self menuItem:@"Archive Other Tabs" action:@selector(menuArchiveOthers:) item:item]];
    [m addItem:[self menuItem:@"Archive Tabs Above" action:@selector(menuArchiveAbove:) item:item]];
    [m addItem:[self menuItem:@"Archive Tabs Below" action:@selector(menuArchiveBelow:) item:item]];
  }
  if (isTab) {
    [m addItem:[NSMenuItem separatorItem]];
    [m addItem:[self menuItem:isToday ? @"Archive Tab" : @"Close and Keep Pinned" action:@selector(menuClose:) item:item]];
  }
  ApplyArcMenuIcons(m);
  return m;
}

// Arc's context menus carry an icon on nearly every row (split rows use their own split drawings); NotArc puts an
// SF Symbol on each item it knows, in this menu and its submenus.
static void ApplyArcMenuIcons(NSMenu* menu) {
  static NSDictionary<NSString*, NSString*>* icons;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    icons = @{
      @"Open" : @"arrow.up.forward.square", @"Open in Split View" : @"rectangle.split.2x1",
      @"Open in Little Window" : @"macwindow", @"Copy URL" : @"link", @"Copy URL as Markdown" : @"text.badge.plus",
      @"Copy Clean Link" : @"link.badge.plus", @"Mute Tab" : @"speaker.slash", @"Unmute Tab" : @"speaker.wave.2",
      @"Pause Media" : @"pause", @"Play Media" : @"play", @"Rename..." : @"pencil", @"Use Page Title" : @"textformat",
      @"Tidy Title" : @"wand.and.stars", @"Remove from Favorites" : @"star.slash", @"Move to Pinned" : @"pin",
      @"Show Unread Badge" : @"app.badge", @"Refresh Live Folder" : @"arrow.clockwise",
      @"Remove from Live Folder" : @"minus.circle", @"New Nested Folder" : @"folder.badge.plus",
      @"Duplicate" : @"plus.square.on.square", @"Pin" : @"pin", @"Unpin" : @"pin.slash", @"Edit Pinned Page" : @"pin.circle",
      @"Reset to Pinned URL" : @"arrow.uturn.backward", @"Replace Pinned URL with Current" : @"arrow.triangle.2.circlepath",
      @"Move to" : @"arrow.right.square", @"Move to New Window" : @"macwindow.badge.plus",
      @"Move to Main Window" : @"macwindow.and.cursorarrow", @"Archive Other Tabs" : @"archivebox",
      @"Archive Tabs Above" : @"arrow.up.to.line", @"Archive Tabs Below" : @"arrow.down.to.line",
      @"Archive Tab" : @"archivebox", @"Close and Keep Pinned" : @"xmark", @"Favorites" : @"star",
      @"Show Side by Side" : @"rectangle.split.2x1", @"Show Top and Bottom" : @"rectangle.split.1x2",
      @"Separate All Tabs" : @"rectangle.on.rectangle.slash", @"Separate from Split View" : @"rectangle.portrait.and.arrow.right",
    };
  });
  for (NSMenuItem* it in menu.itemArray) {
    if (it.isSeparatorItem) continue;
    NSString* sym = icons[it.title];
    if (!sym && [it.title containsString:@" in "]) sym = [it.title hasPrefix:@"Pinned"] ? @"pin" : @"calendar.day.timeline.left";
    if (sym && !it.image) it.image = [NSImage imageWithSystemSymbolName:sym accessibilityDescription:nil];
    if (it.submenu) ApplyArcMenuIcons(it.submenu);
  }
}
- (void)menuFlipSplit:(NSMenuItem*)sender {
  ArcItem* split = sender.representedObject;
  if (![split.children containsObject:_shown]) [self showItem:split.children.firstObject];
  [self flipSplitLayout:nil];
}
- (void)menuSeparateAll:(NSMenuItem*)sender {
  ArcItem* split = sender.representedObject;
  for (ArcItem* c in [split.children.reverseObjectEnumerator allObjects]) [self detachFromSplit:c keep:YES];
}
- (void)menuSeparateOne:(NSMenuItem*)sender { [self detachFromSplit:sender.representedObject keep:YES]; }

- (void)menuOpen:(NSMenuItem*)sender {
  ArcItem* item = sender.representedObject;
  [self showItem:item.isSplit ? item.children.firstObject : item];
}
- (void)menuOpenInSplit:(NSMenuItem*)sender {
  ArcItem* item = sender.representedObject;
  if (!_shown || item == _shown) return;
  if (item.noteID) [self placeInSplit:item horizontal:NO before:NO];  // a note is one document: it moves
  else [self openInSplit:item.url horizontal:NO before:NO];
}
- (void)menuOpenLittle:(NSMenuItem*)sender { [self openLittleWindow:((ArcItem*)sender.representedObject).url]; }
- (void)menuCopyURL:(NSMenuItem*)sender {
  [NSPasteboard.generalPasteboard clearContents];
  [NSPasteboard.generalPasteboard setString:((ArcItem*)sender.representedObject).url forType:NSPasteboardTypeString];
}
- (void)menuCopyClean:(NSMenuItem*)sender {
  [NSPasteboard.generalPasteboard clearContents];
  [NSPasteboard.generalPasteboard setString:CleanLinkURL(((ArcItem*)sender.representedObject).url)
                                    forType:NSPasteboardTypeString];
}
- (IBAction)copyCleanLink:(id)sender {
  if (!_shown) return;
  [NSPasteboard.generalPasteboard clearContents];
  [NSPasteboard.generalPasteboard setString:CleanLinkURL([self itemCurrentURL:_shown]) forType:NSPasteboardTypeString];
}
- (void)menuCopyMarkdown:(NSMenuItem*)sender {
  ArcItem* item = sender.representedObject;
  NSString* title = [item.displayTitle stringByReplacingOccurrencesOfString:@"]" withString:@"\\]"];
  [NSPasteboard.generalPasteboard clearContents];
  [NSPasteboard.generalPasteboard setString:[NSString stringWithFormat:@"[%@](%@)", title, item.url]
                                    forType:NSPasteboardTypeString];
}
- (void)menuRename:(NSMenuItem*)sender { [self beginInlineRenameOfItem:sender.representedObject]; }
- (void)menuDuplicate:(NSMenuItem*)sender { [self duplicateItem:sender.representedObject]; }
- (void)menuTogglePin:(NSMenuItem*)sender {
  ArcItem* item = sender.representedObject;
  if ([self sectionContaining:item] == _space.unpinned) {
    [self moveItem:item toParent:_space.pinned index:_space.pinned.children.count];
    [self markPinnedURLs:item];
  } else {
    [self moveItem:item toParent:_space.unpinned index:0];
    [self clearPinnedURLs:item];
  }
}
- (void)menuMoveToSpace:(NSMenuItem*)sender {
  NSArray* args = sender.representedObject;
  [self moveItem:args[0] toSpace:args[1] pinned:[args[2] boolValue]];
}
- (void)menuArchiveOthers:(NSMenuItem*)sender { [self archiveTodayTabsRelativeTo:sender.representedObject mode:0]; }
- (void)menuArchiveAbove:(NSMenuItem*)sender { [self archiveTodayTabsRelativeTo:sender.representedObject mode:1]; }
- (void)menuArchiveBelow:(NSMenuItem*)sender { [self archiveTodayTabsRelativeTo:sender.representedObject mode:2]; }
- (void)menuResetPinned:(NSMenuItem*)sender { [self resetPinnedItem:sender.representedObject]; }
- (void)menuReplacePinned:(NSMenuItem*)sender { [self replacePinnedURLWithCurrent:sender.representedObject]; }
- (void)menuClose:(NSMenuItem*)sender {
  ArcItem* item = sender.representedObject;
  if (item != _shown) [self showItem:item];
  [self closeCurrentTab];
}

// Arc's Change Icon…: an emoji drawn in the row instead of the tab's favicon or the folder.
- (void)setIcon:(NSString*)emoji forItem:(ArcItem*)item {
  if (!item || item.isSection) return;
  NSString* e = [emoji stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  item.iconEmoji = e.length ? e : nil;
  if ([_outline rowForItem:item] >= 0) [_outline reloadItem:item];
  [self scheduleSave];
}
- (void)menuChangeIcon:(NSMenuItem*)sender {
  ArcItem* item = sender.representedObject;
  ArcAlert* a = [ArcAlert new];
  a.messageText = @"Change Icon";
  a.informativeText = @"Type or paste an emoji (Ctrl+Cmd+Space opens the emoji picker). Leave empty for the page's own icon.";
  NSTextField* f = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 80, 28)];
  f.font = [NSFont systemFontOfSize:18];
  f.stringValue = item.iconEmoji ?: @"";
  a.accessoryView = f;
  a.window.initialFirstResponder = f;
  [a addButtonWithTitle:@"Done"];
  [a addButtonWithTitle:@"Cancel"];
  if ([a runModal] == NSAlertFirstButtonReturn) [self setIcon:f.stringValue forItem:item];
}
// A user rename overrides the page title in the sidebar (Arc: "Rename Current Tab").
- (void)renameItem:(ArcItem*)item to:(NSString*)title {
  if (!item || !title.length) return;
  item.title = title;
  item.renamed = YES;
  [_outline reloadItem:item];
  [self scheduleSave];
}

- (ArcItem*)deepCopyItem:(ArcItem*)item {
  ArcItem* copy = [ArcItem new];
  copy.itemID = NSUUID.UUID.UUIDString;
  copy.url = item.url.length ? [self itemCurrentURL:item] : nil;
  copy.liveTitle = item.liveTitle;
  copy.renamed = item.renamed;
  copy.title = item.title;
  copy.isSplit = item.isSplit;
  copy.children = [NSMutableArray array];
  for (ArcItem* c in item.children) [copy.children addObject:[self deepCopyItem:c]];
  return copy;
}

// The copy goes right below the original in Today (a pinned tab's copy goes to the top of Today).
// A folder's copy goes right below the folder in the same section, named "<name> copy".
- (ArcItem*)duplicateItem:(ArcItem*)item {
  if (!_space) return nil;
  BOOL isFolder = !item.url.length && !item.isSection && !item.isSplit;
  if (isFolder) {
    ArcItem* copy = [self deepCopyItem:item];
    copy.title = [NSString stringWithFormat:@"%@ copy", item.displayTitle ?: @"Folder"];
    ArcItem* parent = [self parentOfItem:item];
    if (!parent) return nil;
    [parent.children insertObject:copy atIndex:[parent.children indexOfObject:item] + 1];
    [_outline reloadData];
    for (ArcItem* section in [self sectionsOfSpace:_space]) [_outline expandItem:section];
    [_outline expandItem:copy];
    [self scheduleSave];
    return copy;
  }
  if (!item.url.length) return nil;
  ArcItem* copy = [ArcItem new];
  copy.itemID = NSUUID.UUID.UUIDString;
  copy.url = [self itemCurrentURL:item];
  copy.liveTitle = item.liveTitle;
  copy.renamed = item.renamed;
  copy.title = item.title;
  copy.children = [NSMutableArray array];
  ArcItem* parent = [self parentOfItem:item];
  if (parent.isSplit) {
    item = parent;
    parent = [self parentOfItem:parent];
  }
  if ([self sectionContaining:item] == _space.unpinned && parent)
    [parent.children insertObject:copy atIndex:[parent.children indexOfObject:item] + 1];
  else
    [_space.unpinned.children insertObject:copy atIndex:0];
  [_outline reloadData];
  for (ArcItem* section in [self sectionsOfSpace:_space]) [_outline expandItem:section];
  [self scheduleSave];
  [self showItem:copy];
  return copy;
}

- (NSString*)itemCurrentURL:(ArcItem*)item {
  auto it = _browsers.find(item.browserId);
  if (it == _browsers.end()) return item.url;
  std::string url = MainFrameURL(it->second);
  return url.empty() ? item.url : [NSString stringWithUTF8String:url.c_str()];
}

- (NSUInteger)archiveTodayTabsRelativeTo:(ArcItem*)item mode:(int)mode {
  NSMutableArray<ArcItem*>* today = _space.unpinned.children;
  NSUInteger index = [today indexOfObject:item];
  if (index == NSNotFound) return 0;
  NSMutableArray<ArcItem*>* victims = [NSMutableArray array];
  for (NSUInteger i = 0; i < today.count; ++i) {
    ArcItem* t = today[i];
    if (t == item || t.isFolder) continue;
    if ((mode == 1 && i > index) || (mode == 2 && i < index)) continue;
    [victims addObject:t];
  }
  for (ArcItem* t in victims) {
    NSArray<ArcItem*>* tabs = t.isSplit ? [t.children copy] : @[ t ];
    for (ArcItem* tab in tabs) {
      [self archiveItem:tab space:_space reason:@"manual"];
      [self unloadItem:tab];
    }
    [today removeObject:t];
  }
  [_outline reloadItem:_space.unpinned reloadChildren:YES];
  [self scheduleSave];
  if (![_space.allTabs containsObject:_shown]) {
    _shown = nil;
    [self showItem:item.isSplit ? item.children.firstObject : item];
  } else {
    [self layoutPanes];
  }
  return victims.count;
}

// Moving to another Space changes the profile, so the tab reloads there (Arc does the same).
- (BOOL)moveItem:(ArcItem*)item toSpace:(ArcSpace*)space pinned:(BOOL)pinned {
  if (!item || !space || space == _space || item.isSection) return NO;
  ArcItem* parent = [self parentOfItem:item];
  if (parent.isSplit) [self detachFromSplit:item keep:YES];
  BOOL removed = NO;
  for (ArcItem* section in [self sectionsOfSpace:_space]) removed = removed || RemoveItem(section, item);
  if (!removed) return NO;
  NSMutableArray<ArcItem*>* stack = [NSMutableArray arrayWithObject:item];
  while (stack.count) {
    ArcItem* t = stack.lastObject;
    [stack removeLastObject];
    if (t == _shown) _shown = nil;
    [self unloadItem:t];
    [stack addObjectsFromArray:t.children];
  }
  ArcItem* target = pinned ? space.pinned : space.unpinned;
  [target.children insertObject:item atIndex:pinned ? target.children.count : 0];
  [_outline reloadData];
  for (ArcItem* section in [self sectionsOfSpace:_space]) [_outline expandItem:section];
  [self scheduleSave];
  if (!_shown) {
    ArcItem* first = _space.allTabs.firstObject;
    if (first) [self showItem:first];
    else [self layoutPanes];
  }
  return YES;
}

// The Space Manager's drag (Arc: SpaceManagementView): a tab or folder from any Space into any Space's Pinned or
// Today, at a place in it. The open Space's sidebar follows; a tab leaving the open Space closes its page.
- (BOOL)moveItem:(ArcItem*)item fromSpace:(ArcSpace*)from toSpace:(ArcSpace*)to pinned:(BOOL)pinned index:(NSInteger)index {
  if (!item || !from || !to || item.isSection) return NO;
  ArcItem* target = pinned ? to.pinned : to.unpinned;
  if (!target || item == target || Contains(item, target)) return NO;
  if (from == _space) {
    ArcItem* parent = [self parentOfItem:item];
    if (parent.isSplit) [self detachFromSplit:item keep:YES];
  }
  BOOL removed = NO;
  NSInteger oldIndex = NSNotFound;
  for (ArcItem* section in [self sectionsOfSpace:from]) {
    if (section == target) oldIndex = [target.children indexOfObject:item];
    removed = removed || RemoveItem(section, item);
  }
  if (!removed) return NO;
  if (from != to) {
    NSMutableArray<ArcItem*>* stack = [NSMutableArray arrayWithObject:item];
    while (stack.count) {
      ArcItem* t = stack.lastObject;
      [stack removeLastObject];
      if (t == _shown) _shown = nil;
      [self unloadItem:t];
      [stack addObjectsFromArray:t.children];
    }
  }
  if (oldIndex != NSNotFound && index > oldIndex) index--;
  if (index < 0 || index > (NSInteger)target.children.count) index = target.children.count;
  [target.children insertObject:item atIndex:index];
  if (from == _space || to == _space) {
    [_outline reloadData];
    for (ArcItem* section in [self sectionsOfSpace:_space]) [_outline expandItem:section];
  }
  [self scheduleSave];
  if (from == _space && !_shown) {
    ArcItem* first = _space.allTabs.firstObject;
    if (first) [self showItem:first];
    else [self layoutPanes];
  }
  return YES;
}

// View > Spaces > Manage Spaces… (Arc: toggleSpaceManager:).
- (IBAction)toggleSpaceManager:(id)sender {
  SpaceManagerView* m = [self spaceManager];
  if (m) {
    [m dismiss];
    return;
  }
  m = [[SpaceManagerView alloc] initWithWindow:self];
  m.frame = self.window.contentView.bounds;
  m.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [self.window.contentView addSubview:m positioned:NSWindowAbove relativeTo:nil];
  [self.window makeFirstResponder:m];
}
- (SpaceManagerView*)spaceManager {
  for (NSView* v in self.window.contentView.subviews)
    if ([v isKindOfClass:SpaceManagerView.class]) return (SpaceManagerView*)v;
  return nil;
}

#pragma mark Command bar and tab actions

- (void)showCommandBarForNewTab:(BOOL)newTab {
  _commandOpensNewTab = newTab;
  if (!_commandBar) {
    _commandBar = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 640, 52)
                                             styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskFullSizeContentView
                                               backing:NSBackingStoreBuffered
                                                 defer:NO];
    _commandBar.titlebarAppearsTransparent = YES;
    _commandBar.titleVisibility = NSWindowTitleHidden;
    _commandBar.movable = NO;
    _commandBar.backgroundColor = NSColor.clearColor;
    _commandBar.opaque = NO;
    _commandBar.hasShadow = YES;
    // Arc's command bar: a large opaque card floating over the page, with a hairline under the input row.
    CommandBarCardView* card = [[CommandBarCardView alloc] initWithFrame:NSMakeRect(0, 0, 640, 60)];
    card.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [_commandBar.contentView addSubview:card];
    // A click outside, Esc or another window (or app) taking focus closes it, as in Arc (Omar, Nov 11).
    __weak MainWindowController* weakBar = self;
    [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidBecomeKeyNotification object:_commandBar queue:nil
                                                usingBlock:^(NSNotification*) {
                                                  MainWindowController* me = weakBar;
                                                  if (me) me->_commandBarWasKey = YES;
                                                }];
    [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidResignKeyNotification object:_commandBar queue:nil
                                                usingBlock:^(NSNotification*) {
                                                  MainWindowController* me = weakBar;
                                                  if (me && me->_commandBarWasKey && me->_commandBar.isVisible) [me dismissCommandBar];
                                                }];
    _commandDivider = [[NSBox alloc] initWithFrame:NSMakeRect(0, 0, 640, 1)];
    _commandDivider.boxType = NSBoxCustom;
    _commandDivider.borderWidth = 0;
    _commandDivider.fillColor = [NSColor.labelColor colorWithAlphaComponent:0.10];
    [_commandBar.contentView addSubview:_commandDivider];
    _commandIcon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"magnifyingglass" accessibilityDescription:nil]];
    _commandIcon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:16 weight:NSFontWeightMedium];
    _commandIcon.contentTintColor = [NSColor.labelColor colorWithAlphaComponent:0.33];
    [_commandBar.contentView addSubview:_commandIcon];
    _commandInfoButton = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"info.circle"
                                                             accessibilityDescription:@"About search suggestions"]
                                            target:self
                                            action:@selector(toggleCommandInfo:)];
    _commandInfoButton.identifier = @"commandInfoButton";
    _commandInfoButton.bordered = NO;
    _commandInfoButton.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:14 weight:NSFontWeightRegular];
    _commandInfoButton.contentTintColor = NSColor.secondaryLabelColor;
    _commandInfoButton.toolTip = @"About search suggestions";
    [_commandBar.contentView addSubview:_commandInfoButton];
    _commandInfoFooter = [self makeCommandInfoFooter];
    _commandInfoFooter.hidden = YES;
    [_commandBar.contentView addSubview:_commandInfoFooter];
    _commandField = [[NSTextField alloc] initWithFrame:NSMakeRect(48, 17, 576, 26)];
    _commandField.font = [NSFont systemFontOfSize:kCommandFieldSize weight:NSFontWeightMedium];
    _commandField.bezeled = NO;
    _commandField.focusRingType = NSFocusRingTypeNone;
    _commandField.drawsBackground = NO;
    _commandField.delegate = self;
    [_commandBar.contentView addSubview:_commandField];
    _suggestionList = [CommandSuggestionList new];
    __weak MainWindowController* weakCmd = self;
    _suggestionList.iconForSuggestion = ^NSImage*(NSDictionary* s) {
      MainWindowController* me = weakCmd;
      ArcItem* item = [s[@"item"] isKindOfClass:ArcItem.class] ? s[@"item"] : nil;
      NSString* url = [s[@"url"] isKindOfClass:NSString.class] ? s[@"url"] : nil;
      if (!me || (!item && !url.length)) return nil;
      if (!item) {
        item = [ArcItem new];
        item.url = url;
      }
      NSImage* img = [me iconImageForItem:item];
      return img.isTemplate ? nil : img;  // no saved icon: the row keeps its kind symbol
    };
    _suggestionTable = [[NSTableView alloc] initWithFrame:NSMakeRect(0, 0, 640, 0)];
    NSTableColumn* col = [[NSTableColumn alloc] initWithIdentifier:@"s"];
    col.width = 620;
    [_suggestionTable addTableColumn:col];
    _suggestionTable.headerView = nil;
    _suggestionTable.rowHeight = kSuggestionRow - 2;
    _suggestionTable.backgroundColor = NSColor.clearColor;
    _suggestionTable.style = NSTableViewStylePlain;
    _suggestionTable.intercellSpacing = NSMakeSize(0, 2);
    _suggestionTable.dataSource = _suggestionList;
    _suggestionTable.delegate = _suggestionList;
    _suggestionTable.target = self;
    _suggestionTable.action = @selector(suggestionClicked:);
    _suggestionTable.refusesFirstResponder = YES;
    _suggestionScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 640, 0)];
    _suggestionScroll.documentView = _suggestionTable;
    _suggestionScroll.drawsBackground = NO;
    [_commandBar.contentView addSubview:_suggestionScroll];
  }
  _commandField.stringValue = (!newTab && _shown.url) ? NotArcDisplayURL(_shown.url) : @"";  // arc://history/ as in Arc
  _commandTyped = _commandField.stringValue;
  _commandInfoFooter.hidden = YES;
  // Clicking the pill (or Cmd+L) with the sidebar showing opens Arc's compact dropdown over the pill; a new tab gets
  // the big centred bar (Omar, Nov 11, from his Arc 1.169 screenshot).
  _commandCompact = !newTab && ![self sidebarCollapsed] && _addressPill && !_addressPill.isHiddenOrHasHiddenAncestor;
  _suggestionList.compact = _commandCompact;
  _commandField.font = [NSFont systemFontOfSize:_commandCompact ? 13 : kCommandFieldSize weight:NSFontWeightMedium];
  // Arc's placeholder is a mid grey (#7d7e7e on its light card, #969797 on the dark one), darker than AppKit's.
  _commandField.placeholderAttributedString = [[NSAttributedString alloc]
      initWithString:@"Search or Enter URL..."
          attributes:@{NSFontAttributeName : _commandField.font, NSForegroundColorAttributeName : NSColor.secondaryLabelColor}];
  NSImage* siteIcon = _commandCompact && _shown ? [self iconImageForItem:_shown] : nil;
  if (siteIcon.isTemplate) siteIcon = nil;
  _commandIcon.image = siteIcon ?: [NSImage imageWithSystemSymbolName:@"magnifyingglass" accessibilityDescription:nil];
  _commandBarWasKey = NO;
  if (!_commandClickMonitor) {
    __weak MainWindowController* weakMon = self;
    _commandClickMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown |
                                                                         NSEventMaskOtherMouseDown
                                                                 handler:^NSEvent*(NSEvent* e) {
                                                                   MainWindowController* me = weakMon;
                                                                   return me ? [me commandBarFilterEvent:e] : e;
                                                                 }];
  }
  if (_incognito) _commandBar.appearance = self.window.appearance;  // dark in an incognito window, as in Arc
  [self refreshSuggestions];
  [self.window addChildWindow:_commandBar ordered:NSWindowAbove];
  [_commandBar makeKeyAndOrderFront:nil];
  [_commandBar makeFirstResponder:_commandField];
  [_commandField selectText:nil];
}

// Lays the panel out for the current suggestions: field on top, list below, top edge fixed.
- (NSString*)commandBarStyle {  // tests
  __block NSColor* c = nil;
  [(_commandBar.contentView ?: self.window.contentView).effectiveAppearance performAsCurrentDrawingAppearance:^{
    c = [(gCommandPillColor ?: CommandSelectedColor()) colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
  }];
  NSTableRowView* rv = _suggestionTable.numberOfRows ? [_suggestionTable rowViewAtRow:0 makeIfNecessary:YES] : nil;
  NSTableCellView* first = _suggestionTable.numberOfRows ? [_suggestionTable viewAtColumn:0 row:0 makeIfNecessary:YES] : nil;
  NSTextField* hint = [first viewWithTag:3];
  NSRect bf = _commandBar.frame, wf = self.window.frame;
  BOOL centred = _commandOpensNewTab ? fabs(NSMidX(bf) - NSMidX(wf)) <= 1 && NSMaxY(wf) - NSMaxY(bf) >= 80
                                     : [[self commandBarGeometry] containsString:@" onPill=1 "];  // over the pill (V67)
  NSView* card = _commandBar.contentView.subviews.firstObject;
  NSString* cardClass = NSStringFromClass(card.class);
  return [NSString stringWithFormat:@"sel=%02X%02X%02X rowClass=%@ divider=%d placeholder=%@ cell=%@ width=%.0f font=%.0f card=%@ "
                                    @"row=%.0f hint=%@ scrim=%d centred=%d",
                                    (int)lround(c.redComponent * 255), (int)lround(c.greenComponent * 255),
                                    (int)lround(c.blueComponent * 255), NSStringFromClass(rv.class), !_commandDivider.hidden,
                                    _commandField.placeholderAttributedString.string ?: _commandField.placeholderString,
                                    NSStringFromClass(first.class), NSWidth(bf),
                                    _commandField.font.pointSize, cardClass, kSuggestionRow,
                                    hint.stringValue.length ? hint.stringValue : @"-", _commandScrim && !_commandScrim.hidden, centred];
}
// Search suggestions (#31): the engine's own suggestions for what is typed, fetched shortly after typing stops.
// Not sent from Incognito, for URLs being typed, or when turned off in Settings.
- (void)fetchSearchSuggestions:(NSString*)text {
  NSString* q = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
  if ([q isEqualToString:_suggestRequested]) return;
  _suggestRequested = q;
  [_suggestTask cancel];
  _suggestTask = nil;
  NSUInteger token = ++_suggestToken;
  BOOL urlish = [q containsString:@"://"] || ([q containsString:@"."] && ![q containsString:@" "] && q.length > 3 &&
                                              [q rangeOfString:@"." options:NSBackwardsSearch].location < q.length - 1 &&
                                              [q componentsSeparatedByString:@"."].lastObject.length <= 6);
  if (!q.length || urlish || _commandOpensIncognito || !SettingBool(kSettingSearchSuggestions)) {
    _searchSuggestions = nil;
    _suggestQuery = nil;
    return;
  }
  __weak MainWindowController* weakSelf = self;
  void (^apply)(NSArray<NSString*>*) = ^(NSArray<NSString*>* list) {
    MainWindowController* me = weakSelf;
    if (!me || token != me->_suggestToken) return;
    me->_searchSuggestions = list;
    me->_suggestQuery = q;
    if (me->_commandBar.isVisible) [me refreshSuggestions];
  };
  if (self.searchSuggestionStub || self.selfTestProfiles) {  // tests never touch the network
    dispatch_async(dispatch_get_main_queue(), ^{ apply(weakSelf.searchSuggestionStub[q.lowercaseString] ?: @[]); });
    return;
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    MainWindowController* me = weakSelf;
    if (!me || token != me->_suggestToken) return;
    NSString* enc = [q stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet];
    enc = [enc stringByReplacingOccurrencesOfString:@"&" withString:@"%26"];
    enc = [enc stringByReplacingOccurrencesOfString:@"+" withString:@"%2B"];
    NSURL* url = [NSURL URLWithString:SuggestURLForQuery(enc)];
    if (!url) return;
    static NSURLSession* session;
    if (!session) {
      NSURLSessionConfiguration* c = NSURLSessionConfiguration.ephemeralSessionConfiguration;  // no cookies sent
      c.timeoutIntervalForRequest = 4;
      session = [NSURLSession sessionWithConfiguration:c];
    }
    me->_suggestTask = [session dataTaskWithURL:url completionHandler:^(NSData* d, NSURLResponse* r, NSError* e) {
      NSArray* list = e ? @[] : ParseSearchSuggestions(d);
      dispatch_async(dispatch_get_main_queue(), ^{ apply(list); });
    }];
    [me->_suggestTask resume];
  });
}

// Tests: what the command bar would list for this text once suggestions for it have arrived.
- (void)commandSuggestionsAfterFetch:(NSString*)text done:(void (^)(NSArray<NSDictionary*>*))done {
  [self fetchSearchSuggestions:text];
  __weak MainWindowController* weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    done([weakSelf commandSuggestionsFor:text] ?: @[]);
  });
}

- (void)refreshSuggestions {
  // What was typed: the field minus an inline completion after it (the list is for "exam", not "example.org").
  NSString* fieldText = _commandField.stringValue;
  NSString* typed = _commandTyped.length && [fieldText hasPrefix:_commandTyped] ? _commandTyped : fieldText;
  [self fetchSearchSuggestions:typed];
  NSArray* items = [self commandSuggestionsFor:typed];
  // Arc's dropdown under the pill, opened on the current address: the current page first, then what the empty bar
  // offers (recent tabs, actions, top sites), not matches for the address itself (Omar's Arc screenshot, Nov 11).
  if (_commandCompact && _shown.url.length && [_commandField.stringValue isEqualToString:_shown.url]) {
    NSMutableArray* list = [NSMutableArray arrayWithObject:@{ @"kind" : @"go", @"title" : _shown.displayTitle ?: _shown.url,
                                                               @"subtitle" : @"", @"key" : @"go", @"text" : _shown.url,
                                                               @"url" : _shown.url }];
    [list addObjectsFromArray:[self commandSuggestionsFor:@""]];
    items = list;
  }
  // Arc's dropdown under the pill lists at most five rows (Omar's Arc 1.169 screenshot).
  if (_commandCompact && items.count > kCompactSuggestions) items = [items subarrayWithRange:NSMakeRange(0, kCompactSuggestions)];
  if (!_commandCompact && items.count > kBarRows) items = [items subarrayWithRange:NSMakeRange(0, kBarRows)];
  _suggestionList.items = items;
  [_suggestionTable reloadData];
  if (_suggestionList.items.count) [_suggestionTable selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
  // Arc: centred over the window, about a fifth of the way down; up to 680 pt wide; 60 pt input row with a 20 pt
  // font, then 40 pt rows with 8 pt of padding.
  // Arc 1.177: 4 pt between the divider and the first row, 9 pt under the last (a 5-row bar is 327 pt tall).
  CGFloat listH = _suggestionList.items.count * kSuggestionRow + (_suggestionList.items.count ? 13 : 0);
  CGFloat footH = _commandInfoFooter.hidden ? 0 : kCommandInfoFooterHeight;
  CGFloat h = 64 + listH + footH;
  NSRect f = self.window.frame;
  // Arc 1.177 (shots/arc/7/bar-*): in a 1280x876 window the card is 764 pt wide, centred, its top 270 pt down.
  CGFloat W = round(MIN(764, MAX(480, f.size.width * 764.0 / 1280)));
  CGFloat top = NSMaxY(f) - MAX(80, round(f.size.height * 270.0 / 876));
  if (top - h < NSMinY(f) + 20) top = MIN(NSMaxY(f) - 60, NSMinY(f) + 20 + h);
  CGFloat left = round(NSMidX(f) - W / 2);
  // Arc: Cmd+L (and clicking the address) opens the bar in place, its top-left on the address pill's, reaching
  // out over the page; only a new tab (Cmd+T) gets the big centred bar.
  BOOL inPlace = !_commandOpensNewTab && ![self sidebarCollapsed];
  if (inPlace) {
    NSRect pill = [self.window convertRectToScreen:[_addressPill convertRect:_addressPill.bounds toView:nil]];
    W = round(MIN(640, f.size.width - 16));
    left = NSMinX(pill) - 4;
    top = NSMaxY(pill) + 4;
  }
  if (_commandCompact) {
    // Arc's dropdown (measured at 1x from Omar's screenshot): its top-left on the pill's, 348 pt wide (the pill plus
    // 92), a 50 pt input row with the site's icon and the address in 13 pt, then 50 pt rows, 8 pt padding below.
    NSRect pill = [self.window convertRectToScreen:[_addressPill convertRect:_addressPill.bounds toView:nil]];
    W = round(MIN(MAX(348, NSWidth(pill) + kCompactExtraWidth), NSMaxX(f) - NSMinX(pill) - 8));  // Arc 1.177: ~350 at 228
    listH = _suggestionList.items.count * kSuggestionRow + (_suggestionList.items.count ? 8 : 0);
    h = kCompactInputRow + listH;
    [_commandBar setFrame:NSMakeRect(NSMinX(pill), NSMaxY(pill) - h, W, h) display:YES];
    _commandIcon.frame = NSMakeRect(23, h - kCompactInputRow + 17, 16, 16);
    _commandField.frame = NSMakeRect(49, h - kCompactInputRow + 15, W - 49 - 14, 20);
    _suggestionScroll.frame = NSMakeRect(8, 8, W - 16, MAX(0, listH - 8));
    _suggestionTable.tableColumns.firstObject.width = W - 16;
    _suggestionScroll.hidden = listH == 0;
    _commandDivider.hidden = YES;
    _commandScrim.hidden = YES;
    _commandInfoButton.hidden = YES;
    _commandInfoFooter.hidden = YES;
    if (_siteSearch) {  // Site Search works here too: the capsule at the start of the input, the field after it
      _siteCapsule.frame = NSMakeRect(49, NSMidY(_commandField.frame) - 11, _siteCapsule.frame.size.width, 22);
      CGFloat fx = NSMaxX(_siteCapsule.frame) + 8;
      _commandField.frame = NSMakeRect(fx, NSMinY(_commandField.frame), W - fx - 14, 20);
    }
    return;
  }
  [_commandBar setFrame:NSMakeRect(left, top - h, W, h) display:YES];
  // Arc 1.177 at 1x, from the card's top-left: the icon's glyph centred at (30.5, 31), black (white in dark), the
  // text drawn from x 54, the (i) centred 33.5 pt from the right edge.
  _commandIcon.frame = NSMakeRect(21, h - 40, 20, 20);
  _commandIcon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightMedium];
  _commandIcon.contentTintColor = NSColor.labelColor;
  // Arc: a globe once the field holds an address (typed or inline-completed), the magnifier for a search.
  BOOL address = fieldText.length && [fieldText rangeOfString:@" "].location == NSNotFound &&
                 ([fieldText containsString:@"."] || [fieldText containsString:@"://"] || [fieldText hasPrefix:@"localhost"]);
  _commandIcon.image = [NSImage imageWithSystemSymbolName:address ? @"globe" : @"magnifyingglass" accessibilityDescription:nil];
  // Arc's (i): a 22 pt disc (white with a soft shadow; near-black in dark) holding a grey info glyph.
  CGFloat infoW = 22;
  _commandInfoButton.hidden = !_commandInfoFooter.hidden;
  _commandInfoButton.frame = NSMakeRect(W - 33 - infoW / 2, h - 31 - infoW / 2, infoW, infoW);
  _commandInfoButton.wantsLayer = YES;
  _commandInfoButton.layer.cornerRadius = infoW / 2;
  _commandInfoButton.layer.masksToBounds = NO;
  BOOL darkBar = IsDark(_commandBar.contentView);
  _commandInfoButton.layer.backgroundColor = (darkBar ? [NSColor colorWithWhite:0.016 alpha:1] : NSColor.whiteColor).CGColor;
  _commandInfoButton.layer.shadowColor = NSColor.blackColor.CGColor;
  _commandInfoButton.layer.shadowOpacity = darkBar ? 0 : 0.12;
  _commandInfoButton.layer.shadowRadius = 3;
  _commandInfoButton.layer.shadowOffset = CGSizeMake(0, -1);
  CGFloat fieldX = _siteSearch ? 51 + _siteCapsule.frame.size.width + 8 : 51;
  CGFloat fieldR = _commandInfoButton.hidden ? 16 : 33.5 + infoW / 2 + 8;
  _commandField.frame = NSMakeRect(fieldX, h - 45, W - fieldX - fieldR, 26);
  if (_siteSearch) _siteCapsule.frame = NSMakeRect(51, NSMidY(_commandField.frame) - 12, _siteCapsule.frame.size.width, 24);
  _commandInfoFooter.frame = NSMakeRect(0, 0, W, footH);
  [_commandBar.contentView.effectiveAppearance performAsCurrentDrawingAppearance:^{
    self->_commandInfoFooter.layer.backgroundColor = NSColor.controlBackgroundColor.CGColor;
  }];
  // Rows (and the selected pill) 9 pt in from each side of the card.
  _suggestionScroll.frame = NSMakeRect(9, 9 + footH, W - 18, MAX(0, listH - 13));
  _suggestionTable.tableColumns.firstObject.width = W - 18;
  _suggestionScroll.hidden = listH == 0;
  _commandDivider.frame = NSMakeRect(0, h - 64, W, 1);
  if (inPlace) _commandScrim.hidden = YES;
  else [self updateCommandScrim];
  _commandDivider.hidden = listH == 0;
}

// Site Search (Arc: type a site's name, then Tab). NotArc's own short list of sites and their public search URLs.
static NSArray<NSDictionary*>* SiteSearches() {
  static NSArray* list;
  if (!list)
    list = @[
      @{@"name" : @"Google", @"keys" : @[ @"google" ], @"url" : @"https://www.google.com/search?q=%s"},
      @{@"name" : @"Wikipedia", @"keys" : @[ @"wikipedia", @"wiki" ], @"url" : @"https://en.wikipedia.org/w/index.php?search=%s"},
      @{@"name" : @"YouTube", @"keys" : @[ @"youtube", @"yt" ], @"url" : @"https://www.youtube.com/results?search_query=%s"},
      @{@"name" : @"GitHub", @"keys" : @[ @"github", @"gh" ], @"url" : @"https://github.com/search?q=%s"},
      @{@"name" : @"Amazon", @"keys" : @[ @"amazon" ], @"url" : @"https://www.amazon.com/s?k=%s"},
      @{@"name" : @"Google Maps", @"keys" : @[ @"maps" ], @"url" : @"https://www.google.com/maps?q=%s"},
      @{@"name" : @"Google Images", @"keys" : @[ @"images" ], @"url" : @"https://www.google.com/search?q=%s&tbm=isch"},
      @{@"name" : @"DuckDuckGo", @"keys" : @[ @"duckduckgo", @"ddg" ], @"url" : @"https://duckduckgo.com/?q=%s"},
      @{@"name" : @"Reddit", @"keys" : @[ @"reddit" ], @"url" : @"https://www.reddit.com/search/?q=%s"},
      @{@"name" : @"X", @"keys" : @[ @"twitter", @"x.com" ], @"url" : @"https://x.com/search?q=%s"},
    ];
  return list;
}
NSDictionary* SiteSearchFor(NSString* typed) {  // pure, for tests
  NSString* t = [typed stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].lowercaseString;
  if (t.length < 2) return nil;
  for (NSDictionary* s in SiteSearches())
    for (NSString* k in s[@"keys"])
      if ([k isEqualToString:t] || ([k hasPrefix:t] && t.length >= 3)) return s;
  return nil;
}

static NSString* HostOf(NSString* url) {
  NSString* h = [NSURL URLWithString:url].host ?: @"";
  return [h hasPrefix:@"www."] ? [h substringFromIndex:4] : h;
}

// Match score: 0 = no match. Title/host prefix beats a substring anywhere.
static double MatchScore(NSString* q, NSString* title, NSString* url) {
  if (!q.length) return 1;
  NSString* t = title.lowercaseString ?: @"", *u = url.lowercaseString ?: @"", *h = HostOf(url).lowercaseString;
  if ([h hasPrefix:q]) return 6;
  if ([t hasPrefix:q]) return 5;
  if ([t rangeOfString:[@" " stringByAppendingString:q]].location != NSNotFound) return 4;
  if ([t containsString:q]) return 3;
  if ([u containsString:q]) return 2;
  return 0;
}

- (void)collectMenuActions:(NSMenu*)menu query:(NSString*)q into:(NSMutableArray*)out {
  for (NSMenuItem* mi in menu.itemArray) {
    if (mi.submenu) {
      [self collectMenuActions:mi.submenu query:q into:out];
      continue;
    }
    if (mi.isSeparatorItem || !mi.action || !mi.title.length || mi.hidden) continue;
    if (mi.action == @selector(newTab:) || mi.action == @selector(openLocation:)) continue;  // we're already here
    double m = MatchScore(q, mi.title, nil);
    if (m <= 0) continue;
    // Arc lists only what can be done now (outside a split: Add Split View, not Close this Split Pane). NotArc's own
    // commands say so in -validateMenuItem:; AppKit's (Font, Writing Tools...) judge by a focus the bar doesn't have.
    if ((!mi.target || mi.target == self) && [self respondsToSelector:mi.action] && ![(id<NSMenuItemValidation>)self validateMenuItem:mi]) continue;
    [out addObject:@{ @"kind" : @"action", @"title" : mi.title, @"subtitle" : menu.title ?: @"",
                      @"key" : [@"action:" stringByAppendingString:NSStringFromSelector(mi.action)], @"item" : mi,
                      @"score" : @(m + 0.5) }];
  }
}

// Arc's command bar has actions no menu holds (Arc's own titles; the other words find them too): Close All Folders,
// Reveal All Folders (this Space's folders), Duplicate current tab and Rename current item.
- (void)collectCommandOnlyActions:(NSString*)q into:(NSMutableArray<NSDictionary*>*)out {
  static NSArray<NSArray*>* const kActions = @[
    @[ @"Close All Folders", @"closeAllFolders:", @"Folders", @[ @"hide all folders" ] ],
    @[ @"Reveal All Folders", @"expandAllFolders:", @"Folders", @[ @"open all folders", @"show all folders" ] ],
    @[ @"Duplicate current tab", @"duplicateCurrentTab:", @"Tabs", @[ @"copy current tab" ] ],
    @[ @"Rename current item", @"renameCurrentItem:", @"Tabs", @[ @"change current item name" ] ],
  ];
  for (NSArray* a in kActions) {
    if (([a[1] isEqual:@"duplicateCurrentTab:"] || [a[1] isEqual:@"renameCurrentItem:"]) && !_shown) continue;
    double m = MatchScore(q, a[0], nil);
    for (NSString* alias in a[3]) m = MAX(m, MatchScore(q, alias, nil));
    if (m <= 0) continue;
    NSMenuItem* mi = [[NSMenuItem alloc] initWithTitle:a[0] action:NSSelectorFromString(a[1]) keyEquivalent:@""];
    mi.target = self;
    [out addObject:@{ @"kind" : @"action", @"title" : a[0], @"subtitle" : a[2],
                      @"key" : [@"action:" stringByAppendingString:a[1]], @"item" : mi, @"score" : @(m + 0.5) }];
  }
}
- (IBAction)duplicateCurrentTab:(id)sender {
  if (_shown) [self duplicateItem:_shown];
}
- (IBAction)renameCurrentItem:(id)sender {
  if (!_shown) return;
  [self revealCurrentTabInSidebar:sender];
  [self beginInlineRenameOfItem:_shown];
}
- (void)setAllFoldersExpanded:(BOOL)open {
  NSMutableArray<ArcItem*>* folders = [NSMutableArray array];  // parents before their children
  NSMutableArray<ArcItem*>* stack = [[self sectionsOfSpace:_space] mutableCopy];
  while (stack.count) {
    ArcItem* it = stack.firstObject;
    [stack removeObjectAtIndex:0];
    if (it.isFolder) [folders addObject:it];
    if (it.isFolder || it.isSection) [stack addObjectsFromArray:it.children];
  }
  if (open)
    for (ArcItem* f in folders) [_outline expandItem:f];
  else
    for (ArcItem* f in folders.reverseObjectEnumerator) [_outline collapseItem:f];
  for (ArcItem* f in folders) [_outline reloadItem:f];  // folder icons show open / closed
}
- (IBAction)closeAllFolders:(id)sender { [self setAllFoldersExpanded:NO]; }
- (IBAction)expandAllFolders:(id)sender { [self setAllFoldersExpanded:YES]; }

- (NSArray<NSDictionary*>*)commandSuggestionsFor:(NSString*)text {
  NSString* q = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].lowercaseString;
  NSDictionary* picks = SettingObject(kSettingCommandPicks);
  BOOL urlOnly = _commandOpensSplit || _commandOpensLittle || _commandOpensIncognito;
  NSMutableArray<NSDictionary*>* out = [NSMutableArray array];
  NSMutableSet<NSString*>* seenURLs = [NSMutableSet set];
  if (!_history && self.historyPath) _history = [[HistoryStore alloc] initWithPath:self.historyPath];

  if (_siteSearch) {  // Site Search: one row, the query on that site (Return runs it)
    if (q.length)
      [out addObject:@{ @"kind" : @"search", @"title" : text, @"subtitle" : [@"Search " stringByAppendingString:_siteSearch[@"name"]],
                        @"key" : @"go", @"text" : text }];
    return out;
  }
  if (!q.length && !urlOnly) {
    // Arc's empty bar: recent tabs (Switch to Tab), then a few actions, then top sites.
    NSUInteger tabs = 0;
    for (ArcItem* t in [self recentTabsForSwitcherMax:6]) {
      if (t == _shown || !t.url.length || tabs >= 4) continue;
      ArcSpace* sp = _space;
      [out addObject:@{ @"kind" : @"tab", @"title" : t.displayTitle ?: t.url, @"subtitle" : HostOf(t.url),
                        @"key" : [@"tab:" stringByAppendingString:t.itemID ?: t.url], @"item" : t, @"space" : sp }];
      [seenURLs addObject:t.url];
      ++tabs;
    }
    for (NSArray* a in @[ @[ @"New Split View", @"addVerticalSplit:" ], @[ @"New Little Window", @"newLittleWindow:" ],
                          @[ @"Capture Area", @"captureArea:" ] ]) {
      NSMenuItem* mi = [[NSMenuItem alloc] initWithTitle:a[0] action:NSSelectorFromString(a[1]) keyEquivalent:@""];
      mi.target = self;
      [out addObject:@{ @"kind" : @"action", @"title" : a[0], @"subtitle" : @"Action", @"key" : [@"action:" stringByAppendingString:a[1]],
                        @"item" : mi }];
    }
  }
  if (!q.length) {
    // Then the most visited sites.
    NSCountedSet* hosts = [NSCountedSet set];
    NSMutableDictionary* lastURL = [NSMutableDictionary dictionary];
    for (ArchivedTab* v in _history.visits) {
      NSString* h = HostOf(v.url);
      if (!h.length) continue;
      [hosts addObject:h];
      lastURL[h] = [NSString stringWithFormat:@"https://%@/", [NSURL URLWithString:v.url].host];
    }
    NSArray* top = [hosts.allObjects sortedArrayUsingComparator:^NSComparisonResult(id a, id b) {
      NSUInteger ca = [hosts countForObject:a], cb = [hosts countForObject:b];
      return ca == cb ? [a compare:b] : (ca > cb ? NSOrderedAscending : NSOrderedDescending);
    }];
    for (NSString* h in top) {
      if (out.count >= kMaxSuggestions || (urlOnly && out.count >= 6)) break;
      if ([seenURLs containsObject:lastURL[h]]) continue;
      [out addObject:@{ @"kind" : @"site", @"title" : h, @"subtitle" : @"", @"key" : [@"site:" stringByAppendingString:h],
                        @"url" : lastURL[h] }];
    }
    return out;
  }

  NSMutableArray<NSDictionary*>* ranked = [NSMutableArray array];
  if (!urlOnly) {
    for (ArcSpace* sp in _spaces) {
      for (ArcItem* t in [self tabsIn:[self sectionsOfSpace:sp]]) {
        NSString* url = t.url;
        double m = MatchScore(q, t.displayTitle, url);
        if (m <= 0 || t == _shown) continue;
        [seenURLs addObject:url ?: @""];
        double bonus = (t.browserId ? 1.5 : 1.0) + (sp == _space ? 0.3 : 0);
        [ranked addObject:@{ @"kind" : @"tab", @"title" : t.displayTitle ?: url, @"subtitle" :
                               sp == _space ? HostOf(url) : [NSString stringWithFormat:@"%@ · %@", HostOf(url), sp.title],
                             @"key" : [@"tab:" stringByAppendingString:t.itemID ?: url], @"item" : t, @"space" : sp,
                             @"spaceName" : sp == _space ? @"" : (sp.title ?: @""), @"score" : @(m + bonus) }];
      }
      double m = MatchScore(q, sp.title, nil);
      if (m > 0 && sp != _space)
        [ranked addObject:@{ @"kind" : @"space", @"title" : sp.iconEmoji.length ? [NSString stringWithFormat:@"%@ %@", sp.iconEmoji, sp.title] : sp.title,
                             @"subtitle" : @"Switch Space", @"key" : [@"space:" stringByAppendingString:sp.spaceID ?: sp.title],
                             @"space" : sp, @"score" : @(m + 1.2) }];
    }
    [self collectMenuActions:NSApp.mainMenu query:q into:ranked];
    [self collectCommandOnlyActions:q into:ranked];
  }
  NSUInteger scanned = 0;
  for (ArchivedTab* v in _history.visits.reverseObjectEnumerator) {
    if (++scanned > 5000) break;
    if ([seenURLs containsObject:v.url]) continue;
    double m = MatchScore(q, v.title, v.url);
    if (m <= 0) continue;
    [seenURLs addObject:v.url];
    [ranked addObject:@{ @"kind" : @"history", @"title" : v.title.length ? v.title : v.url, @"subtitle" : HostOf(v.url),
                         @"key" : [@"url:" stringByAppendingString:v.url], @"url" : v.url, @"score" : @(m) }];
  }
  // Learned ranking: every earlier pick of the same suggestion adds weight (capped).
  NSArray* sorted = [ranked sortedArrayUsingComparator:^NSComparisonResult(NSDictionary* a, NSDictionary* b) {
    double sa = [a[@"score"] doubleValue] + MIN(10, [picks[a[@"key"]] doubleValue]) * 1.5;
    double sb = [b[@"score"] doubleValue] + MIN(10, [picks[b[@"key"]] doubleValue]) * 1.5;
    return sa == sb ? NSOrderedSame : (sa > sb ? NSOrderedAscending : NSOrderedDescending);
  }];
  NSString* resolved = ResolveCommandBarInput(text) ?: text;
  BOOL looksURL = ![resolved containsString:@"?q="] && ![resolved containsString:@"search?"];
  // Arc 1.177 (shots/arc/7/bar-typed-*): a strong local match is the top hit, first and selected ("exam": the
  // example.org tab, whose address the field completes; "split": Add Split View); then the typed text itself; then
  // the other local results, open tabs, Spaces and actions before history; the engine's suggestions only fill what's
  // left. Strong: the address starts with the text, or the title or one of its words does.
  NSDictionary* top = nil;
  for (NSDictionary* d in sorted) {
    NSString* url = [d[@"kind"] isEqual:@"tab"] ? ((ArcItem*)d[@"item"]).url : d[@"url"];
    NSString* title = [d[@"kind"] isEqual:@"tab"] ? (((ArcItem*)d[@"item"]).displayTitle ?: d[@"title"]) : d[@"title"];
    if (MatchScore(q, title, url) >= 4) {
      top = d;
      break;
    }
  }
  if (top) [out addObject:top];
  [out addObject:@{ @"kind" : @"go", @"title" : text, @"subtitle" : looksURL ? resolved : @"Search", @"key" : @"go", @"text" : text }];
  NSMutableArray<NSDictionary*>* later = [NSMutableArray array];
  for (NSDictionary* d in sorted) {
    if (d == top) continue;
    if ([d[@"kind"] isEqual:@"history"]) [later addObject:d];
    else if (out.count < kMaxSuggestions) [out addObject:d];
  }
  for (NSDictionary* d in later) {
    if (out.count >= kMaxSuggestions) break;
    [out addObject:d];
  }
  NSString* typed = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
  if (_searchSuggestions.count && [_suggestQuery isEqualToString:typed]) {
    NSUInteger added = 0;
    for (NSString* s in _searchSuggestions) {
      if (added >= 3 || out.count >= kMaxSuggestions) break;
      if ([s.lowercaseString isEqualToString:q]) continue;
      [out addObject:@{ @"kind" : @"search", @"title" : s, @"subtitle" : @"Search", @"key" : @"go", @"text" : s }];
      ++added;
    }
  }
  // Max (#58): "Ask ChatGPT" for typed questions, last so it never pushes tabs or history down.
  if (!urlOnly)
    if (NSDictionary* ask = [self maxChatGPTSuggestionFor:text]) [out addObject:ask];
  return out;
}

- (void)suggestionClicked:(id)sender {
  NSInteger row = _suggestionTable.clickedRow;
  if (row >= 0 && row < (NSInteger)_suggestionList.items.count) [self performCommandSuggestion:_suggestionList.items[row]];
}

- (void)performCommandSuggestion:(NSDictionary*)s {
  NSString* kind = s[@"kind"];
  if (![kind isEqualToString:@"go"]) {
    NSMutableDictionary* picks = [SettingObject(kSettingCommandPicks) mutableCopy] ?: [NSMutableDictionary dictionary];
    picks[s[@"key"]] = @([picks[s[@"key"]] integerValue] + 1);
    if (picks.count > 500) [picks removeAllObjects];  // keep it small; ranking simply relearns
    SettingSetObject(kSettingCommandPicks, picks);
  }
  BOOL split = _commandOpensSplit, little = _commandOpensLittle, newTab = _commandOpensNewTab;
  BOOL incognito = _commandOpensIncognito;
  _commandOpensSplit = NO;
  _commandOpensLittle = NO;
  _commandOpensIncognito = NO;
  if (_commandBar.isVisible) [self hideCommandBar];
  if ([kind isEqualToString:@"tab"]) {
    ArcSpace* sp = s[@"space"];
    if (sp != _space) [self switchToSpace:sp];
    [self showItem:s[@"item"]];
  } else if ([kind isEqualToString:@"space"]) {
    [self switchToSpace:s[@"space"]];
  } else if ([kind isEqualToString:@"chatgpt"]) {
    [self openInNewTab:s[@"url"]];  // always a new tab, in this Space's own chatgpt.com sign-in
  } else if ([kind isEqualToString:@"action"]) {
    NSMenuItem* mi = s[@"item"];
    [NSApp sendAction:mi.action to:mi.target from:mi];
  } else {
    NSString* target = s[@"url"] ?: s[@"text"];
    if (incognito) [self openIncognitoWindow:target];
    else if (little) [self openLittleWindow:target];
    else if (split) [self openInSplit:target horizontal:_pendingSplitHorizontal before:_splitBefore];
    else if (newTab) [self openInNewTab:target];
    else [self navigateCurrentTab:target];
  }
}

// Arc dims the whole window in the Space's colour while the command bar is open, and fills the selected row with
// that colour, a shade deeper (Arc blue on the default theme).
- (NSColor*)commandSpaceColor {
  NSColor* c = _space.themeColors.count ? ColorFromHex(_space.themeColors.firstObject) : nil;
  return [c colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
}
- (void)updateCommandScrim {
  NSView* root = self.window.contentView;
  if (!_commandScrim) {
    _commandScrim = [[NSView alloc] initWithFrame:root.bounds];
    _commandScrim.wantsLayer = YES;
    _commandScrim.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    // A click anywhere outside the bar closes it, as in Arc.
    [_commandScrim addGestureRecognizer:[[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(hideCommandBar)]];
  }
  NSColor* sc = [self commandSpaceColor];
  BOOL dark = IsDark(root);
  NSColor* tint = sc ?: (dark ? ColorFromHex(@"#120C39") : [NSColor colorWithWhite:0.9 alpha:1]);
  (void)tint;
  // Arc 1.177 doesn't dim the window behind the bar (shots/arc/7: example.org's own #eee / #222 show unchanged); the
  // clear view stays so a click outside still closes it.
  _commandScrim.layer.backgroundColor = NSColor.clearColor.CGColor;
  _commandScrim.frame = root.bounds;
  if (_commandScrim.superview != root) [root addSubview:_commandScrim positioned:NSWindowAbove relativeTo:nil];
  _commandScrim.hidden = NO;
  if (sc) {
    CGFloat hh, ss, bb, aa;
    [sc getHue:&hh saturation:&ss brightness:&bb alpha:&aa];
    gCommandPillColor = [NSColor colorWithHue:hh saturation:MIN(1, ss * 1.15 + 0.1) brightness:MAX(0.25, bb * 0.72) alpha:1];
  } else {
    gCommandPillColor = nil;
  }
}
// The Site Search capsule sits at the start of the input ("Search Wikipedia"); the field moves right of it.
- (void)setSiteSearch:(NSDictionary*)site {
  _siteSearch = site;
  if (!_siteCapsule) {
    _siteCapsule = [NSTextField labelWithString:@""];
    _siteCapsule.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
    _siteCapsule.alignment = NSTextAlignmentCenter;
    _siteCapsule.wantsLayer = YES;
    _siteCapsule.layer.cornerRadius = 7;
    _siteCapsule.identifier = @"siteCapsule";
    [_commandField.superview addSubview:_siteCapsule];
  }
  if (site) {
    _siteCapsule.stringValue = [@"Search " stringByAppendingString:site[@"name"]];
    __block NSColor* pill = gCommandPillColor;
    if (!pill)
      [_commandField.effectiveAppearance performAsCurrentDrawingAppearance:^{
        pill = [CommandSelectedColor() colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
      }];
    _siteCapsule.textColor = NSColor.whiteColor;
    _siteCapsule.layer.backgroundColor = pill.CGColor;
    CGFloat w = ceil(_siteCapsule.attributedStringValue.size.width) + 18;
    _siteCapsule.frame = NSMakeRect(48, 0, w, 24);
    _commandField.stringValue = @"";
  }
  _siteCapsule.hidden = !site;
  [self refreshSuggestions];
}
- (NSString*)siteSearchState {  // tests (V31)
  return _siteSearch ? [NSString stringWithFormat:@"capsule=%@ fieldAfter=%d", _siteCapsule.stringValue,
                                                  NSMinX(_commandField.frame) >= NSMaxX(_siteCapsule.frame)]
                     : @"none";
}
- (BOOL)commandBarHandleSelectorForTest:(SEL)sel {
  NSText* editor = [self.window fieldEditor:YES forObject:_commandField];
  return [self control:_commandField textView:(NSTextView*)editor doCommandBySelector:sel];
}
- (NSWindow*)commandBarWindow { return _commandBar; }
- (NSString*)commandBarGeometry {  // tests (V67, V71)
  NSRect bf = _commandBar.frame;
  BOOL onPill = NO;
  if (_addressPill.window) {
    NSRect pill = [self.window convertRectToScreen:[_addressPill convertRect:_addressPill.bounds toView:nil]];
    onPill = fabs(NSMinX(bf) - NSMinX(pill)) <= 1 && fabs(NSMaxY(bf) - NSMaxY(pill)) <= 1;
  }
  CommandBarCardView* card = [_commandBar.contentView.subviews.firstObject isKindOfClass:CommandBarCardView.class]
                                 ? (CommandBarCardView*)_commandBar.contentView.subviews.firstObject : nil;
  [card updateLayer];
  CGFloat alpha = card ? card.tintColor.alphaComponent : 1;
  return [NSString stringWithFormat:@"compact=%d onPill=%d width=%.0f rows=%lu rowH=%.0f font=%.0f scrim=%d radius=%.0f translucent=%d",
                                    _commandCompact, onPill, NSWidth(bf), (unsigned long)_suggestionList.items.count, kSuggestionRow,
                                    _commandField.font.pointSize, _commandScrim && !_commandScrim.hidden,
                                    card ? card.layer.cornerRadius : 0, card && alpha < 1 && card.blur != nil];
}
// The click-outside monitor: a click in any other window (the page, the sidebar, another panel) closes the bar
// without navigating; a click on the address pill itself only closes it (it would reopen otherwise).
- (NSEvent*)commandBarFilterEvent:(NSEvent*)e {
  if (!_commandBar.isVisible || e.window == _commandBar) return e;
  BOOL onPill = NO;
  if (e.window == self.window && _addressPill.window == self.window) {
    NSPoint p = [_addressPill convertPoint:e.locationInWindow fromView:nil];
    onPill = NSPointInRect(p, _addressPill.bounds);
  }
  [self dismissCommandBar];
  return onPill ? nil : e;
}
- (void)dismissCommandBar {  // closed without picking anything
  _commandOpensSplit = NO;
  _commandOpensLittle = NO;
  _commandOpensIncognito = NO;
  [self hideCommandBar];
}
// --- The address pill's hover row (Omar, Nov 11; V69) ---
static const NSUInteger kPillMaxExtensions = 2;  // Arc showed two of Omar's extensions in the pill; the rest are under More
- (NSArray<NotArcExtension*>*)pinnedExtensionsIn:(NSArray<NotArcExtension*>*)all {
  NSArray* saved = SettingObject(kSettingPinnedExtensions);
  NSMutableArray* out = [NSMutableArray array];
  if (![saved isKindOfClass:NSArray.class]) {  // never chosen: every extension that's on (Arc pins new ones)
    for (NotArcExtension* x in all) if (x.enabled) [out addObject:x];
    return out;
  }
  for (NSString* ident in saved)
    for (NotArcExtension* x in all) if (x.enabled && [x.extensionID isEqual:ident]) [out addObject:x];
  return out;
}
- (BOOL)extensionIsPinned:(NSString*)ident {
  NSArray* saved = SettingObject(kSettingPinnedExtensions);
  return ![saved isKindOfClass:NSArray.class] || [saved containsObject:ident];
}
- (void)setExtension:(NSString*)ident pinned:(BOOL)pinned {
  if (!ident.length) return;
  NSArray* saved = SettingObject(kSettingPinnedExtensions);
  NSMutableArray* list = [NSMutableArray array];
  if ([saved isKindOfClass:NSArray.class]) [list addObjectsFromArray:saved];
  else for (NotArcExtension* x in [self installedExtensions]) if (x.extensionID.length) [list addObject:x.extensionID];
  [list removeObject:ident];
  if (pinned) [list addObject:ident];
  SettingSetObject(kSettingPinnedExtensions, list);
  [self rebuildPillExtensions];
}
// A newly installed or copied extension is pinned, as in Arc (only matters once a pin list was saved).
- (void)pinNewExtension:(NSString*)ident {
  NSArray* saved = SettingObject(kSettingPinnedExtensions);
  if ([saved isKindOfClass:NSArray.class] && ident.length && ![saved containsObject:ident])
    SettingSetObject(kSettingPinnedExtensions, [saved arrayByAddingObject:ident]);
}
- (IBAction)togglePinExtension:(NSMenuItem*)sender {
  NotArcExtension* x = sender.representedObject;
  [self setExtension:x.extensionID pinned:![self extensionIsPinned:x.extensionID]];
}

- (NSMenu*)pillMenuForExtension:(NotArcExtension*)x {
  NSMenu* m = [[NSMenu alloc] initWithTitle:x.name ?: @""];
  m.autoenablesItems = NO;
  if (x.popupPage) [m addItem:[self pickerItem:@"Open" action:@selector(openExtensionPopupFromPill:) object:x]];
  if (x.optionsPage) [m addItem:[self pickerItem:@"Options" action:@selector(openExtensionOptions:) object:x]];
  [m addItem:[self pickerItem:@"Unpin" action:@selector(togglePinExtension:) object:x]];
  [m addItem:NSMenuItem.separatorItem];
  [m addItem:[self pickerItem:@"Manage Extensions" action:@selector(manageExtensions:) object:nil]];
  m.itemArray.lastObject.enabled = ChromePagesEnabled();
  return m;
}

- (void)rebuildPillExtensions {
  if (!_addressPill) return;
  _pillExtensionsProfile = _space.profileDirectory ?: @"";
  for (NSButton* b in _pinnedExtensionButtons) [b removeFromSuperview];
  NSArray<NotArcExtension*>* all = [self installedExtensions];
  _pillInstalledCount = all.count;
  NSMutableArray<NSButton*>* buttons = [NSMutableArray array];
  NSMutableDictionary* byID = [NSMutableDictionary dictionary];
  for (NotArcExtension* x in [self pinnedExtensionsIn:all]) {
    if (buttons.count >= kPillMaxExtensions || !x.extensionID.length) break;
    NSImage* icon = x.iconPath ? [[NSImage alloc] initWithContentsOfFile:x.iconPath] : nil;
    BOOL own = icon != nil;
    if (!icon) icon = [NSImage imageWithSystemSymbolName:@"puzzlepiece.extension.fill" accessibilityDescription:x.name];
    icon.size = NSMakeSize(16, 16);
    NSButton* b = [NSButton buttonWithImage:icon target:self action:@selector(pillExtensionClicked:)];
    b.bordered = NO;
    b.imageScaling = NSImageScaleProportionallyDown;
    b.toolTip = x.name;
    b.identifier = [@"ext:" stringByAppendingString:x.extensionID];
    b.tag = 90;
    b.frame = NSMakeRect(0, 5, 26, 26);
    if (!own) b.contentTintColor = NSColor.secondaryLabelColor;
    b.menu = [self pillMenuForExtension:x];
    [_addressPill addSubview:b];
    [buttons addObject:b];
    byID[x.extensionID] = x;
  }
  _pinnedExtensionButtons = buttons;
  _pillExtensions = byID;
  [self layoutPillButtons];
  [self updatePillButtons];
}

- (void)layoutPillButtons {
  if (!_addressPill) return;
  // Arc 1.177 (shots/arc/3/pill-hover-*): with no extensions the hovered pill holds only Copy URL and Site Controls;
  // adding one is in the site control center's Extensions section.
  _extensionsButton.hidden = _pillInstalledCount == 0;
  NSMutableArray<NSButton*>* order = [NSMutableArray array];
  if (!_devToolsButton.hidden) [order addObject:_devToolsButton];
  [order addObjectsFromArray:_pinnedExtensionButtons ?: @[]];
  if (!_extensionsButton.hidden) [order addObject:_extensionsButton];
  if (_copyURLButton) [order addObject:_copyURLButton];
  if (_siteControlsButton) [order addObject:_siteControlsButton];
  // Arc: 28 pt apart, the last one centred 19 pt in from the pill's right end (its icons' ink lines up there).
  CGFloat W = _addressPill.bounds.size.width, px = W - 5 - 28 * (CGFloat)order.count;
  for (NSButton* b in order) {
    b.frame = NSMakeRect(px, 4, 28, 28);
    px += 28;
  }
  _pillButtonOrder = order;
  NSRect f = _addressPillText.frame;
  // With no page (a new window) the placeholder takes the whole pill, as in Arc: there's nothing to copy or control.
  f.size.width = _addressPillText.stringValue.length ? MAX(40, W - 11 - 8 - 28 * (CGFloat)order.count) : MAX(40, W - 20);
  _addressPillText.frame = f;
}

- (NSString*)pillButtonOrder {  // tests (V69)
  NSMutableArray* ids = [NSMutableArray array];
  for (NSButton* b in _pillButtonOrder) if (!b.hidden && b.superview == _addressPill) [ids addObject:b.identifier ?: @"?"];
  return [ids componentsJoinedByString:@","];
}
- (BOOL)pillExtensionHasOwnIcon:(NSString*)ident {
  for (NSButton* b in _pinnedExtensionButtons)
    if ([b.identifier isEqual:[@"ext:" stringByAppendingString:ident ?: @""]]) return b.image && !b.image.isTemplate;
  return NO;
}
- (IBAction)pillExtensionClicked:(NSButton*)sender {
  NotArcExtension* x = _pillExtensions[[sender.identifier substringFromIndex:4]];
  if (!x) return;
  if (x.popupPage.length) {
    if (_extensionPopup.isOpen && _extensionAnchorOverride == sender) {  // a second click closes it, as in Arc
      [_extensionPopup closeBecause:@"toggle"];
      return;
    }
    _extensionAnchorOverride = sender;
    if (![self showPopupOfExtension:x]) _extensionAnchorOverride = nil;
  } else if (x.optionsPage.length) {
    [self openExtensionPage:x.optionsPage of:x];
  } else {
    [self showExtensionPicker:sender];
  }
}
- (IBAction)openExtensionPopupFromPill:(NSMenuItem*)sender {
  NotArcExtension* x = sender.representedObject;
  for (NSButton* b in _pinnedExtensionButtons)
    if ([b.identifier isEqual:[@"ext:" stringByAppendingString:x.extensionID ?: @""]]) {
      [self pillExtensionClicked:b];
      return;
    }
  [self showPopupOfExtension:x];
}
- (ExtensionPopup*)clickPillExtensionForTest:(NSString*)ident {
  for (NSButton* b in _pinnedExtensionButtons)
    if ([b.identifier isEqual:[@"ext:" stringByAppendingString:ident ?: @""]]) {
      [self pillExtensionClicked:b];
      return _extensionPopup;
    }
  return nil;
}
- (void)hideCommandBar {
  if (_siteSearch) {
    _siteSearch = nil;
    _siteCapsule.hidden = YES;
  }
  _commandScrim.hidden = YES;
  if (_commandClickMonitor) {
    [NSEvent removeMonitor:_commandClickMonitor];
    _commandClickMonitor = nil;
  }
  _commandBarWasKey = NO;
  [self.window removeChildWindow:_commandBar];
  [_commandBar orderOut:nil];
  [self.window makeKeyWindow];
}

- (BOOL)control:(NSControl*)control textView:(NSTextView*)textView doCommandBySelector:(SEL)command {
  if (control && control == _newSpaceFields[@"name"]) {  // Arc: Return creates the Space, Esc cancels
    if (command == @selector(insertNewline:)) {
      [self finishNewSpace:YES];
      return YES;
    }
    if (command == @selector(cancelOperation:)) {
      [self finishNewSpace:NO];
      return YES;
    }
  }
  if (control == _findField) {
    if (command == @selector(insertNewline:)) {
      BOOL shift = (NSApp.currentEvent.modifierFlags & NSEventModifierFlagShift) != 0;
      [self findText:_findField.stringValue forward:!shift];
      return YES;
    }
    if (command == @selector(cancelOperation:)) {
      [self hideFindBar];
      return YES;
    }
    return NO;
  }
  if (command == @selector(insertTab:)) {
    // Arc: a site's name then Tab starts Site Search (a capsule in the bar); otherwise Tab completes the selection.
    NSDictionary* site = _siteSearch ? nil : SiteSearchFor(_commandField.stringValue);
    if (site) {
      [self setSiteSearch:site];
      return YES;
    }
    NSInteger r = _suggestionTable.selectedRow;
    if (r >= 0 && r < (NSInteger)_suggestionList.items.count) {
      NSDictionary* s = _suggestionList.items[r];
      NSString* fill = s[@"url"] ?: ([s[@"kind"] isEqual:@"tab"] ? ((ArcItem*)s[@"item"]).url : s[@"text"] ?: s[@"title"]);
      if (fill.length) {
        _commandField.stringValue = fill;
        _commandTyped = fill;
        textView.selectedRange = NSMakeRange(fill.length, 0);
        [self refreshSuggestions];
      }
    }
    return YES;
  }
  if (command == @selector(deleteBackward:) && _siteSearch && !_commandField.stringValue.length) {
    [self setSiteSearch:nil];  // Backspace on an empty field drops the capsule
    return YES;
  }
  if (command == @selector(moveDown:) || command == @selector(moveUp:)) {
    NSInteger n = (NSInteger)_suggestionList.items.count;
    if (!n) return YES;
    NSInteger r = _suggestionTable.selectedRow + (command == @selector(moveDown:) ? 1 : -1);
    r = (r + n) % n;
    [_suggestionTable selectRowIndexes:[NSIndexSet indexSetWithIndex:r] byExtendingSelection:NO];
    [_suggestionTable scrollRowToVisible:r];
    return YES;
  }
  if (command == @selector(insertNewline:) && _siteSearch) {
    NSString* q = [_commandField.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    NSString* url = [_siteSearch[@"url"] stringByReplacingOccurrencesOfString:@"%s"
                                                                   withString:[q stringByAddingPercentEncodingWithAllowedCharacters:
                                                                                     NSCharacterSet.URLQueryAllowedCharacterSet] ?: @""];
    BOOL newTab = _commandOpensNewTab;
    [self hideCommandBar];
    if (q.length) {
      if (newTab) [self openInNewTab:url];
      else [self navigateCurrentTab:url];
    }
    return YES;
  }
  // Arc: Shift+Return opens the choice in a Little Window, Cmd+Return opens it in a background tab.
  NSEventModifierFlags mods = NSApp.currentEvent.modifierFlags;
  if (command == @selector(insertNewline:) && (mods & (NSEventModifierFlagShift | NSEventModifierFlagCommand)) &&
      !_commandOpensSplit && !_commandOpensIncognito) {
    NSInteger r = _suggestionTable.selectedRow;
    NSDictionary* s = r >= 0 && r < (NSInteger)_suggestionList.items.count ? _suggestionList.items[r] : nil;
    NSString* target = [s[@"kind"] isEqual:@"tab"] ? ((ArcItem*)s[@"item"]).url : (s[@"url"] ?: s[@"text"] ?: _commandField.stringValue);
    if (![s[@"kind"] isEqual:@"action"] && ![s[@"kind"] isEqual:@"space"] && target.length) {
      [self hideCommandBar];
      if (mods & NSEventModifierFlagShift) [self openLittleWindow:target];
      else [self openInNewTab:target background:YES];
      return YES;
    }
  }
  if (command == @selector(insertNewline:) && _suggestionTable.selectedRow >= 0 &&
      _suggestionTable.selectedRow < (NSInteger)_suggestionList.items.count &&
      ![_suggestionList.items[_suggestionTable.selectedRow][@"kind"] isEqualToString:@"go"]) {
    [self performCommandSuggestion:_suggestionList.items[_suggestionTable.selectedRow]];
    return YES;
  }
  if (command == @selector(insertNewline:)) {
    NSString* text = _commandField.stringValue;
    [self hideCommandBar];
    if (!_commandOpensIncognito && !_commandOpensLittle && [text containsString:@"\n"] && [self openSplitFromText:text]) {
      _commandOpensSplit = NO;  // a pasted shared split: one split with all its pages
      return YES;
    }
    if (_commandOpensIncognito) [self openIncognitoWindow:text];
    else if (_commandOpensLittle) [self openLittleWindow:text];
    else if (_commandOpensSplit) [self openInSplit:text horizontal:_pendingSplitHorizontal before:_splitBefore];
    else if (_commandOpensNewTab) [self openInNewTab:text];
    else [self navigateCurrentTab:text];
    _commandOpensSplit = NO;
    _commandOpensLittle = NO;
    _commandOpensIncognito = NO;
    return YES;
  }
  if (command == @selector(cancelOperation:)) {
    [self dismissCommandBar];
    return YES;
  }
  return NO;
}

- (IBAction)newTab:(id)sender {
  _commandOpensSplit = NO;
  _commandOpensLittle = NO;
  _commandOpensIncognito = NO;
  [self showCommandBarForNewTab:YES];
}
- (IBAction)openLocation:(id)sender { [self showCommandBarForNewTab:NO]; }
- (IBAction)closeTab:(id)sender { [self closeCurrentTab]; }

- (void)openInNewTab:(NSString*)input background:(BOOL)background {
  if (!background) {
    [self openInNewTab:input];
    return;
  }
  NSString* url = ResolveCommandBarInput(input);
  if (!url || !_space) return;
  ArcItem* tab = [ArcItem new];
  tab.itemID = NSUUID.UUID.UUIDString;
  tab.url = url;
  tab.children = [NSMutableArray array];
  tab.lastActiveAt = [NSDate date];
  [_space.unpinned.children insertObject:tab atIndex:0];
  [_outline reloadItem:_space.unpinned reloadChildren:YES];
  [self scheduleSave];  // the web view is created when the tab is first shown
}

// Arc puts new tabs at the top of the current Space's Today section.
- (void)openInNewTab:(NSString*)input {
  if ([input hasPrefix:@"notarc://easel/"]) {  // an easel reopened from the archive
    NSString* eid = [input substringFromIndex:@"notarc://easel/".length];
    if (eid.length && [eid rangeOfString:@"/"].location == NSNotFound) [self createEaselWithID:eid];
    return;
  }
  if ([input hasPrefix:@"notarc://note/"]) {  // a note reopened from the archive
    [self createNoteWithID:[input substringFromIndex:@"notarc://note/".length]];
    return;
  }
  NSString* url = ResolveCommandBarInput(input);
  if (!url || !_space) return;
  ArcItem* tab = [ArcItem new];
  tab.itemID = NSUUID.UUID.UUIDString;
  tab.url = url;
  tab.children = [NSMutableArray array];
  [_space.unpinned.children insertObject:tab atIndex:0];
  [_outline reloadItem:_space.unpinned reloadChildren:YES];
  [self scheduleSave];
  [self showItem:tab];
}

- (void)navigateCurrentTab:(NSString*)input {
  NSString* url = ResolveCommandBarInput(input);
  if (!url) return;
  if (!_shown) {
    [self openInNewTab:input];
    return;
  }
  auto it = _browsers.find(_shown.browserId);
  if (it == _browsers.end()) {
    // The tab's web view isn't created yet (its Space profile is still starting): load the new
    // address when it is, instead of dropping it.
    _shown.url = url;
    [self ensureBrowserForItem:_shown];
    [self scheduleSave];
    return;
  }
  it->second->GetMainFrame()->LoadURL(url.UTF8String);
}

static BOOL RemoveItem(ArcItem* parent, ArcItem* target) {
  if ([parent.children containsObject:target]) {
    [parent.children removeObject:target];
    return YES;
  }
  for (ArcItem* child in parent.children)
    if (RemoveItem(child, target)) return YES;
  return NO;
}

- (void)unloadItem:(ArcItem*)item {
  auto it = _browsers.find(item.browserId);
  if (it != _browsers.end()) {
    ChromePageHost* host = _chromePages[@(it->first)];
    if (host) {
      [host close];
      [_chromePages removeObjectForKey:@(it->first)];
    } else {
      NSView* view = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(it->second->GetHost()->GetWindowHandle());
      it->second->GetHost()->CloseBrowser(true);
      [view removeFromSuperview];  // child browsers are torn down when their view goes away
    }
    [gBrowserOwners removeObjectForKey:@(it->first)];
    _browsers.erase(it);
  }
  item.browserId = 0;
}

- (void)archiveItem:(ArcItem*)item space:(ArcSpace*)space reason:(NSString*)reason {
  if (!item.url.length) return;
  ArchivedTab* t = [ArchivedTab new];
  t.url = item.url;
  t.title = item.displayTitle;
  t.spaceID = space.spaceID;
  t.reason = reason;
  t.archivedAt = [NSDate date];
  [[self archive] addObject:t];
  if (self.archivePath) ArchiveStoreSave(_archive, self.archivePath);
}

- (NSMutableArray<ArchivedTab*>*)archive {
  if (!_archive) _archive = self.archivePath ? ArchiveStoreLoad(self.archivePath) : [NSMutableArray array];
  return _archive;
}

- (NSArray*)archivedTabs { return [self archive]; }

- (NSUndoManager*)sidebarUndoManager {
  if (!_undo) _undo = [NSUndoManager new];
  return _undo;
}
- (NSUndoManager*)windowWillReturnUndoManager:(NSWindow*)window { return [self sidebarUndoManager]; }
- (IBAction)undoCloseTab:(id)sender {
  if ([[self sidebarUndoManager].undoActionName isEqualToString:@"Close Tab"]) [[self sidebarUndoManager] undo];
}

// Undo of closing a Today tab: put it back where it was and take it out of the Archive.
- (void)restoreClosedItem:(ArcItem*)item parent:(ArcItem*)parent index:(NSUInteger)index
                    space:(ArcSpace*)space archived:(ArchivedTab*)archived {
  if (archived && [[self archive] containsObject:archived]) {
    [_archive removeObject:archived];
    if (self.archivePath) ArchiveStoreSave(_archive, self.archivePath);
  }
  if (space != _space && [_spaces containsObject:space]) [self switchToSpace:space];
  if (!Contains(space.unpinned, parent) && parent != space.unpinned) parent = space.unpinned;
  if (!Contains(space.unpinned, item))
    [parent.children insertObject:item atIndex:MIN(index, parent.children.count)];
  [_outline reloadData];
  for (ArcItem* section in [self sectionsOfSpace:_space]) [_outline expandItem:section];
  [self scheduleSave];
  [self showItem:item];
  __weak MainWindowController* weakSelf = self;
  [[self sidebarUndoManager] registerUndoWithTarget:self handler:^(id target) {
    MainWindowController* me = weakSelf;
    if (!me) return;
    [me showItem:item];
    [me closeCurrentTab];
  }];
  [[self sidebarUndoManager] setActionName:@"Close Tab"];
}

- (void)closeCurrentTab { [self closeSidebarTab:_shown]; }
- (void)rowCloseClicked:(NSButton*)sender {
  NSInteger row = [_outline rowForView:sender];
  ArcItem* item = row >= 0 ? [_outline itemAtRow:row] : nil;
  if (item.isSplit && item == [self splitGroupOfShown]) item = _shown;  // the split row closes its shown pane
  else if (item.isSplit) item = item.children.firstObject;
  if (item) [self closeSidebarTab:item];
}
- (NSString*)tabRowAccessoriesForItem:(ArcItem*)item {  // tests (visual parity V2)
  NSInteger row = [_outline rowForItem:item];
  NSTableCellView* cell = row >= 0 ? [_outline viewAtColumn:0 row:row makeIfNecessary:YES] : nil;
  RowCloseButton* b = [cell viewWithTag:81];
  NSTextField* l = cell.textField;
  BOOL ellipsis = l.lineBreakMode == NSLineBreakByTruncatingTail;
  BOOL roomForClose = b && (b.hidden || NSMaxX(l.frame) <= NSMinX(b.frame));
  return [NSString stringWithFormat:@"close=%d ellipsis=%d room=%d", b && !b.hidden, ellipsis, roomForClose];
}
- (void)reloadSidebarItemForTest:(ArcItem*)item { [_outline reloadItem:item]; }
- (NSUInteger)tabRowBadgesForTest:(ArcItem*)item {  // tests: shown things on a tab row besides its icon, title and x
  NSInteger row = [_outline rowForItem:item];
  NSTableCellView* cell = row >= 0 ? [_outline viewAtColumn:0 row:row makeIfNecessary:YES] : nil;
  NSUInteger n = 0;
  for (NSView* v in cell.subviews)
    if (!v.hidden && v.alphaValue > 0.01 && v != cell.imageView && v != cell.textField && v.tag != 81) ++n;
  return n;
}

- (BOOL)pressCloseButtonOfItem:(ArcItem*)item {  // tests
  NSInteger row = [_outline rowForItem:item];
  NSTableCellView* cell = row >= 0 ? [_outline viewAtColumn:0 row:row makeIfNecessary:YES] : nil;
  RowCloseButton* b = [cell viewWithTag:81];
  if (!b.applies) return NO;
  [self rowCloseClicked:b];
  return YES;
}

// Closes one tab: the shown one (then the next open tab is shown) or any other row's close button (the shown tab
// stays). Today tabs are archived and removed; pinned tabs and Favorites are unloaded and keep their place.
- (void)closeSidebarTab:(ArcItem*)item {
  if (!item) return;
  BOOL wasShown = item == _shown;
  NSArray<ArcItem*>* tabs = _space.allTabs;
  NSUInteger index = [tabs indexOfObject:item];
  BOOL isToday = Contains(_space.unpinned, item);
  ArcItem* undoParent = nil;
  NSUInteger undoIndex = 0;
  if (isToday && ![self parentOfItem:item].isSplit) {
    undoParent = [self parentOfItem:item];
    undoIndex = [undoParent.children indexOfObject:item];
  }
  NSUInteger archiveCountBefore = [self archive].count;
  // A closed pinned pane stays pinned (unloaded) next to its split; a Today pane is archived.
  if ([self parentOfItem:item].isSplit) [self detachFromSplit:item keep:!isToday];
  if (isToday) [self archiveItem:item space:_space reason:@"manual"];  // Arc archives closed Today tabs
  ArchivedTab* archived = [self archive].count > archiveCountBefore ? _archive.lastObject : nil;
  [self unloadItem:item];
  if (undoParent) {
    ArcSpace* space = _space;
    __weak MainWindowController* weakSelf = self;
    [[self sidebarUndoManager] registerUndoWithTarget:self handler:^(id target) {
      [weakSelf restoreClosedItem:item parent:undoParent index:undoIndex space:space archived:archived];
    }];
    [[self sidebarUndoManager] setActionName:@"Close Tab"];
  }
  // Close and Keep Pinned: the tab stays and reopens at its saved URL.
  if (!isToday && item.pinnedURL.length) {
    item.url = item.pinnedURL;
    item.liveTitle = nil;
  }
  // Pinned tabs and Favorites stay in the sidebar (Arc just unloads them); Today tabs are removed.
  if (RemoveItem(_space.unpinned, item)) [_outline reloadItem:_space.unpinned reloadChildren:YES];
  else [_outline reloadItem:item];
  [self scheduleSave];
  if (!wasShown) {
    NSInteger row = _shown ? [_outline rowForItem:_shown] : -1;
    BOOL syncing = _syncingSidebar;
    _syncingSidebar = YES;  // only the highlight moves back; the shown tab doesn't change
    if (row >= 0) [_outline selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row] byExtendingSelection:NO];
    else [_outline deselectAll:nil];
    _syncingSidebar = syncing;
    return;
  }
  _shown = nil;
  NSArray<ArcItem*>* remaining = _space.allTabs;
  ArcItem* next = nil;
  for (NSUInteger i = MIN(index, remaining.count); i < remaining.count && !next; ++i)
    if (remaining[i].browserId) next = remaining[i];
  for (NSUInteger i = MIN(index, remaining.count); i-- > 0 && !next;)  // the bottom tab: the one above, as in Arc
    if (remaining[i].browserId) next = remaining[i];
  for (ArcItem* t in remaining)
    if (!next && t.browserId) next = t;
  if (next) [self showItem:next];
  else [_outline deselectAll:nil];
}

#pragma mark Sidebar organisation

static ArcItem* ParentOf(ArcItem* root, ArcItem* target) {
  for (ArcItem* child in root.children) {
    if (child == target) return root;
    ArcItem* found = ParentOf(child, target);
    if (found) return found;
  }
  return nil;
}

static BOOL Contains(ArcItem* root, ArcItem* target) {
  if (root == target) return YES;
  for (ArcItem* child in root.children)
    if (Contains(child, target)) return YES;
  return NO;
}

- (NSArray<ArcItem*>*)sectionsOfSpace:(ArcSpace*)space {
  NSMutableArray* out = [NSMutableArray array];
  if (space.favorites) [out addObject:space.favorites];
  if (space.pinned) [out addObject:space.pinned];
  if (space.unpinned) [out addObject:space.unpinned];
  return out;
}

- (ArcItem*)parentOfItem:(ArcItem*)item {
  for (ArcItem* section in [self sectionsOfSpace:_space]) {
    ArcItem* parent = ParentOf(section, item);
    if (parent) return parent;
  }
  return nil;
}

- (ArcItem*)sectionContaining:(ArcItem*)item {
  for (ArcItem* section in [self sectionsOfSpace:_space])
    if (Contains(section, item)) return section;
  return nil;
}

- (ArcItem*)currentPinnedSection { return _space.pinned; }

- (BOOL)moveItem:(ArcItem*)item toParent:(ArcItem*)parent index:(NSInteger)index {
  if (!item || !parent || item.isSection) return NO;
  if (!(parent.isSection || parent.isFolder)) return NO;
  if (parent.liveKind) return NO;  // a Live Folder's tabs come from its feed
  if (Contains(item, parent)) return NO;  // a folder can't go inside itself
  ArcItem* oldParent = [self parentOfItem:item];
  if (!oldParent || ![self sectionContaining:parent]) return NO;  // both must be in the current Space
  NSInteger oldIndex = [oldParent.children indexOfObject:item];
  [oldParent.children removeObjectAtIndex:oldIndex];
  if (oldParent == parent && index > oldIndex) index -= 1;  // removal shifted the target slot
  index = MAX(0, MIN(index, (NSInteger)parent.children.count));
  [parent.children insertObject:item atIndex:index];
  [_outline reloadData];
  for (ArcItem* section in [self sectionsOfSpace:_space]) [_outline expandItem:section];
  if (parent.isFolder) [_outline expandItem:parent];
  if (_shown) [self selectSidebarRowFor:_shown];
  [self scheduleSave];
  return YES;
}

#pragma mark Live Folders

static const NSUInteger kLiveFolderMaxItems = 25;
static const NSTimeInterval kLiveFolderRefreshInterval = 15 * 60;
static NSString* const kSpaceStartingError = @"The Space is still starting";

- (ArcItem*)createLiveFolderKind:(NSString*)kind source:(NSString*)source title:(NSString*)title {
  if (!_space || !kind.length || !source.length) return nil;
  ArcItem* f = [self createFolderNamed:title.length ? title : source];
  f.liveKind = kind;
  f.liveSource = source;
  f.liveDismissed = [NSMutableArray array];
  [_outline reloadItem:f];
  [self refreshLiveFolder:f done:nil];
  return f;
}
- (NSString*)askLiveFolderSource:(NSString*)message info:(NSString*)info placeholder:(NSString*)placeholder value:(NSString*)value {
  ArcAlert* alert = [ArcAlert new];
  alert.messageText = message;
  alert.informativeText = info;
  [alert addButtonWithTitle:@"Create"];
  [alert addButtonWithTitle:@"Cancel"];
  NSTextField* field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 300, 24)];
  field.placeholderString = placeholder;
  if (value.length) field.stringValue = value;
  alert.accessoryView = field;
  alert.window.initialFirstResponder = field;
  return [alert runModal] == NSAlertFirstButtonReturn ? field.stringValue : nil;
}
- (IBAction)newLiveFolder:(id)sender {
  NSString* cur = _shown && !_shown.noteID && !_shown.easelID ? [self itemCurrentURL:_shown] : nil;
  NSString* input = [self askLiveFolderSource:@"New Live Folder"
                                         info:@"Enter a feed address (RSS or Atom), a GitHub repository like github.com/owner/repo for "
                                               "its open pull requests (add /issues for its issues instead), or a YouTube channel. "
                                               "The folder keeps itself up to date."
                                  placeholder:@"github.com/owner/repo or https://example.com/feed.xml"
                                        value:[cur hasPrefix:@"https://github.com/"] ? cur : nil];
  if (input) [self createLiveFolderFromInput:input done:nil];
}
- (IBAction)newYouTubeLiveFolder:(id)sender {
  NSString* cur = _shown && !_shown.noteID && !_shown.easelID ? [self itemCurrentURL:_shown] : nil;
  NSString* input = [self askLiveFolderSource:@"New YouTube Live Folder"
                                         info:@"Enter a YouTube channel's address or @handle. Its newest videos show up in the "
                                               "folder (from YouTube's public channel feed)."
                                  placeholder:@"youtube.com/@channel"
                                        value:[[NSURL URLWithString:cur ?: @""].host.lowercaseString hasSuffix:@"youtube.com"] ? cur : nil];
  if (input) [self createLiveFolderFromInput:input done:nil];
}
- (IBAction)newMyPullRequestsFolder:(id)sender { [self createMyPullRequestsFolder]; }
// Your open pull requests and the ones waiting for your review, read from github.com with this Space's own sign-in.
// One per Space: asking again shows the existing folder and refreshes it.
- (ArcItem*)createMyPullRequestsFolder {
  if (!_space) return nil;
  NSMutableArray<ArcItem*>* mine = [NSMutableArray array];
  [self collectLiveFolders:_space.pinned into:mine];
  [self collectLiveFolders:_space.unpinned into:mine];
  for (ArcItem* f in mine)
    if ([f.liveKind isEqualToString:@"github-mine"]) {
      [_outline expandItem:f];
      [self refreshLiveFolder:f done:nil];
      return f;
    }
  return [self createLiveFolderKind:@"github-mine" source:@"@me" title:@"My Pull Requests"];
}
// Creates a Live Folder from what the user typed. YouTube addresses are read once to find the channel id.
- (void)createLiveFolderFromInput:(NSString*)input done:(void (^)(ArcItem* folder))done {
  NSDictionary* src = LiveFolderSourceFromInput(input, NO);
  if (!src) {
    if (!self.selfTestProfiles) NSBeep();
    if (done) done(nil);
    return;
  }
  NSString* kind = src[@"kind"], *source = src[@"source"];
  if ([kind isEqualToString:@"youtube"]) {
    NSString* page = src[@"resolve"] ?: [@"https://www.youtube.com/channel/" stringByAppendingString:source];
    __weak MainWindowController* weakSelf = self;
    LiveFolderResolveYouTube(page, ^(NSString* channelID, NSString* name, NSString* error) {
      MainWindowController* me = weakSelf;
      NSString* cid = channelID ?: source;  // a /channel/ address still works if its page couldn't be read
      if (!me || !cid) {
        if (me && !me.selfTestProfiles) {
          ArcAlert* a = [ArcAlert new];
          a.messageText = @"Couldn't find that YouTube channel";
          a.informativeText = error ?: @"";
          [a runModal];
        }
        if (done) done(nil);
        return;
      }
      ArcItem* f = [me createLiveFolderKind:@"youtube" source:cid title:name.length ? name : @"YouTube"];
      if (done) done(f);
    });
    return;
  }
  NSString* title = [kind isEqualToString:@"feed"] ? ([NSURL URLWithString:source].host ?: source)
                    : [NSString stringWithFormat:@"%@ %@", source.lastPathComponent,
                                                 [kind isEqualToString:@"github-prs"] ? @"Pull Requests" : @"Issues"];
  ArcItem* f = [self createLiveFolderKind:kind source:source title:title];
  if (done) done(f);
}
- (void)menuRefreshLive:(NSMenuItem*)mi { [self refreshLiveFolder:mi.representedObject done:nil]; }
- (void)menuDismissLive:(NSMenuItem*)mi {
  BOOL wasShown = mi.representedObject == _shown;
  [self dismissLiveFolderTab:mi.representedObject];
  if (wasShown) [self layoutPanes];
}
- (void)collectLiveFolders:(ArcItem*)item into:(NSMutableArray*)out {
  if (item.liveKind) [out addObject:item];
  for (ArcItem* c in item.children) [self collectLiveFolders:c into:out];
}
- (void)refreshStaleLiveFolders {
  NSMutableArray* all = [NSMutableArray array];
  for (ArcSpace* sp in _spaces) {
    [self collectLiveFolders:sp.pinned into:all];
    [self collectLiveFolders:sp.unpinned into:all];
  }
  for (ArcItem* f in all)
    if (!f.liveRefreshedAt || -f.liveRefreshedAt.timeIntervalSinceNow > kLiveFolderRefreshInterval) [self refreshLiveFolder:f done:nil];
}
// Merge fetched entries into the folder: keep tabs still in the feed (and their pages), add new ones in feed
// order, drop ones that left the feed. Entries the user closed are remembered and not added back.
- (void)applyLiveEntries:(NSArray<LiveFolderEntry*>*)entries toFolder:(ArcItem*)f {
  NSMutableDictionary<NSString*, ArcItem*>* existing = [NSMutableDictionary dictionary];
  for (ArcItem* c in f.children) {
    NSString* key = c.pinnedURL ?: c.url;
    if (key) existing[key] = c;
  }
  NSMutableArray<ArcItem*>* next = [NSMutableArray array];
  NSMutableSet* seen = [NSMutableSet set];
  for (LiveFolderEntry* e in entries) {
    if ([seen containsObject:e.url] || [f.liveDismissed containsObject:e.url]) continue;
    [seen addObject:e.url];
    ArcItem* c = existing[e.url];
    if (!c) {
      c = [ArcItem new];
      c.itemID = NSUUID.UUID.UUIDString;
      c.url = e.url;
      c.pinnedURL = e.url;  // like a pinned tab: closing it returns it to the feed's address
      c.children = [NSMutableArray array];
      // Arc: new entries come in unread once the folder has been filled (not the first fill, not status entries).
      c.liveUnread = f.liveFilled && ![e.url isEqualToString:kLiveFolderGitHubSignInURL] &&
                     ![e.url isEqualToString:kLiveFolderGitHubNoneURL];
    }
    c.title = e.title;
    [next addObject:c];
  }
  for (ArcItem* c in f.children)
    if (![next containsObject:c]) {
      if (c == _shown) continue;  // never pull the page you're reading out from under you
      [self unloadItem:c];
    }
  for (ArcItem* c in f.children)
    if (c == _shown && ![next containsObject:c]) [next addObject:c];
  // Dismissed entries that left the feed don't need remembering.
  NSMutableSet* inFeed = [NSMutableSet set];
  for (LiveFolderEntry* e in entries) [inFeed addObject:e.url];
  [f.liveDismissed filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString* u, NSDictionary*) { return [inFeed containsObject:u]; }]];
  f.children = next;
}
- (void)refreshLiveFolder:(ArcItem*)f done:(void (^)(BOOL ok))done {
  if (!f.liveKind) { if (done) done(NO); return; }
  __weak MainWindowController* weakSelf = self;
  f.liveRefreshedAt = [NSDate date];  // also throttles retries after an error
  void (^finish)(NSArray<LiveFolderEntry*>*, NSString*) = ^(NSArray<LiveFolderEntry*>* entries, NSString* error) {
    MainWindowController* me = weakSelf;
    if (!me) return;
    f.liveError = error;
    if (entries) [me applyLiveEntries:entries toFolder:f];
    if (entries && !f.liveSignInNeeded) f.liveFilled = YES;
    if ([me spaceOwningItem:f] == me->_space) {
      [me->_outline reloadItem:f reloadChildren:YES];
      if (me->_shown) [me selectSidebarRowFor:me->_shown];
    }
    [me scheduleSave];
    if (done) done(entries != nil);
  };
  if ([f.liveKind isEqualToString:@"github-mine"]) {
    [self fetchMyPullRequestsForFolder:f done:^(NSArray<LiveFolderEntry*>* entries, BOOL signedIn, NSString* error) {
      // Empty states: a sign-in entry while the Space isn't signed in to GitHub, else "No open pull requests".
      NSArray<LiveFolderEntry*>* shown = entries;
      if (entries && (!signedIn || !entries.count)) {
        LiveFolderEntry* e = [LiveFolderEntry new];
        e.url = signedIn ? kLiveFolderGitHubNoneURL : kLiveFolderGitHubSignInURL;
        e.title = signedIn ? @"No open pull requests" : @"Sign in to GitHub to see your pull requests";
        shown = @[ e ];
      }
      f.liveSignInNeeded = entries && !signedIn;
      if (!entries && [error isEqualToString:kSpaceStartingError]) f.liveRefreshedAt = nil;  // retry on the next tick
      finish(shown, error ?: (f.liveSignInNeeded ? @"Not signed in to GitHub" : nil));
    }];
    return;
  }
  LiveFolderFetch(f.liveKind, f.liveSource, kLiveFolderMaxItems, finish);
}
// Reads a page with a Space's own cookies (its sign-ins), like a tab in that Space would. Main queue callback.
- (void)fetchPage:(NSString*)url withCookiesOfSpace:(ArcSpace*)space
             done:(void (^)(NSString* html, NSString* error))done {
  if (LiveFolderTestPagesActive() || self.selfTestProfiles) {  // self-tests: local files only, never the network
    NSData* data = LiveFolderTestPage(url);
    NSString* html = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
    dispatch_async(dispatch_get_main_queue(), ^{ done(html, html ? nil : @"No network in self-tests"); });
    return;
  }
  CefRefPtr<CefRequestContext> ctx = space ? [self contextForSpace:space] : nullptr;
  if (!ctx || ![self contextIsReady:space.profileDirectory]) {
    dispatch_async(dispatch_get_main_queue(), ^{ done(nil, kSpaceStartingError); });
    return;
  }
  class PageFetch : public CefURLRequestClient {
   public:
    explicit PageFetch(void (^b)(NSString*, NSString*)) : b_([b copy]), data_([NSMutableData data]) {}
    void OnRequestComplete(CefRefPtr<CefURLRequest> request) override {
      CefRefPtr<CefResponse> resp = request->GetResponse();
      int status = resp ? resp->GetStatus() : 0;
      BOOL ok = request->GetRequestStatus() == UR_SUCCESS && status > 0 && status < 400;
      NSString* html = ok ? [[NSString alloc] initWithData:data_ encoding:NSUTF8StringEncoding] : nil;
      NSString* err = ok ? nil
                         : (status >= 400 ? [NSString stringWithFormat:@"GitHub answered %d", status]
                                          : @"Couldn't reach GitHub");
      void (^b)(NSString*, NSString*) = b_;
      dispatch_async(dispatch_get_main_queue(), ^{ b(html, err); });
    }
    void OnUploadProgress(CefRefPtr<CefURLRequest>, int64_t, int64_t) override {}
    void OnDownloadProgress(CefRefPtr<CefURLRequest>, int64_t, int64_t) override {}
    void OnDownloadData(CefRefPtr<CefURLRequest>, const void* data, size_t len) override {
      if (data_.length < 16 * 1024 * 1024) [data_ appendBytes:data length:len];
    }
    bool GetAuthCredentials(bool, const CefString&, int, const CefString&, const CefString&,
                            CefRefPtr<CefAuthCallback>) override { return false; }
   private:
    void (^b_)(NSString*, NSString*);
    NSMutableData* data_;
    IMPLEMENT_REFCOUNTING(PageFetch);
  };
  CefRefPtr<CefRequest> req = CefRequest::Create();
  req->SetURL(url.UTF8String);
  req->SetMethod("GET");
  req->SetFlags(UR_FLAG_ALLOW_STORED_CREDENTIALS | UR_FLAG_SKIP_CACHE);
  req->SetFirstPartyForCookies(url.UTF8String);  // a top-level visit, so the site's own (SameSite) cookies go along
  CefRequest::HeaderMap headers;
  headers.insert(std::make_pair("Accept", "text/html,application/xhtml+xml"));
  req->SetHeaderMap(headers);
  CefURLRequest::Create(req, new PageFetch(done), ctx);
}
// "github-mine": GitHub's search pages for your open pull requests, then the ones waiting for your review.
- (void)fetchMyPullRequestsForFolder:(ArcItem*)f
                                done:(void (^)(NSArray<LiveFolderEntry*>* entries, BOOL signedIn, NSString* error))done {
  ArcSpace* space = [self spaceOwningItem:f] ?: _space;
  NSArray<NSString*>* urls = LiveFolderGitHubMineURLs();
  __weak MainWindowController* weakSelf = self;
  [self fetchPage:urls[0] withCookiesOfSpace:space done:^(NSString* html, NSString* error) {
    BOOL signedIn = NO;
    NSArray<LiveFolderEntry*>* mine = LiveFolderParseGitHubHTML(html, kLiveFolderMaxItems, NO, &signedIn);
    if (!mine) { done(nil, NO, error ?: @"Couldn't read GitHub's page"); return; }
    if (!signedIn || !weakSelf) { done(@[], signedIn, nil); return; }
    [weakSelf fetchPage:urls[1] withCookiesOfSpace:space done:^(NSString* html2, NSString* error2) {
      BOOL signedIn2 = NO;
      NSArray<LiveFolderEntry*>* review = LiveFolderParseGitHubHTML(html2, kLiveFolderMaxItems, YES, &signedIn2) ?: @[];
      NSMutableArray<LiveFolderEntry*>* all = [mine mutableCopy];
      NSMutableSet* seen = [NSMutableSet set];
      for (LiveFolderEntry* e in mine) [seen addObject:e.url];
      for (LiveFolderEntry* e in review)
        if (![seen containsObject:e.url] && all.count < kLiveFolderMaxItems) { [seen addObject:e.url]; [all addObject:e]; }
      done(all, YES, nil);
    }];
  }];
}
// Tests: "dot" on an unread Live Folder tab, the unread count on a Live Folder's row, else "".
- (NSString*)liveBadgeForItem:(ArcItem*)item {
  NSInteger row = [_outline rowForItem:item];
  NSTableCellView* cell = row >= 0 ? [_outline viewAtColumn:0 row:row makeIfNecessary:YES] : nil;
  NSImageView* dot = [cell viewWithTag:79];
  NSTextField* count = [cell viewWithTag:80];
  if (dot && !dot.hidden) return @"dot";
  if (count && !count.hidden) return count.stringValue;
  return @"";
}
- (NSUInteger)liveUnreadCountOf:(ArcItem*)folder {
  NSUInteger n = 0;
  for (ArcItem* c in folder.children) n += c.liveUnread ? 1 : 0;
  return n;
}
// Tests: write a cookie into the current Space's profile and flush it to disk; read cookie names for a URL.
- (void)setTestCookie:(NSString*)name value:(NSString*)value url:(NSString*)url session:(BOOL)session done:(void (^)(BOOL))done {
  CefRefPtr<CefRequestContext> ctx = [self contextForSpace:_space];
  auto mgr = ctx ? ctx->GetCookieManager(nullptr) : nullptr;
  if (!mgr) { if (done) done(NO); return; }
  CefCookie c;
  CefString(&c.name) = name.UTF8String;
  CefString(&c.value) = value.UTF8String;
  CefString(&c.path) = "/";
  c.secure = true;
  c.has_expires = !session;
  if (!session) {
    CefTime t;
    t.SetDoubleT([NSDate dateWithTimeIntervalSinceNow:86400 * 30].timeIntervalSince1970);
    cef_time_to_basetime(&t, &c.expires);
  }
  void (^cb)(BOOL) = [done copy];
  class SetCB : public CefSetCookieCallback {
   public:
    explicit SetCB(CefRefPtr<CefCookieManager> m, void (^b)(BOOL)) : m_(m), b_(b) {}
    void OnComplete(bool ok) override {
      m_->FlushStore(nullptr);
      void (^b)(BOOL) = b_;
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (b) b(ok); });
    }
   private:
    CefRefPtr<CefCookieManager> m_;
    void (^b_)(BOOL);
    IMPLEMENT_REFCOUNTING(SetCB);
  };
  if (!mgr->SetCookie(url.UTF8String, c, new SetCB(mgr, cb)) && cb) cb(NO);
}
// Tests: every cookie (HttpOnly included) the current Space would send to `url`, with its fields.
- (void)testSetCookie:(NSString*)name forURL:(NSString*)url inSpace:(ArcSpace*)space done:(void (^)(BOOL))done {
  CefRefPtr<CefRequestContext> ctx = [self contextForSpace:space];
  auto mgr = ctx ? ctx->GetCookieManager(nullptr) : nullptr;
  if (!mgr) return done(NO);
  CefCookie c;
  CefString(&c.name) = name.UTF8String;
  CefString(&c.value) = "1";
  CefString(&c.domain) = [NSURL URLWithString:url].host.UTF8String;
  CefString(&c.path) = "/";
  class SetDone : public CefSetCookieCallback {
   public:
    explicit SetDone(void (^b)(BOOL)) : b_([b copy]) {}
    void OnComplete(bool ok) override {
      void (^b)(BOOL) = b_;
      dispatch_async(dispatch_get_main_queue(), ^{ b(ok); });
    }
    void (^b_)(BOOL);
    IMPLEMENT_REFCOUNTING(SetDone);
  };
  if (!mgr->SetCookie(url.UTF8String, c, new SetDone(done))) done(NO);
}
- (void)testCookieNamesForURL:(NSString*)url inSpace:(ArcSpace*)space done:(void (^)(NSArray<NSString*>*))done {
  CefRefPtr<CefRequestContext> ctx = [self contextForSpace:space];
  auto mgr = ctx ? ctx->GetCookieManager(nullptr) : nullptr;
  if (!mgr) return done(@[]);
  class NamesVisitor : public CefCookieVisitor {
   public:
    explicit NamesVisitor(void (^b)(NSArray*)) : b_([b copy]), out_([NSMutableArray array]) {}
    ~NamesVisitor() override {
      void (^b)(NSArray*) = b_;
      NSArray* out = out_;
      dispatch_async(dispatch_get_main_queue(), ^{ b(out); });
    }
    bool Visit(const CefCookie& c, int, int, bool&) override {
      [out_ addObject:[NSString stringWithUTF8String:CefString(&c.name).ToString().c_str()]];
      return true;
    }
    void (^b_)(NSArray*);
    NSMutableArray* out_;
    IMPLEMENT_REFCOUNTING(NamesVisitor);
  };
  if (!mgr->VisitUrlCookies(url.UTF8String, true, new NamesVisitor(done))) done(@[]);
}
- (void)testCookieDetailsForURL:(NSString*)url done:(void (^)(NSArray<NSDictionary*>*))done {
  CefRefPtr<CefRequestContext> ctx = [self contextForSpace:_space];
  auto mgr = ctx ? ctx->GetCookieManager(nullptr) : nullptr;
  if (!mgr) { done(@[]); return; }
  class DetailVisitor : public CefCookieVisitor {
   public:
    explicit DetailVisitor(void (^b)(NSArray*)) : b_(b), out_([NSMutableArray array]) {}
    ~DetailVisitor() override {
      NSArray* n = [out_ copy];
      void (^b)(NSArray*) = b_;
      dispatch_async(dispatch_get_main_queue(), ^{ b(n); });
    }
    bool Visit(const CefCookie& c, int, int, bool&) override {
      auto str = [](const cef_string_t& v) { return [NSString stringWithUTF8String:CefString(&v).ToString().c_str()]; };
      [out_ addObject:@{@"name" : str(c.name), @"value" : str(c.value), @"domain" : str(c.domain), @"path" : str(c.path),
                        @"secure" : @(c.secure != 0), @"httponly" : @(c.httponly != 0), @"samesite" : @((int)c.same_site),
                        @"hasExpires" : @(c.has_expires != 0), @"expires" : @(c.expires.val)}];
      return true;
    }
   private:
    void (^b_)(NSArray*);
    NSMutableArray* out_;
    IMPLEMENT_REFCOUNTING(DetailVisitor);
  };
  if (!mgr->VisitUrlCookies(url.UTF8String, true, new DetailVisitor([done copy]))) done(@[]);
}

// Tests: removes every cookie the current Space holds for `url`, then calls back.
- (void)testDeleteCookiesForURL:(NSString*)url done:(void (^)(void))done {
  CefRefPtr<CefRequestContext> ctx = [self contextForSpace:_space];
  auto mgr = ctx ? ctx->GetCookieManager(nullptr) : nullptr;
  if (!mgr) { done(); return; }
  class Deleted : public CefDeleteCookiesCallback {
   public:
    explicit Deleted(void (^b)(void)) : b_(b) {}
    void OnComplete(int) override {
      void (^b)(void) = b_;
      dispatch_async(dispatch_get_main_queue(), ^{ b(); });
    }
   private:
    void (^b_)(void);
    IMPLEMENT_REFCOUNTING(Deleted);
  };
  if (!mgr->DeleteCookies(url.UTF8String, "", new Deleted([done copy]))) done();
}

- (void)testCookieNamesForURL:(NSString*)url done:(void (^)(NSArray<NSString*>*))done {
  CefRefPtr<CefRequestContext> ctx = [self contextForSpace:_space];
  auto mgr = ctx ? ctx->GetCookieManager(nullptr) : nullptr;
  if (!mgr) { done(@[]); return; }
  class NameVisitor : public CefCookieVisitor {
   public:
    explicit NameVisitor(void (^b)(NSArray*)) : b_(b), names_([NSMutableArray array]) {}
    ~NameVisitor() override {
      NSArray* n = [names_ copy];
      void (^b)(NSArray*) = b_;
      dispatch_async(dispatch_get_main_queue(), ^{ b(n); });
    }
    bool Visit(const CefCookie& c, int, int, bool&) override {
      [names_ addObject:[NSString stringWithUTF8String:CefString(&c.name).ToString().c_str()]];
      return true;
    }
   private:
    void (^b_)(NSArray*);
    NSMutableArray* names_;
    IMPLEMENT_REFCOUNTING(NameVisitor);
  };
  if (!mgr->VisitUrlCookies(url.UTF8String, false, new NameVisitor([done copy]))) done(@[]);
}

// Renders the sidebar (theme backdrop included) to a PNG, for comparing with Arc screenshots.
- (BOOL)writeSidebarSnapshot:(NSString*)path {
  NSView* root = self.window.contentView;
  NSRect r = NSMakeRect(0, 0, _sidebarWidth, root.bounds.size.height);
  NSBitmapImageRep* rep = [root bitmapImageRepForCachingDisplayInRect:r];
  [root cacheDisplayInRect:r toBitmapImageRep:rep];
  NSData* png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
  return [png writeToFile:path atomically:YES];
}

// Removes an item (and its tabs) from the current Space without archiving (tests and Live Folder cleanup).
- (void)deleteSidebarItem:(ArcItem*)item {
  if (!item || item.isSection) return;
  for (ArcItem* t in [self tabsIn:@[ item ]]) {
    if (t == _shown) _shown = nil;
    [self unloadItem:t];
  }
  for (ArcItem* section in [self sectionsOfSpace:_space])
    if (RemoveItem(section, item)) break;
  [_outline reloadData];
  for (ArcItem* section in [self sectionsOfSpace:_space]) [_outline expandItem:section];
  [self scheduleSave];
}
// Closing a Live Folder tab removes it and keeps it from coming back on the next refresh.
- (BOOL)dismissLiveFolderTab:(ArcItem*)item {
  ArcItem* parent = [self parentOfItem:item];
  if (!parent.liveKind) return NO;
  NSString* key = item.pinnedURL ?: item.url;
  if (key && ![parent.liveDismissed containsObject:key]) [parent.liveDismissed addObject:key];
  [self unloadItem:item];
  [parent.children removeObject:item];
  if (item == _shown) _shown = nil;
  [_outline reloadItem:parent reloadChildren:YES];
  [self scheduleSave];
  return YES;
}

- (ArcItem*)createFolderNamed:(NSString*)name {
  if (!_space) return nil;
  ArcItem* folder = [ArcItem new];
  folder.itemID = NSUUID.UUID.UUIDString;
  folder.title = name.length ? name : @"New Folder";
  folder.isFolder = YES;
  folder.children = [NSMutableArray array];
  [_space.pinned.children insertObject:folder atIndex:0];
  [_outline reloadItem:_space.pinned reloadChildren:YES];
  [_outline expandItem:folder];
  [self scheduleSave];
  return folder;
}

- (IBAction)newFolder:(id)sender {
  ArcItem* folder = [self createFolderNamed:@"New Folder"];
  NSInteger row = [_outline rowForItem:folder];
  if (row >= 0) [_outline editColumn:0 row:row withEvent:nil select:YES];
}

// Arc's Cmd+D: Today tab -> bottom of Pinned; pinned tab (or one in a pinned folder) -> top of Today.
- (IBAction)togglePin:(id)sender {
  ArcItem* item = _splitGroup ?: _shown;  // pinning a split pins the whole split
  if (!item) return;
  ArcItem* section = [self sectionContaining:item];
  if (section == _space.unpinned) {
    [self moveItem:item toParent:_space.pinned index:_space.pinned.children.count];
    [self markPinnedURLs:item];  // also tidies the title (#18; with Max's on-device model when it's on, #58)
  } else if (section == _space.pinned) {
    [self moveItem:item toParent:_space.unpinned index:0];
    [self clearPinnedURLs:item];
  }
}

// Arc's "Move to Top Apps" / "Remove from Top Apps" (#13), named Favorites in NotArc as in Arc's newer builds. A tab
// moved into Favorites keeps its address as the Favorite's home (like pinning); taking it out puts it at the top of
// Today. Folders and splits can't be Favorites (the grid holds single tabs), the same rule as dragging onto the grid.
- (BOOL)moveItemToFavorites:(ArcItem*)item {
  if (!item || !_space.favorites || !item.url.length || item.isFolder || item.isSplit) return NO;
  if ([self sectionContaining:item] == _space.favorites) return NO;
  if ([self parentOfItem:item].isSplit) [self detachFromSplit:item keep:YES];
  if (![self moveItem:item toParent:_space.favorites index:(NSInteger)_space.favorites.children.count]) return NO;
  [self markPinnedURLs:item];
  [self updateFavoritesGrid];
  return YES;
}
- (BOOL)removeItemFromFavorites:(ArcItem*)item pinned:(BOOL)pinned {
  if (!item || [self sectionContaining:item] != _space.favorites) return NO;
  ArcItem* target = pinned ? _space.pinned : _space.unpinned;
  if (![self moveItem:item toParent:target index:pinned ? (NSInteger)target.children.count : 0]) return NO;
  if (!pinned) [self clearPinnedURLs:item];
  [self updateFavoritesGrid];
  return YES;
}
- (IBAction)toggleFavorite:(id)sender {
  ArcItem* item = _shown;
  if ([self sectionContaining:item] == _space.favorites) [self removeItemFromFavorites:item pinned:NO];
  else [self moveItemToFavorites:item];
}
- (void)menuMoveToFavorites:(NSMenuItem*)sender { [self moveItemToFavorites:sender.representedObject]; }
- (void)menuRemoveFromFavorites:(NSMenuItem*)sender { [self removeItemFromFavorites:sender.representedObject pinned:NO]; }
- (void)menuFavoriteToPinned:(NSMenuItem*)sender { [self removeItemFromFavorites:sender.representedObject pinned:YES]; }

- (void)markPinnedURLs:(ArcItem*)item {
  if (item.url.length) item.pinnedURL = [self itemCurrentURL:item];
  if (item.url.length && !item.renamed && SettingBool(kSettingTidyTitles)) [self tidyTitleOfItem:item announce:YES];
  for (ArcItem* c in item.children) [self markPinnedURLs:c];
}

// Tidy tab titles (#18): pinning renames a tab to the short name TidyTabTitle finds; the toast and the tab menu's
// "Use Page Title" undo it. With Max's on-device model on (#58) the model names the tab instead (a moment later) and
// TidyTabTitle is the fallback when it gives nothing usable. Returns YES if the name changed (or the model was asked).
- (BOOL)tidyTitleOfItem:(ArcItem*)item announce:(BOOL)announce {
  if (MaxTidyTitlesUseModel()) {
    [self tidyTitleOfItem:item announce:announce done:nil];
    return YES;
  }
  return [self applyTidyTitle:[self ruleTidyTitleOfItem:item] toItem:item announce:announce];
}
- (NSString*)ruleTidyTitleOfItem:(ArcItem*)item {
  return TidyTabTitle(item.displayTitle, [NSURL URLWithString:[self itemCurrentURL:item] ?: item.url ?: @""].host);
}
- (BOOL)applyTidyTitle:(NSString*)tidy toItem:(ArcItem*)item announce:(BOOL)announce {
  NSString* current = item.displayTitle;
  if (!item || !tidy.length || [tidy isEqualToString:current]) return NO;
  NSString* oldTitle = item.title;
  BOOL oldRenamed = item.renamed;
  item.title = tidy;
  item.renamed = YES;
  [_outline reloadItem:item];
  [self scheduleSave];
  _lastTidied = item;
  __weak MainWindowController* weakSelf = self;
  [[self sidebarUndoManager] registerUndoWithTarget:self handler:^(id target) {
    item.title = oldTitle;
    item.renamed = oldRenamed;
    [weakSelf reloadSidebar];
    [weakSelf scheduleSave];
  }];
  [[self sidebarUndoManager] setActionName:@"Tidy Tab Title"];
  if (announce && !self.selfTestProfiles)
    [self showToast:[NSString stringWithFormat:@"Renamed to \u201C%@\u201D", tidy] action:@"Undo" selector:@selector(undoLastTidy:)];
  return YES;
}
- (void)undoLastTidy:(id)sender { [self usePageTitleOfItem:_lastTidied]; }
- (void)usePageTitleOfItem:(ArcItem*)item {
  if (!item.renamed) return;
  item.renamed = NO;
  item.title = nil;
  [_outline reloadItem:item];
  [self scheduleSave];
}
- (void)menuTidyTitle:(NSMenuItem*)sender { [self tidyTitleOfItem:sender.representedObject announce:NO]; }
- (void)menuUsePageTitle:(NSMenuItem*)sender { [self usePageTitleOfItem:sender.representedObject]; }
- (void)clearPinnedURLs:(ArcItem*)item {
  item.pinnedURL = nil;
  for (ArcItem* c in item.children) [self clearPinnedURLs:c];
}

- (BOOL)isPinnedItem:(ArcItem*)item {
  ArcItem* section = [self sectionContaining:item];
  return section && section != _space.unpinned;
}

- (void)resetPinnedItem:(ArcItem*)item {
  if (!item.pinnedURL.length) return;
  item.url = item.pinnedURL;
  item.liveTitle = nil;
  auto it = _browsers.find(item.browserId);
  if (it != _browsers.end()) it->second->GetMainFrame()->LoadURL(item.pinnedURL.UTF8String);
  [_outline reloadItem:item];
  [self scheduleSave];
}

- (void)replacePinnedURLWithCurrent:(ArcItem*)item {
  if (![self isPinnedItem:item] || !item.url.length) return;
  item.pinnedURL = [self itemCurrentURL:item];
  [_outline reloadItem:item];  // the navigated-away slash goes
  [self scheduleSave];
}

- (NSUInteger)resetPinnedTabsInSpace {
  NSUInteger n = 0;
  for (ArcItem* t in _space.allTabs) {
    if (![self isPinnedItem:t] || !t.pinnedURL.length) continue;
    if ([[self itemCurrentURL:t] isEqualToString:t.pinnedURL] && [t.url isEqualToString:t.pinnedURL]) continue;
    if (t == _shown) {
      [self resetPinnedItem:t];
    } else {
      [self unloadItem:t];
      t.url = t.pinnedURL;
      t.liveTitle = nil;
    }
    ++n;
  }
  [_outline reloadData];
  for (ArcItem* section in [self sectionsOfSpace:_space]) [_outline expandItem:section];
  if (_shown) [self selectSidebarRowFor:_shown];
  [self scheduleSave];
  return n;
}

- (IBAction)resetPinnedTab:(id)sender { if (_shown) [self resetPinnedItem:_shown]; }
- (IBAction)replacePinnedURL:(id)sender { if (_shown) [self replacePinnedURLWithCurrent:_shown]; }
- (IBAction)resetAllPinnedTabs:(id)sender { [self resetPinnedTabsInSpace]; }

- (BOOL)validateMenuItem:(NSMenuItem*)mi {
  BOOL maxHandled = NO;
  BOOL maxOK = [self maxValidateMenuItem:mi handled:&maxHandled];  // Arc Max items (#58, #59)
  if (maxHandled) return maxOK;
  // chrome:// and chrome-extension:// pages only open in Chrome-style pages.
  if (mi.action == @selector(manageExtensions:) || mi.action == @selector(openExtensionPopup:) ||
      mi.action == @selector(openExtensionOptions:) || mi.action == @selector(manageChromeExtension:))
    return ChromePagesEnabled();
  if (mi.action == @selector(translatePage:)) {
    NSString* url = [self currentURL];
    BOOL translated = url && OriginalURLForTranslated(url);
    mi.title = translated ? @"Show Original" : @"Translate Page";
    return translated || (url && TranslateURLFor(url, @"en"));
  }
  if (mi.action == @selector(toggleDeveloperMode:)) {
    NSString* url = [self currentURL];
    mi.state = DeveloperModeOnForURL(url) ? NSControlStateValueOn : NSControlStateValueOff;  // Arc: "Toggle Developer Mode"
    NSURL* u = url.length ? [NSURL URLWithString:url] : nil;
    return u.host.length && ([u.scheme isEqualToString:@"http"] || [u.scheme isEqualToString:@"https"]);
  }
  if (mi.action == @selector(toggleToolbar:)) mi.state = SettingBool(kSettingShowToolbar) ? NSControlStateValueOn : NSControlStateValueOff;
  if (mi.action == @selector(toggleSpaceHeader:))
    mi.title = SettingBool(kSettingShowSpaceHeader) ? @"Hide Space Header" : @"Show Space Header";
  if (mi.action == @selector(resetPinnedTab:) || mi.action == @selector(replacePinnedURL:))
    return _shown && [self isPinnedItem:_shown] && _shown.pinnedURL.length;
  if (mi.action == @selector(exportNoteAsMarkdown:) || mi.action == @selector(copyNoteAsMarkdown:))
    return [self noteForExport] != nil;
  if (mi.action == @selector(newNoteInSplitView:)) return _space != nil && _splitItems.count < 4;
  if (mi.action == @selector(exit:)) return [self exitContext] != nil;
  if (mi.action == @selector(clearArchive:)) return [self archive].count > 0;
  if (mi.action == @selector(stopLoadingPage:)) return [self isLoading];
  if (mi.action == @selector(viewPageSource:) || mi.action == @selector(clearCacheAndRefresh:))
    return [[self currentURL] hasPrefix:@"http"];
  if (mi.action == @selector(revealCurrentTabInSidebar:)) return _shown != nil;
  if (mi.action == @selector(savePageAs:)) return [self canRunChromeCommand:"IDC_SAVE_PAGE"];
  if (mi.action == @selector(separatePageFromSplit:) || mi.action == @selector(closeSplitPane:) ||
      mi.action == @selector(toggleMaximizePane:))
    return [_splitItems containsObject:_shown];  // only in a split, as in Arc
  if (mi.action == @selector(sharePage:) || mi.action == @selector(copyCurrentURLAsQuote:)) return [self currentURL].length > 0;
  if (mi.action == @selector(useSelectionToFind:)) return _shown.browserId != 0;
  if (mi.action == @selector(openTaskManager:)) return [self canRunChromeCommand:"IDC_TASK_MANAGER"];
  if (mi.action == @selector(castPage:)) return [self canRunChromeCommand:"IDC_ROUTE_MEDIA"];
  if (mi.action == @selector(toggleJavaScriptFromAppleEvents:))
    return [self canRunChromeCommand:"IDC_TOGGLE_JAVASCRIPT_APPLE_EVENTS"];
  if (mi.action == @selector(inspectElements:) || mi.action == @selector(showJavaScriptConsole:) ||
      mi.action == @selector(jumpToSelection:))
    return [self currentBrowser] != nullptr;
  if (mi.action == @selector(pasteAsPlainText:)) return [self currentBrowser] != nullptr;
  if (mi.action == @selector(fillPassword:)) return _shown.browserId != 0 && [_shown.url hasPrefix:@"http"];
  if (mi.action == @selector(captureAreaToEasel:) || mi.action == @selector(captureFullPageToEasel:) ||
      mi.action == @selector(liveClipToEasel:))
    return [self canCaptureShownPage];
  if (mi.action == @selector(refreshLiveClipsFromMenu:)) return _easelItem && _easelView.liveClips.count > 0;
  return YES;
}

- (ArcItem*)tabWithURLPrefix:(NSString*)prefix {
  for (ArcItem* t in _space.allTabs)
    if ([t.url hasPrefix:prefix]) return t;
  return nil;
}

// Folder renames from the sidebar (double-click / New Folder).
- (void)controlTextDidChange:(NSNotification*)note {
  if (note.object == _findField) [self findText:_findField.stringValue forward:YES];
  if (note.object == _commandField) {
    NSString* now = _commandField.stringValue;
    BOOL grew = now.length > _commandTyped.length;  // typing, not Backspace (which only takes the completion away)
    _commandTyped = now;
    [self refreshSuggestions];
    if (grew) [self inlineCompleteCommandField];
  }
  if (note.object == _newSpaceFields[@"name"]) [self updateNewSpaceCreateButton];
}

// Arc's inline autocomplete: while the typed text is the start of an open tab's or a visited page's address (its
// host, without https:// or www.), the rest of that host is filled in after the caret, selected, so Return goes
// there and typing on replaces it. Only while the caret is at the end and nothing past the host has been typed.
- (void)inlineCompleteCommandField {
  NSText* ed = _commandField.currentEditor;
  NSString* typed = _commandField.stringValue;
  if (!ed || _siteSearch || typed.length < 2 || ed.selectedRange.location != typed.length ||
      [typed rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@" /:"]].location != NSNotFound)
    return;
  NSString* q = typed.lowercaseString;
  NSString* best = nil;
  for (NSDictionary* s in _suggestionList.items) {
    NSString* kind = s[@"kind"];
    if (![kind isEqualToString:@"tab"] && ![kind isEqualToString:@"history"] && ![kind isEqualToString:@"site"]) continue;
    NSString* url = [kind isEqualToString:@"tab"] ? ((ArcItem*)s[@"item"]).url : s[@"url"];
    NSString* host = [NSURL URLWithString:url ?: @""].host.lowercaseString;
    if ([host hasPrefix:@"www."] && ![q hasPrefix:@"www."]) host = [host substringFromIndex:4];
    if (host.length > q.length && [host hasPrefix:q]) {
      best = host;
      break;
    }
  }
  if (!best) return;
  _commandField.stringValue = [typed stringByAppendingString:[best substringFromIndex:typed.length]];
  ed.selectedRange = NSMakeRange(typed.length, best.length - typed.length);
}

- (NSView*)makeCommandInfoFooter {
  NSView* foot = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 640, kCommandInfoFooterHeight)];
  foot.identifier = @"commandInfoFooter";
  foot.wantsLayer = YES;
  foot.layer.shadowColor = [NSColor colorWithWhite:0 alpha:1].CGColor;
  foot.layer.shadowOpacity = 0.06;
  foot.layer.shadowRadius = 8;
  foot.layer.shadowOffset = CGSizeMake(0, 2);
  NSImageView* icon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"info.circle" accessibilityDescription:nil]];
  icon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:12 weight:NSFontWeightRegular];
  icon.contentTintColor = NSColor.secondaryLabelColor;
  icon.frame = NSMakeRect(15, 22, 16, 16);
  [foot addSubview:icon];
  NSTextField* title = [NSTextField labelWithString:@"We talk to your search engine to help us suggest results."];
  title.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
  title.frame = NSMakeRect(45, 30, 440, 16);
  [foot addSubview:title];
  NSMutableAttributedString* more = [[NSMutableAttributedString alloc]
      initWithString:@"Learn more about your data on NotArc here."
          attributes:@{NSFontAttributeName : [NSFont systemFontOfSize:12], NSForegroundColorAttributeName : NSColor.secondaryLabelColor}];
  [more addAttributes:@{NSLinkAttributeName : [NSURL URLWithString:@"https://github.com/Donnadieu/notarc#readme"],
                        NSUnderlineStyleAttributeName : @(NSUnderlineStyleSingle)}
                range:[more.string rangeOfString:@"here"]];
  NSTextField* sub = [NSTextField labelWithAttributedString:more];
  sub.allowsEditingTextAttributes = YES;
  sub.selectable = YES;
  sub.frame = NSMakeRect(45, 12, 440, 16);
  [foot addSubview:sub];
  NSButton* dismiss = [NSButton buttonWithTitle:@"Dismiss" target:self action:@selector(toggleCommandInfo:)];
  NSButton* settings = [NSButton buttonWithTitle:@"Search Settings…" target:self action:@selector(openSearchSettings:)];
  for (NSButton* b in @[ dismiss, settings ]) {
    b.controlSize = NSControlSizeLarge;
    [b sizeToFit];
    b.autoresizingMask = NSViewMinXMargin;
    [foot addSubview:b];
  }
  dismiss.frame = NSMakeRect(640 - 10 - NSWidth(dismiss.frame), round((kCommandInfoFooterHeight - NSHeight(dismiss.frame)) / 2),
                             NSWidth(dismiss.frame), NSHeight(dismiss.frame));
  settings.frame = NSMakeRect(NSMinX(dismiss.frame) - 8 - NSWidth(settings.frame), NSMinY(dismiss.frame), NSWidth(settings.frame),
                              NSHeight(settings.frame));
  return foot;
}

- (void)toggleCommandInfo:(id)sender {
  _commandInfoFooter.hidden = !_commandInfoFooter.hidden;
  [self refreshSuggestions];
  [_commandBar makeFirstResponder:_commandField];
}

- (void)openSearchSettings:(id)sender {
  [self hideCommandBar];
  [[SettingsWindowController shared] selectPane:@"general"];
  [[SettingsWindowController shared] showWindow:nil];
}

- (void)controlTextDidEndEditing:(NSNotification*)note {
  NSTextField* field = note.object;
  if (field == _address) {  // Return, Esc or a click away: back to the site
    [self endToolbarAddressEdit];
    return;
  }
  if (field == _commandField || field == _findField) return;
  NSInteger row = [_outline rowForView:field];
  ArcItem* item = row >= 0 ? [_outline itemAtRow:row] : nil;
  if (!item || item.isSection) return;
  field.editable = item.isFolder;  // a tab's name is edited only on a double-click or Rename
  if (!field.stringValue.length || [field.stringValue isEqualToString:item.displayTitle]) {
    [_outline reloadItem:item];
    return;
  }
  if (item.isFolder) {
    item.title = field.stringValue;
    [self scheduleSave];
  } else {
    [self renameItem:item to:field.stringValue];
  }
}

#pragma mark Drag and drop

- (id<NSPasteboardWriting>)outlineView:(NSOutlineView*)ov pasteboardWriterForItem:(id)item {
  ArcItem* a = item;
  if (a.isSection || !a.itemID) return nil;
  NSPasteboardItem* pb = [NSPasteboardItem new];
  [pb setString:a.itemID forType:kSidebarItemPasteboardType];
  return pb;
}

// V21: the dragged row lifts off the list: its own pill, a little larger, with a soft shadow under it.
- (NSImage*)liftedDragImageForRow:(NSInteger)row { return [self liftedDragImageForRow:row badge:0]; }
// Arc (arc-parity 6, shots/arc/6/multi-drag2-*): several rows lift as a stack, the first with a red count badge at
// the top-left of its icon.
- (NSImage*)liftedDragImageForTestRow:(NSInteger)row badge:(NSUInteger)count {
  return [self liftedDragImageForRow:row badge:count];
}
- (NSImage*)liftedDragImageForRow:(NSInteger)row badge:(NSUInteger)count {
  NSView* rv = [_outline rowViewAtRow:row makeIfNecessary:YES];
  if (!rv || NSIsEmptyRect(rv.bounds)) return nil;
  NSBitmapImageRep* rep = [rv bitmapImageRepForCachingDisplayInRect:rv.bounds];
  if (!rep) return nil;
  [rv cacheDisplayInRect:rv.bounds toBitmapImageRep:rep];
  NSImage* rowImage = [[NSImage alloc] initWithSize:rv.bounds.size];
  [rowImage addRepresentation:rep];
  const CGFloat pad = 12, scale = 1.04;
  NSSize sz = NSMakeSize(ceil(rv.bounds.size.width * scale) + 2 * pad, ceil(rv.bounds.size.height * scale) + 2 * pad);
  BOOL dark = IsDark(_outline);
  return [NSImage imageWithSize:sz flipped:NO drawingHandler:^BOOL(NSRect r) {
    NSRect pill = NSMakeRect(pad, pad, sz.width - 2 * pad, sz.height - 2 * pad);
    NSBezierPath* p = [NSBezierPath bezierPathWithRoundedRect:pill xRadius:kRowRadius yRadius:kRowRadius];
    [NSGraphicsContext saveGraphicsState];
    NSShadow* sh = [NSShadow new];
    sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.35];
    sh.shadowBlurRadius = 10;
    sh.shadowOffset = NSMakeSize(0, -4);
    [sh set];
    [(dark ? [NSColor colorWithSRGBRed:0.2 green:0.2 blue:0.26 alpha:0.96] : [NSColor colorWithWhite:1 alpha:0.97]) setFill];
    [p fill];
    [NSGraphicsContext restoreGraphicsState];
    [NSGraphicsContext saveGraphicsState];
    [p addClip];
    [rowImage drawInRect:pill];
    [NSGraphicsContext restoreGraphicsState];
    if (count > 1) {
      NSString* label = [NSString stringWithFormat:@"%lu", (unsigned long)count];
      NSDictionary* attrs = @{
        NSFontAttributeName : [NSFont systemFontOfSize:10 weight:NSFontWeightBold],
        NSForegroundColorAttributeName : NSColor.whiteColor
      };
      NSSize ts = [label sizeWithAttributes:attrs];
      CGFloat d = 15, bw = MAX(d, ts.width + 8);
      // The icon's top-left corner: 10 pt in, centered in the row's height (16 pt icon).
      NSPoint c = NSMakePoint(pad + 10 * scale, pad + (sz.height - 2 * pad) / 2 + 8 * scale);
      NSRect b = NSMakeRect(c.x - bw / 2, c.y - d / 2, bw, d);
      [[NSColor colorWithSRGBRed:0.98 green:0.23 blue:0.25 alpha:1] setFill];
      [[NSBezierPath bezierPathWithRoundedRect:b xRadius:d / 2 yRadius:d / 2] fill];
      [label drawAtPoint:NSMakePoint(NSMidX(b) - ts.width / 2, NSMidY(b) - ts.height / 2) withAttributes:attrs];
    }
    return YES;
  }];
}
- (void)outlineView:(NSOutlineView*)ov draggingSession:(NSDraggingSession*)session willBeginAtPoint:(NSPoint)screenPoint
           forItems:(NSArray*)draggedItems {
  session.animatesToStartingPositionsOnCancelOrFail = YES;
  if (draggedItems.count > 1) session.draggingFormation = NSDraggingFormationStack;  // Arc: a stack with a count
  [session enumerateDraggingItemsWithOptions:0 forView:ov classes:@[ NSPasteboardItem.class ] searchOptions:@{}
                                  usingBlock:^(NSDraggingItem* d, NSInteger idx, BOOL* stop) {
    NSInteger row = idx < (NSInteger)draggedItems.count ? [ov rowForItem:draggedItems[(NSUInteger)idx]] : -1;
    NSImage* img = row >= 0 ? [self liftedDragImageForRow:row badge:idx == 0 ? draggedItems.count : 0] : nil;
    if (!img) return;
    NSRect rr = [ov rectOfRow:row];
    NSRect f = NSMakeRect(NSMinX(rr) - (img.size.width - NSWidth(rr)) / 2, NSMinY(rr) - (img.size.height - NSHeight(rr)) / 2,
                          img.size.width, img.size.height);
    [d setDraggingFrame:f contents:img];
  }];
  _liftedDrags++;
  _outlineDragItems = [draggedItems copy];
}

// Arc (arc-parity 6, shots/arc/6/tab-out-of-window-*, arcvm/sec6c.json): a tab dropped outside every window opens a
// new window (the same size, cascaded) showing it, as File > Move to New Window does; the old window moves on.
- (void)outlineView:(NSOutlineView*)ov draggingSession:(NSDraggingSession*)session endedAtPoint:(NSPoint)screenPoint
          operation:(NSDragOperation)operation {
  NSArray* items = _outlineDragItems;
  _outlineDragItems = nil;
  if (operation != NSDragOperationNone || items.count != 1) return;
  [self tabDragEndedOutside:items.firstObject atScreenPoint:screenPoint];
}
- (MainWindowController*)tabDragEndedOutside:(ArcItem*)item atScreenPoint:(NSPoint)p {
  if (!item.url.length || item.isFolder || item.isSplit) return nil;
  for (NSWindow* win in NSApp.windows)
    if (win.isVisible && NSPointInRect(p, win.frame)) return nil;  // over one of ours (or a panel): a cancel
  return [self openNewWindowShowing:item];
}
- (NSString*)dragLookDebugForTest {
  NSMutableString* s = [NSMutableString string];
  for (NSInteger r = 0; r < _outline.numberOfRows && r < 12; ++r) {
    ArcItem* it = [_outline itemAtRow:r];
    NSView* rv = [_outline rowViewAtRow:r makeIfNecessary:YES];
    NSImage* img = it.url.length ? [self liftedDragImageForRow:r] : nil;
    [s appendFormat:@"%ld:%d:%.0fx%.0f:%.0fx%.0f ", (long)r, it.url.length > 0, NSWidth(rv.bounds), NSHeight(rv.bounds), img.size.width,
                    img.size.height];
  }
  return s;
}
- (NSString*)dragLookForTest {  // V21
  NSInteger row = -1;
  for (NSInteger r = 0; r < _outline.numberOfRows; ++r) {
    ArcItem* it = [_outline itemAtRow:r];  // a settled tab row (not one still growing in, V65)
    NSView* rowView = it.url.length ? [_outline rowViewAtRow:r makeIfNecessary:YES] : nil;
    if (rowView && NSHeight(rowView.bounds) >= kRowHeight && ![(SidebarOutlineView*)_outline isGrowing:it]) {
      row = r;
      break;
    }
  }
  NSImage* img = row >= 0 ? [self liftedDragImageForRow:row] : nil;
  NSRect rr = row >= 0 ? [_outline rowViewAtRow:row makeIfNecessary:YES].bounds : NSZeroRect;
  BOOL lifted = img && img.size.width > NSWidth(rr) + 10 && img.size.height > NSHeight(rr) + 10;
  NSInteger folderRow = -1;
  for (NSInteger r = 0; r < _outline.numberOfRows; ++r)
    if (((ArcItem*)[_outline itemAtRow:r]).isFolder) { folderRow = r; break; }
  BOOL highlight = YES;
  if (folderRow >= 0) {
    SidebarRowView* rv = (SidebarRowView*)[_outline rowViewAtRow:folderRow makeIfNecessary:YES];
    BOOL was = rv.dropTarget;  // what the list's own drop feedback sets (feedback style None)
    rv.dropTarget = YES;
    highlight = [rv dropHighlightShown];
    rv.dropTarget = was;
  }
  // Arc's drop line, not a gap (arc-parity 6; SELFTEST-DRAGLINE checks the line itself).
  return [NSString stringWithFormat:@"dropLine=%d lifted=%d folderHighlight=%d pageSplit=%d",
                                    _outline.draggingDestinationFeedbackStyle == NSTableViewDraggingDestinationFeedbackStyleNone &&
                                        [_outline respondsToSelector:@selector(showDropLineAtY:from:to:)],
                                    lifted, highlight, [_content isKindOfClass:PageDropView.class]];
}

- (ArcItem*)itemWithID:(NSString*)itemID under:(ArcItem*)root {
  if ([root.itemID isEqualToString:itemID]) return root;
  for (ArcItem* child in root.children) {
    ArcItem* found = [self itemWithID:itemID under:child];
    if (found) return found;
  }
  return nil;
}

// A web link dragged in from a page (or another app), nil for a file: Arc adds a tab for a link and nothing for a file.
- (NSString*)sidebarDropLink:(id<NSDraggingInfo>)info {
  if ([self draggedItem:info]) return nil;
  NSURL* url = [info.draggingPasteboard readObjectsForClasses:@[ NSURL.class ] options:@{}].firstObject;
  if (!url || url.isFileURL || !url.scheme.length) return nil;
  return url.absoluteString;
}

// Every row being dragged, in list order (several when rows were Shift- or Cmd-selected); a row inside another dragged
// folder goes with its folder.
- (NSArray<ArcItem*>*)draggedItems:(id<NSDraggingInfo>)info {
  NSMutableArray<ArcItem*>* all = [NSMutableArray array];
  for (NSPasteboardItem* pi in info.draggingPasteboard.pasteboardItems) {
    NSString* itemID = [pi stringForType:kSidebarItemPasteboardType];
    if (!itemID) continue;
    ArcItem* found = nil;
    for (ArcSpace* sp in _spaces)  // the sidebar may have sprung to another Space mid-drag
      for (ArcItem* section in [self sectionsOfSpace:sp])
        if (!found) found = [self itemWithID:itemID under:section];
    if (found && ![all containsObject:found]) [all addObject:found];
  }
  NSMutableArray<ArcItem*>* top = [NSMutableArray array];
  for (ArcItem* it in all) {
    BOOL inside = NO;
    for (ArcItem* other in all)
      if (other != it && Contains(other, it)) inside = YES;
    if (!inside) [top addObject:it];
  }
  return top;
}

- (ArcItem*)draggedItem:(id<NSDraggingInfo>)info {
  NSString* itemID = [info.draggingPasteboard stringForType:kSidebarItemPasteboardType];
  if (!itemID) return nil;
  for (ArcItem* section in [self sectionsOfSpace:_space]) {
    ArcItem* found = [self itemWithID:itemID under:section];
    if (found) return found;
  }
  for (ArcSpace* sp in _spaces)  // dragged from another Space; the sidebar sprang here (Arc)
    for (ArcItem* section in [self sectionsOfSpace:sp])
      if (ArcItem* found = [self itemWithID:itemID under:section]) return found;
  return nil;
}

- (NSDragOperation)outlineView:(NSOutlineView*)ov
                  validateDrop:(id<NSDraggingInfo>)info
                  proposedItem:(id)item
            proposedChildIndex:(NSInteger)index {
  ArcItem* dragged = [self draggedItem:info];
  ArcItem* target = item;
  NSInteger at = index;
  SidebarOutlineView* sov = [ov isKindOfClass:SidebarOutlineView.class] ? (SidebarOutlineView*)ov : nil;
  NSString* link = dragged ? nil : [self sidebarDropLink:info];
  if ((!dragged && !link) || ![self resolveSidebarDrop:info outline:ov item:&target index:&at]) {
    [sov hideDropFeedback];
    return NSDragOperationNone;
  }
  if (target != item || at != index) [ov setDropItem:target dropChildIndex:at];
  if (link) {  // a link from a page: a new tab at the line
    if (target == _space.favorites) {
      [sov hideDropFeedback];
      return NSDragOperationNone;
    }
    [self showSidebarDropFeedback:sov parent:target index:at];
    return NSDragOperationCopy;
  }
  if (Contains(dragged, target)) {
    [sov hideDropFeedback];
    return NSDragOperationNone;
  }
  if ([self sectionContaining:dragged] == _space.favorites && ![gSidebarDragLook hasPrefix:@"row"])
    SetDragImage(info, ov, [self rowLookImageForItem:dragged], @"row");
  [self showSidebarDropFeedback:sov parent:target index:at];
  return NSDragOperationMove;
}

// A Favorite (not in the list) drawn as a lifted list row: its icon and title in the same pill as a dragged row.
- (NSImage*)rowLookImageForItem:(ArcItem*)item {
  const CGFloat pad = 12, scale = 1.04;
  CGFloat w = NSWidth(_outline.bounds) > 40 ? NSWidth(_outline.bounds) - 8 : 212;
  NSSize sz = NSMakeSize(ceil(w * scale) + 2 * pad, ceil(kRowHeight * scale) + 2 * pad);
  BOOL dark = IsDark(_outline);
  NSImage* icon = [self iconImageForItem:item];
  NSString* title = item.displayTitle ?: @"";
  return [NSImage imageWithSize:sz flipped:NO drawingHandler:^BOOL(NSRect r) {
    NSRect pill = NSMakeRect(pad, pad, sz.width - 2 * pad, sz.height - 2 * pad);
    NSBezierPath* p = [NSBezierPath bezierPathWithRoundedRect:pill xRadius:kRowRadius yRadius:kRowRadius];
    [NSGraphicsContext saveGraphicsState];
    NSShadow* sh = [NSShadow new];
    sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.35];
    sh.shadowBlurRadius = 10;
    sh.shadowOffset = NSMakeSize(0, -4);
    [sh set];
    [(dark ? [NSColor colorWithSRGBRed:0.2 green:0.2 blue:0.26 alpha:0.96] : [NSColor colorWithWhite:1 alpha:0.97]) setFill];
    [p fill];
    [NSGraphicsContext restoreGraphicsState];
    [icon drawInRect:NSMakeRect(NSMinX(pill) + 10 * scale, NSMidY(pill) - 8 * scale, 16 * scale, 16 * scale)];
    NSDictionary* attrs = @{
      NSFontAttributeName : [NSFont systemFontOfSize:13 * scale weight:NSFontWeightMedium],
      NSForegroundColorAttributeName : dark ? NSColor.whiteColor : NSColor.blackColor
    };
    NSSize ts = [title sizeWithAttributes:attrs];
    NSRect tr = NSMakeRect(NSMinX(pill) + 36 * scale, NSMidY(pill) - ts.height / 2, NSWidth(pill) - 46 * scale, ts.height);
    NSMutableParagraphStyle* ps = [NSMutableParagraphStyle new];
    ps.lineBreakMode = NSLineBreakByTruncatingTail;
    NSMutableDictionary* a2 = [attrs mutableCopy];
    a2[NSParagraphStyleAttributeName] = ps;
    [title drawInRect:tr withAttributes:a2];
    return YES;
  }];
}
- (NSString*)sidebarDragLookForTest { return gSidebarDragLook; }

// Where a drop in the list lands, as in Arc (arc-parity 6, shots/arc/6/onto-folder-row-*): onto a tab = just after it;
// onto a folder row's upper half = just before the folder; its lower half = the folder's first child; onto a section
// = its end. A folder row never lights up as a target; the drop line always shows the spot. Returns NO for no spot.
- (BOOL)resolveSidebarDrop:(id<NSDraggingInfo>)info
                   outline:(NSOutlineView*)ov
                      item:(ArcItem* __strong*)item
                     index:(NSInteger*)index {
  ArcItem* target = *item;
  NSInteger at = *index;
  if (!target) return NO;
  if (!(target.isSection || target.isFolder)) {
    ArcItem* parent = [self parentOfItem:target];
    if (!parent) return NO;
    at = (NSInteger)[parent.children indexOfObject:target] + 1;
    target = parent;
  } else if (at == NSOutlineViewDropOnItemIndex && target.isFolder) {
    NSInteger row = [ov rowForItem:target];
    NSPoint p = [ov convertPoint:info.draggingLocation fromView:nil];
    if (row >= 0 && p.y < NSMidY([ov rectOfRow:row])) {  // the list is flipped: upper half
      ArcItem* parent = [self parentOfItem:target];
      if (!parent) return NO;
      at = (NSInteger)[parent.children indexOfObject:target];
      target = parent;
    } else {
      at = 0;
    }
  } else if (at == NSOutlineViewDropOnItemIndex) {
    at = (NSInteger)target.children.count;
  }
  *item = target;
  *index = at;
  return YES;
}

// Arc's drop line (arc-parity 6): on the boundary above the row the tab will land before (or below the parent's last
// visible row, or under a closed folder's row), from 2 pt left of that level's icons to the pill's right edge.
- (void)showSidebarDropFeedback:(SidebarOutlineView*)ov parent:(ArcItem*)parent index:(NSInteger)index {
  if (!ov) return;
  if (index == NSOutlineViewDropOnItemIndex) {
    [ov showDropOnRow:[ov rowForItem:parent]];
    return;
  }
  NSInteger row = -1;
  CGFloat y = 0;
  if (index < (NSInteger)parent.children.count) {
    row = [ov rowForItem:parent.children[(NSUInteger)index]];
    if (row >= 0) y = NSMinY([ov rectOfRow:row]);
    if (row < 0 && index == 0 && parent.isFolder) {  // a closed folder: under its row
      row = [ov rowForItem:parent];
      if (row >= 0) y = NSMaxY([ov rectOfRow:row]);
    }
  } else {
    ArcItem* last = parent;
    while (last.children.count && [ov isItemExpanded:last]) last = last.children.lastObject;
    row = [ov rowForItem:last];
    if (row >= 0) y = NSMaxY([ov rectOfRow:row]);
  }
  if (row < 0) {
    [ov hideDropFeedback];
    return;
  }
  NSRect rr = [ov rectOfRow:row];
  NSInteger level = [ov levelForItem:parent] + 1;
  CGFloat icon = NSMinX(rr) + MAX(0, level - 1) * ov.indentationPerLevel + 10;  // that level's icons (cell x 10)
  [ov showDropLineAtY:y from:icon - 2 to:NSMaxX(rr) - 4];
}

- (BOOL)outlineView:(NSOutlineView*)ov acceptDrop:(id<NSDraggingInfo>)info item:(id)item childIndex:(NSInteger)index {
  ArcItem* dragged = [self draggedItem:info];
  ArcItem* target = item;
  NSString* link = dragged ? nil : [self sidebarDropLink:info];
  if ((!dragged && !link) || ![self resolveSidebarDrop:info outline:ov item:&target index:&index]) return NO;
  if (link) {  // Arc: the link opens as a new tab at the line, in the background, named from the link
    if (target == _space.favorites) return NO;
    [self openInNewTab:link background:YES];
    ArcItem* tab = _space.unpinned.children.firstObject;
    if (![tab.url isEqual:ResolveCommandBarInput(link)]) return NO;
    NSString* name = [info.draggingPasteboard stringForType:@"public.url-name"];
    if (name.length) tab.title = name;
    [self moveItem:tab toParent:target index:target == _space.unpinned ? index + 1 : index];
    [self scheduleSave];
    return YES;
  }
  // Arc: several selected rows land together, in their order, at the line.
  NSArray<ArcItem*>* all = [self draggedItems:info];
  if (![all containsObject:dragged]) all = @[ dragged ];
  BOOL movedAny = NO, favorites = NO;
  NSInteger at = index;
  for (ArcItem* d in all) {
    if (Contains(d, target)) continue;
    if (![self sectionContaining:d] && ![self adoptItemFromOtherSpace:d]) continue;  // from another Space
    ArcItem* from = [self sectionContaining:d];
    if (![self moveItem:d toParent:target index:at]) continue;
    at = (NSInteger)[target.children indexOfObject:d] + 1;
    movedAny = YES;
    // Dragged into Today from Pinned or Favorites: an ordinary tab again (as Unpin / Remove from Favorites do).
    if ([self sectionContaining:d] == _space.unpinned && from != _space.unpinned) [self clearPinnedURLs:d];
    // Dragged from Today into Pinned: pinned like Cmd+D, its address becomes the pinned one (Arc).
    if ([self sectionContaining:d] == _space.pinned && from == _space.unpinned) [self markPinnedURLs:d];
    if (from == _space.favorites) favorites = YES;
  }
  if (!movedAny) return NO;
  ReorderHaptic();  // Arc: haptic feedback when reordering tabs
  if (favorites) [self updateFavoritesGrid];  // a Favorite dragged out of the grid into the list
  return YES;
}

#pragma mark Auto-archive

// Today tabs inactive longer than the threshold are archived (12 hours by default, the same
// default Arc users are used to).
// Pinned tabs, Favorites and the tab on screen are never auto-archived.
- (NSUInteger)runAutoArchiveWithThreshold:(NSTimeInterval)threshold now:(NSDate*)now {
  if (threshold <= 0) return 0;
  NSUInteger archived = 0;
  for (ArcSpace* space in _spaces) {
    for (ArcItem* item in [space.unpinned.children copy]) {
      if (item == _shown || [_splitItems containsObject:item] || item.isFolder || !item.url.length) continue;
      if ([self itemKeptFromAutoArchive:item]) continue;
      if (!item.lastActiveAt) item.lastActiveAt = now;  // unknown age: start the clock now
      if ([now timeIntervalSinceDate:item.lastActiveAt] < threshold) continue;
      [self archiveItem:item space:space reason:@"auto"];
      [self unloadItem:item];
      [space.unpinned.children removeObject:item];
      ++archived;
    }
  }
  if (archived) {
    ((SidebarOutlineView*)_outline).nextRemovalToLibrary = YES;  // V65: archived rows fly to the Library button
    [_outline reloadData];
    [self reloadSidebar];
    [self scheduleSave];
  }
  return archived;
}

// Developer Mode sites (#68) stay put, like Pinned tabs.
- (BOOL)itemKeptFromAutoArchive:(ArcItem*)item { return DeveloperModeOnForURL([self itemCurrentURL:item]); }

- (void)startAutoArchiveTimer {
  __weak MainWindowController* weakSelf = self;
  _archiveTimer = [NSTimer scheduledTimerWithTimeInterval:60 repeats:YES block:^(NSTimer* t) {
    [weakSelf runAutoArchiveWithThreshold:AutoArchiveThreshold() now:[NSDate date]];
    [weakSelf archiveIdleLittleWindowsAt:[NSDate date]];
    [weakSelf refreshStaleLiveFolders];
  }];
}

- (IBAction)reopenLastArchived:(id)sender {
  ArchivedTab* last = [self archive].lastObject;
  if (last) [self reopenArchivedTab:last];
}

// Reopening removes the entry from the archive and restores the tab at the top of its Space's Today.
- (void)reopenArchivedTab:(ArchivedTab*)tab {
  if (![[self archive] containsObject:tab]) return;
  [_archive removeObject:tab];
  if (self.archivePath) ArchiveStoreSave(_archive, self.archivePath);
  for (ArcSpace* s in _spaces)
    if ([s.spaceID isEqualToString:tab.spaceID] && s != _space) {
      _space = s;
      _splitItems = nil;
      [_spacePicker selectItemAtIndex:[_spaces indexOfObject:s]];
      [self reloadSidebar];
      [self applyTheme];
    }
  [self openInNewTab:tab.url];
  [_library reload];
}

// Arc: the Library button opens Archive inside the sidebar, in place of the Space's tabs; again closes it.
// The Library button opens Arc's Library home list (Spaces, then Archive, Downloads, Media, Easels, Notes, Boosts);
// File > Show Archive goes straight to Archive.
// Arc 1.177: the Library widens the sidebar to 416 pt for its rail and list; leaving it puts back the width the
// sidebar had (which stays the saved one).
- (void)openLibraryOn:(NSString*)section {
  [self libraryPanel];
  if (!_libraryShown) {
    _responderBeforeLibrary = self.window.firstResponder;
    _widthBeforeLibrary = _sidebarWidth;
    _pageGapBeforeLibrary = round(NSMinX([_content convertRect:_content.bounds toView:self.window.contentView]) - NSMaxX(_sidebar.frame));
    _libraryShown = YES;
    [self setSidebarWidth:kLibraryWidth];
  }
  if ([[LibraryPanelView railTiles] indexOfObjectPassingTest:^BOOL(NSDictionary* t, NSUInteger i, BOOL* stop) {
        return [t[@"id"] isEqual:section];
      }] != NSNotFound)
    _lastLibraryTile = section;
  [_library openSection:section];
  [self layoutSidebar];
  [self applyLibraryColors];
}
- (IBAction)exitLibrary:(id)sender { [self hideLibrary]; }
- (IBAction)showLibrary:(id)sender {
  if (_libraryShown) {
    [self hideLibrary];
    return;
  }
  [self openLibraryOn:_lastLibraryTile ?: @"media"];
}
- (IBAction)showArchive:(id)sender {
  if (_libraryShown && sender == _libraryButton) {
    [self hideLibrary];
    return;
  }
  [self openLibraryOn:@"archive"];
  [_library setQuery:@""];
  [_library focusSearch];
}
// Arc's Window menu opens each Library section in the sidebar: View Downloads (Shift-Cmd-J), View Media, View Easels
// & Notes, View Boosts. A second time on the same section closes the Library, as the Library button does.
- (void)showLibrarySection:(NSString*)section {
  if (_libraryShown && [_library.section isEqual:section]) {
    [self hideLibrary];
    return;
  }
  [self openLibraryOn:section];
}
- (IBAction)showDownloads:(id)sender { [self showLibrarySection:@"downloads"]; }
- (IBAction)showMediaLibrary:(id)sender { [self showLibrarySection:@"media"]; }
- (IBAction)showEaselsAndNotes:(id)sender { [self showLibrarySection:@"easels"]; }
- (IBAction)showBoostsLibrary:(id)sender { [self showLibrarySection:@"boosts"]; }

// Archive > Clear Archive: asks first (it can't be undone), then empties the Archive.
- (IBAction)clearArchive:(id)sender {
  if (![self archive].count) return;
  if (!self.selfTestProfiles) {
    NSAlert* a = [NSAlert new];
    a.messageText = @"Clear your Archive?";
    a.informativeText = [NSString stringWithFormat:@"%lu archived tabs will be removed. This can't be undone.",
                                                   (unsigned long)_archive.count];
    [a addButtonWithTitle:@"Clear Archive"];
    [a addButtonWithTitle:@"Cancel"];
    if ([a runModal] != NSAlertFirstButtonReturn) return;
  }
  [self clearArchiveNow];
}
- (void)clearArchiveNow {
  [[self archive] removeAllObjects];
  if (self.archivePath) ArchiveStoreSave(_archive, self.archivePath);
  if (_libraryShown) [_library reload];
}

// View menu: Stop Loading (Cmd-.), Clear Cache and Refresh (the site's caches, then a reload past the HTTP cache).
- (IBAction)stopLoadingPage:(id)sender {
  if (auto b = [self currentBrowser]) b->StopLoad();
}
- (IBAction)clearCacheAndRefresh:(id)sender { [self siteSettingsClearCache:sender]; }

// Arc's menu commands that are Chromium's own (Chrome-style pages): Save Page As, Inspect Elements, JavaScript
// Console, Task Manager, Cast, Allow JavaScript from Apple Events. Without Chrome-style pages the two developer
// commands open Developer Tools; the others are off.
static int ChromeCommandID(const char* name) { return cef_id_for_command_id_name(name); }
- (BOOL)canRunChromeCommand:(const char*)name {
  auto b = [self currentBrowser];
  int cmd = ChromeCommandID(name);
  return b && cmd > 0 && ChromePagesEnabled() && b->GetHost()->CanExecuteChromeCommand(cmd);
}
- (BOOL)runChromeCommand:(const char*)name {
  if (![self canRunChromeCommand:name]) return NO;
  [self currentBrowser]->GetHost()->ExecuteChromeCommand(ChromeCommandID(name), CEF_WOD_CURRENT_TAB);
  return YES;
}
- (IBAction)savePageAs:(id)sender { [self runChromeCommand:"IDC_SAVE_PAGE"]; }
- (IBAction)inspectElements:(id)sender {
  if (![self runChromeCommand:"IDC_DEV_TOOLS_INSPECT"] && [self currentBrowser] && ![self currentBrowser]->GetHost()->HasDevTools())
    [self toggleDevTools:sender];
}
- (IBAction)showJavaScriptConsole:(id)sender {
  if (![self runChromeCommand:"IDC_DEV_TOOLS_CONSOLE"] && [self currentBrowser] && ![self currentBrowser]->GetHost()->HasDevTools())
    [self toggleDevTools:sender];
}
// View > Developer > Network Inspector, as in Arc (networkInspector:): Developer Tools on the Network panel. The panel
// Developer Tools opens on is its own saved setting (devtools.preferences, a JSON string), set before it opens.
- (IBAction)networkInspector:(id)sender {
  CefRefPtr<CefRequestContext> ctx = [self contextForSpace:_space];
  if (ctx) {
    CefRefPtr<CefValue> v = ctx->GetPreference("devtools.preferences");
    CefRefPtr<CefDictionaryValue> d = v && v->GetType() == VTYPE_DICTIONARY ? v->GetDictionary()->Copy(false)
                                                                             : CefDictionaryValue::Create();
    d->SetString("panel-selected-tab", "\"network\"");
    CefRefPtr<CefValue> nv = CefValue::Create();
    nv->SetDictionary(d);
    CefString error;
    ctx->SetPreference("devtools.preferences", nv, error);
  }
  if (self.selfTestProfiles) return;  // test runs check the setting; no Developer Tools window on screen
  auto b = [self currentBrowser];
  if (b && b->GetHost()->HasDevTools()) b->GetHost()->CloseDevTools();
  [self toggleDevTools:sender];
}
- (IBAction)openTaskManager:(id)sender { [self runChromeCommand:"IDC_TASK_MANAGER"]; }
- (IBAction)castPage:(id)sender { [self runChromeCommand:"IDC_ROUTE_MEDIA"]; }
- (IBAction)toggleJavaScriptFromAppleEvents:(id)sender { [self runChromeCommand:"IDC_TOGGLE_JAVASCRIPT_APPLE_EVENTS"]; }

// Edit > Find > Jump to Selection (Cmd-J): scrolls the page back to its selected text.
- (IBAction)jumpToSelection:(id)sender {
  if (_shown)
    [self runJS:@"(()=>{const s=getSelection();if(!s.rangeCount)return;const r=s.getRangeAt(0);"
                @"const e=r.startContainer.nodeType===1?r.startContainer:r.startContainer.parentElement;"
                @"if(e)e.scrollIntoView({block:'center'});})()"
          inItem:_shown];
}

// View > Developer > View Source (Opt-Cmd-U): the page's source in a new tab, as Chromium does.
- (IBAction)viewPageSource:(id)sender {
  NSString* url = [self currentURL];
  if ([url hasPrefix:@"http"]) [self openInNewTab:[@"view-source:" stringByAppendingString:url]];
}

// Edit > Paste and Match Style (Shift-Cmd-V) in a page. A text field in NotArc's own UI handles it first.
- (IBAction)pasteAsPlainText:(id)sender {
  if (auto b = [self currentBrowser]) b->GetFocusedFrame()->PasteAndMatchStyle();
}

// Tabs > Reveal Tab in Sidebar: shows the sidebar if it's hidden, then selects and scrolls to the shown tab's row.
- (IBAction)revealCurrentTabInSidebar:(id)sender {
  if (!_shown) return;
  if (_libraryShown) [self hideLibrary];
  if (_sidebar.hidden) [self toggleSidebar:sender];
  NSMutableArray<ArcItem*>* chain = [NSMutableArray array];  // outermost folder first: a closed parent hides its rows
  for (ArcItem* p = [self parentOfItem:_shown]; p; p = [self parentOfItem:p]) [chain insertObject:p atIndex:0];
  for (ArcItem* p in chain) {
    [_outline expandItem:p];
    if (p.isFolder) [_outline reloadItem:p];  // its icon shows open
  }
  [self selectSidebarRowFor:_shown];
  NSInteger row = [_outline rowForItem:_shown];
  if (row >= 0) [_outline scrollRowToVisible:row];
}
- (BOOL)shownTabRevealedForTest {
  NSInteger row = [_outline rowForItem:_shown];
  return !_sidebar.hidden && row >= 0 && _outline.selectedRow == row &&
         NSIntersectsRect([_outline rectOfRow:row], _outline.visibleRect);
}

- (LibraryPanelView*)libraryPanel {
  if (_library) return _library;
  __weak MainWindowController* weakSelf = self;
  _library = [[LibraryPanelView alloc] initWithFrame:NSMakeRect(8, 42, _sidebarWidth - 16, 300)];
  _library.archiveProvider = ^NSArray<ArchivedTab*>* { return [weakSelf archivedTabs]; };
  _library.reopen = ^(ArchivedTab* tab) {
    [weakSelf reopenArchivedTab:tab];
    [weakSelf hideLibrary];
  };
  _library.back = ^{ [weakSelf hideLibrary]; };
  _library.iconForURL = ^NSImage*(NSString* url) {
    MainWindowController* s = weakSelf;
    if (!s) return nil;
    ArcItem* probe = [ArcItem new];
    probe.url = url;
    return [s iconImageForItem:probe];
  };
  _library.sectionsProvider = ^NSArray<NSDictionary*>* {
    MainWindowController* s = weakSelf;
    if (!s) return @[];
    return @[
      @{@"id" : @"archive", @"title" : @"Archive", @"symbol" : @"archivebox", @"count" : @([s archivedTabs].count)},
      @{@"id" : @"downloads", @"title" : @"Downloads", @"symbol" : @"arrow.down.circle", @"count" : @(DownloadManager.shared.entries.count)},
      @{@"id" : @"media", @"title" : @"Media", @"symbol" : @"photo.on.rectangle", @"count" : @([s libraryEntries:@"media"].count)},
      @{@"id" : @"easels", @"title" : @"Easels", @"symbol" : @"scribble.variable", @"count" : @([s libraryEntries:@"easels"].count)},
      @{@"id" : @"notes", @"title" : @"Notes", @"symbol" : @"note.text", @"count" : @([s libraryEntries:@"notes"].count)},
      @{@"id" : @"boosts", @"title" : @"Boosts", @"symbol" : @"paintbrush.pointed", @"count" : @([s boostList].count)},
    ];
  };
  _library.entriesProvider = ^NSArray<LibraryEntry*>*(NSString* sid) { return [weakSelf libraryEntries:sid]; };
  _library.tileOpened = ^(NSString* sid) {
    MainWindowController* me = weakSelf;
    if (me) me->_lastLibraryTile = sid;
  };
  _library.hidden = YES;
  [_sidebar addSubview:_library];
  return _library;
}

static NSImage* EmojiImage(NSString* emoji, CGFloat size) {
  return [NSImage imageWithSize:NSMakeSize(size, size) flipped:NO drawingHandler:^BOOL(NSRect r) {
    NSDictionary* a = @{NSFontAttributeName : [NSFont systemFontOfSize:size * 0.85]};
    NSSize s = [emoji sizeWithAttributes:a];
    [emoji drawAtPoint:NSMakePoint((size - s.width) / 2, (size - s.height) / 2) withAttributes:a];
    return YES;
  }];
}
static NSString* LibrarySize(int64_t bytes) {
  return [NSByteCountFormatter stringFromByteCount:bytes countStyle:NSByteCountFormatterCountStyleFile];
}
static BOOL LibraryIsMediaFile(NSString* path) {
  static NSSet* ext;
  if (!ext) ext = [NSSet setWithArray:@[ @"png", @"jpg", @"jpeg", @"gif", @"webp", @"heic", @"svg", @"mp4", @"mov", @"webm", @"m4v" ]];
  return [ext containsObject:path.pathExtension.lowercaseString];
}

// Rows for one Library section (see LibraryPanelView).
- (NSArray<LibraryEntry*>*)libraryEntries:(NSString*)sid {
  __weak MainWindowController* weakSelf = self;
  NSMutableArray<LibraryEntry*>* out = [NSMutableArray array];
  NSDateFormatter* day = [NSDateFormatter new];
  [day setLocalizedDateFormatFromTemplate:@"MMMd"];
  if ([sid isEqual:@"spaces"]) {
    for (ArcSpace* sp in _spaces) {
      NSImage* icon = sp.iconEmoji.length ? EmojiImage(sp.iconEmoji, 16)
                                          : [NSImage imageWithSystemSymbolName:sp.iconSymbol.length ? sp.iconSymbol
                                                                              : sp == _space        ? @"circle.fill"
                                                                                                    : @"circle"
                                                      accessibilityDescription:nil];
      LibraryEntry* e = [LibraryEntry entry:sp.title ?: @"Space" detail:sp == _space ? @"Current" : @"" icon:icon open:^{
        MainWindowController* s = weakSelf;
        if (!s) return;
        [s hideLibrary];
        if (s->_space != sp) [s switchToSpace:sp];
      }];
      e.tintIcon = !sp.iconEmoji.length;
      [out addObject:e];
    }
  } else if ([sid isEqual:@"downloads"] || [sid isEqual:@"media"]) {
    BOOL media = [sid isEqual:@"media"];
    NSMutableSet* seen = [NSMutableSet set];
    for (DownloadEntry* d in DownloadManager.shared.entries) {
      if (media && !LibraryIsMediaFile(d.path ?: d.fileName)) continue;
      NSString* path = d.path;
      UTType* ft = path.pathExtension.length ? [UTType typeWithFilenameExtension:path.pathExtension] : nil;
      NSImage* icon = path.length && [NSFileManager.defaultManager fileExistsAtPath:path] ? [NSWorkspace.sharedWorkspace iconForFile:path]
                      : ft ? [NSWorkspace.sharedWorkspace iconForContentType:ft] : nil;
      // Arc 1.177: a finished file's kind under its name, "14.7/40.0 MB · 25s" while it comes in.
      NSString* line = d.state == DownloadInProgress ? DownloadProgressLabel(d.received, d.total, d.speed)
                       : d.state == DownloadComplete ? DownloadKindLabel(d.fileName)
                                                     : d.statusText;
      LibraryEntry* e = [LibraryEntry entry:d.fileName detail:media ? (d.total > 0 ? LibrarySize(d.total) : d.statusText) : line
                                       icon:icon
                                       open:^{
                                         if (path.length) [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:path]];
                                       }];
      e.searchText = d.url;
      e.card = !media;  // Arc: downloads are rows with the file's icon (a ring while it comes in)
      if (!media) e.date = d.started ?: [NSDate date];
      e.menu = ^NSMenu* { return DownloadContextMenu(d); };  // Arc's download context menu
      if (d.state == DownloadComplete) e.dragPath = path;
      e.progress = d.state == DownloadInProgress ? (d.total > 0 ? (double)d.received / d.total : 0) : -1;
      if (path) [seen addObject:path];
      [out addObject:e];
    }
    if (media) {  // NotArc's own captures in the capture folder
      NSString* dir = self.captureDirectory;
      NSArray* names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil];
      for (NSString* n in [names sortedArrayUsingSelector:@selector(compare:)].reverseObjectEnumerator) {
        if (![n hasPrefix:@"NotArc Capture "] || ![n.pathExtension isEqual:@"png"]) continue;
        NSString* path = [dir stringByAppendingPathComponent:n];
        if ([seen containsObject:path]) continue;
        NSDate* when = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil].fileModificationDate;
        LibraryEntry* e = [LibraryEntry entry:@"Capture" detail:when ? [day stringFromDate:when] : @""
                                         icon:[NSWorkspace.sharedWorkspace iconForFile:path]
                                         open:^{ [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:path]]; }];
        e.searchText = n;
        [out addObject:e];
      }
    }
  } else if ([sid isEqual:@"easels"] || [sid isEqual:@"notes"]) {
    BOOL easels = [sid isEqual:@"easels"];
    for (ArcSpace* sp in _spaces) {
      NSMutableArray* stack = [NSMutableArray arrayWithArray:[self sectionsOfSpace:sp]];
      while (stack.count) {
        ArcItem* it = stack.lastObject;
        [stack removeLastObject];
        [stack addObjectsFromArray:it.children ?: @[]];
        if (!(easels ? it.easelID.length : it.noteID.length)) continue;
        LibraryEntry* e = [LibraryEntry entry:it.displayTitle ?: (easels ? @"Easel" : @"Note") detail:sp.title ?: @""
                                         icon:[NSImage imageWithSystemSymbolName:easels ? @"scribble.variable" : @"note.text"
                                                        accessibilityDescription:nil]
                                         open:^{
                                           MainWindowController* s = weakSelf;
                                           if (!s) return;
                                           [s hideLibrary];
                                           if (s->_space != sp) [s switchToSpace:sp];
                                           [s showItem:it];
                                         }];
        e.tintIcon = YES;
        [out addObject:e];
      }
    }
  } else if ([sid isEqual:@"boosts"]) {
    for (Boost* b in [self boostList]) {
      NSString* host = b.host ?: @"";
      LibraryEntry* e = [LibraryEntry entry:host detail:b.enabled ? @"On" : @"Off"
                                       icon:[NSImage imageWithSystemSymbolName:b.enabled ? @"paintbrush.pointed.fill" : @"paintbrush.pointed"
                                                      accessibilityDescription:nil]
                                       open:^{
                                         MainWindowController* s = weakSelf;
                                         [s hideLibrary];
                                         if (host.length) [s openInNewTab:[@"https://" stringByAppendingString:host]];
                                       }];
      e.tintIcon = YES;
      [out addObject:e];
    }
  }
  return out;
}
// Arc: a new download's icon flies from the page into the Library button, and a small tray of recent downloads
// opens beside the button for a few seconds.
- (BOOL)isFrontWindowForDownloads {
  return self.window.isMainWindow || (!NSApp.mainWindow && self == gMainWindow) || (self.selfTestProfiles && self == gMainWindow);
}
- (void)downloadStarted:(NSNotification*)n {
  if (![self isFrontWindowForDownloads]) return;
  DownloadEntry* d = n.object;
  [self flyDownloadToLibrary:d];
  [self showDownloadsTray];
}
// Arc 1.177 (shots/arc/9/download-progress-*, download-finished-*): while a file comes in, the Library button wears a
// 20 pt ring badge at its top right (centre 9.5 pt right of, 12.5 pt above the button's); once it's done, the file's own
// icon stands there for kDownloadBadgeLinger s, then the plain button is back. No row in the tab list.
static const double kDownloadBadgeLinger = 30;
- (void)updateDownloadBadge {
  if (!_downloadBadge) return;
  if (!_badgeGoing) _badgeGoing = [NSMutableSet set];
  DownloadEntry* going = nil;
  for (DownloadEntry* d in DownloadManager.shared.entries) {  // newest first
    NSNumber* key = @(d.cefId);
    if (d.state == DownloadInProgress) {
      if (!going) going = d;
      [_badgeGoing addObject:key];
    } else if ([_badgeGoing containsObject:key]) {
      [_badgeGoing removeObject:key];
      if (d.state == DownloadComplete) {
        _badgeDone = d;
        NSUInteger token = ++_badgeToken;
        __weak MainWindowController* weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kDownloadBadgeLinger * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
          MainWindowController* s = weakSelf;
          if (!s || s->_badgeToken != token) return;
          s->_badgeDone = nil;
          [s updateDownloadBadge];
        });
      }
    }
  }
  if (_badgeDone && ![DownloadManager.shared.entries containsObject:_badgeDone]) _badgeDone = nil;
  NSView* host = _downloadBadge.superview;
  NSRect bf = [_libraryButton convertRect:_libraryButton.bounds toView:host];
  _libraryWatch.frame = bf;
  NSPoint c = NSMakePoint(NSMidX(bf), NSMidY(bf));
  if (going) {
    _downloadBadge.fileIcon = nil;
    _downloadBadge.color = [self libraryAccentColor];
    _downloadBadge.progress = going.total > 0 ? (double)going.received / going.total : 0;
    _downloadBadge.frame = NSMakeRect(c.x + 9.5 - 10, c.y + 12.5 - 10, 20, 20);
  } else if (_badgeDone) {
    NSString* path = _badgeDone.path;
    UTType* t = path.pathExtension.length ? [UTType typeWithFilenameExtension:path.pathExtension] : nil;
    _downloadBadge.fileIcon = path.length && [NSFileManager.defaultManager fileExistsAtPath:path]
                                  ? [NSWorkspace.sharedWorkspace iconForFile:path]
                                  : t ? [NSWorkspace.sharedWorkspace iconForContentType:t] : [NSWorkspace.sharedWorkspace iconForContentType:UTTypeData];
    // Arc: the document's ink 23x30, centred 10 pt right of and 11.5 pt above the button's centre
    _downloadBadge.frame = NSMakeRect(c.x + 10 - 16, c.y + 11.5 - 16, 32, 32);
  }
  _downloadBadge.hidden = !going && !_badgeDone;
  _downloadBadge.needsDisplay = YES;
}
- (void)libraryButtonHovered:(BOOL)inside {
  // Arc 1.177: the pointer over the Library button raises the latest downloads above it.
  if (inside && DownloadManager.shared.entries.count && !_libraryButton.hidden) [self showDownloadsTray];
}
- (void)setLibraryButtonHoveredForTest:(BOOL)hovered { [self libraryButtonHovered:hovered]; }
- (NSString*)libraryBadgeForTest {
  [self updateDownloadBadge];
  NSString* tip = [NSString stringWithFormat:@"tip=%@", _libraryButton.toolTip ?: @""];
  if (_downloadBadge.hidden) return [@"none " stringByAppendingString:tip];
  NSRect bf = [_libraryButton convertRect:_libraryButton.bounds toView:_downloadBadge.superview];
  NSRect f = _downloadBadge.frame;
  double dx = NSMidX(f) - NSMidX(bf), dy = NSMidY(f) - NSMidY(bf);
  if (_downloadBadge.fileIcon)
    return [NSString stringWithFormat:@"file linger=%.0f w=%.0f h=%.0f dx=%.1f dy=%.1f %@", kDownloadBadgeLinger, NSWidth(f),
                                      NSHeight(f), dx, dy, tip];
  return [NSString stringWithFormat:@"ring progress=%.2f w=%.0f dx=%.1f dy=%.1f %@", _downloadBadge.progress, NSWidth(f), dx, dy, tip];
}
- (void)downloadsChanged:(NSNotification*)n {
  [self updateDownloadBadge];
  if (_libraryShown && ([_library.section isEqual:@"downloads"] || [_library.section isEqual:@"media"] ||
                        [_library.section isEqual:kLibraryHome]))
    [_library reload];
  if (_downloadsTray.isShown) [self fillDownloadsTray];
}
- (void)flyDownloadToLibrary:(DownloadEntry*)d {
  NSView* root = self.window.contentView;
  if (!root || _libraryButton.hidden || !_libraryButton.window) return;
  ++_downloadFlights;
  UTType* type = d.path.pathExtension.length ? [UTType typeWithFilenameExtension:d.path.pathExtension] : nil;
  NSImage* icon = type ? [NSWorkspace.sharedWorkspace iconForContentType:type]
                       : [NSImage imageWithSystemSymbolName:@"arrow.down.circle.fill" accessibilityDescription:nil];
  NSRect c = _content.frame;
  NSPoint from = NSMakePoint(NSMidX(c), NSMidY(c));
  NSRect lb = [_libraryButton convertRect:_libraryButton.bounds toView:root];
  NSPoint to = NSMakePoint(NSMidX(lb), NSMidY(lb));
  NSImageView* fly = [NSImageView imageViewWithImage:icon];
  fly.frame = NSMakeRect(from.x - 24, from.y - 24, 48, 48);
  fly.wantsLayer = YES;
  fly.identifier = @"downloadFlight";
  [root addSubview:fly positioned:NSWindowAbove relativeTo:nil];
  // an arc up and over, shrinking into the button
  CAKeyframeAnimation* path = [CAKeyframeAnimation animationWithKeyPath:@"position"];
  CGMutablePathRef pth = CGPathCreateMutable();
  CGPathMoveToPoint(pth, NULL, from.x, from.y);
  CGPathAddQuadCurveToPoint(pth, NULL, (from.x + to.x) / 2, MAX(from.y, to.y) + 120, to.x, to.y);
  path.path = pth;
  CGPathRelease(pth);
  CABasicAnimation* shrink = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
  shrink.fromValue = @1;
  shrink.toValue = @0.3;
  CAAnimationGroup* g = [CAAnimationGroup animation];
  g.animations = @[ path, shrink ];
  g.duration = 0.7;
  g.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
  g.removedOnCompletion = NO;
  g.fillMode = kCAFillModeForwards;
  fly.layer.anchorPoint = CGPointMake(0.5, 0.5);
  fly.layer.position = to;
  [fly.layer addAnimation:g forKey:@"fly"];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.75 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    [fly removeFromSuperview];
  });
}
- (void)showDownloadsTray {
  if (!_downloadsTray) {
    _downloadsTray = [NSPopover new];
    _downloadsTray.behavior = NSPopoverBehaviorTransient;
    _downloadsTray.animates = !self.selfTestProfiles;
    _downloadsTray.contentViewController = [NSViewController new];
    _downloadsTray.contentViewController.view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 280, 80)];
  }
  _downloadsTray.appearance = self.window.effectiveAppearance;
  [self fillDownloadsTray];
  if (!_downloadsTray.isShown)
    [_downloadsTray showRelativeToRect:_libraryButton.bounds ofView:_libraryButton preferredEdge:NSRectEdgeMaxY];
  NSUInteger token = ++_downloadsTrayToken;
  __weak MainWindowController* weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    MainWindowController* s = weakSelf;
    if (s && s->_downloadsTrayToken == token) [s->_downloadsTray close];
  });
}
- (void)fillDownloadsTray {
  NSView* root = _downloadsTray.contentViewController.view;
  for (NSView* v in [root.subviews copy]) [v removeFromSuperview];
  NSArray<LibraryEntry*>* all = [self libraryEntries:@"downloads"];
  NSArray<LibraryEntry*>* recent = [all subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)3, all.count))];
  const CGFloat W = 280, cardH = 52, gap = 6, pad = 8;
  NSTextField* title = [NSTextField labelWithString:@"Downloads"];
  title.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
  title.textColor = NSColor.secondaryLabelColor;
  CGFloat H = pad + 20 + recent.count * (cardH + gap) + pad - (recent.count ? gap : 0);
  root.frame = NSMakeRect(0, 0, W, H);
  title.frame = NSMakeRect(pad + 4, H - pad - 17, W - 2 * pad, 16);
  [root addSubview:title];
  CGFloat y = H - pad - 20 - cardH;
  for (LibraryEntry* e in recent) {
    DownloadCardView* card = [[DownloadCardView alloc] initWithFrame:NSMakeRect(pad, y, W - 2 * pad, cardH) solid:YES];
    card.ringColor = [self libraryAccentColor];
    [card showEntry:e textColor:nil];
    [root addSubview:card];
    y -= cardH + gap;
  }
  _downloadsTray.contentSize = NSMakeSize(W, H);
}
- (NSString*)downloadsTrayState {  // tests (V42)
  NSUInteger cards = 0, bars = 0;
  for (NSView* v in _downloadsTray.contentViewController.view.subviews)
    if ([v isKindOfClass:DownloadCardView.class]) {
      ++cards;
      if (((DownloadCardView*)v).hasProgressBar) ++bars;
    }
  return [NSString stringWithFormat:@"tray=%d cards=%lu bars=%lu flights=%ld", _downloadsTray.isShown, (unsigned long)cards,
                                    (unsigned long)bars, (long)_downloadFlights];
}
- (void)closeDownloadsTrayForTest { [_downloadsTray close]; }
- (NSString*)libraryHomeForTest {
  [self showLibrary:nil];
  NSString* d = _library.homeDescription;
  return d;
}
- (void)openLibraryRowForTest:(NSUInteger)i { [_library openRowForTest:i]; }
- (NSString*)librarySectionForTest { return _library.section; }
- (LibraryPanelView*)libraryPanelForTest { return _library; }
- (void)applyLibraryColors {
  BOOL dark = IsDark(_sidebar);
  _library.textColor = [self usingDefaultTheme] && dark ? ArcDefaultTabText() : NSColor.labelColor;
  _library.accentColor = [self libraryAccentColor];
  _libraryExit.contentTintColor = [(_library.textColor ?: NSColor.labelColor) colorWithAlphaComponent:0.6];
  _libraryExit.layer.backgroundColor = [NSColor colorWithWhite:1 alpha:dark ? 0.09 : 0.25].CGColor;
  _libraryButton.contentTintColor = _libraryShown ? (_library.textColor ?: NSColor.labelColor) : SidebarIconColor();
}
- (void)hideLibrary {
  if (!_libraryShown) return;
  _libraryShown = NO;
  NSResponder* r = self.window.firstResponder;
  if ([r isKindOfClass:NSView.class] && [(NSView*)r isDescendantOf:_library])
    [self.window makeFirstResponder:_responderBeforeLibrary];
  else if ([r isKindOfClass:NSTextView.class] && [(NSTextView*)r delegate] && [[(NSTextView*)r delegate] isKindOfClass:NSView.class] &&
           [(NSView*)[(NSTextView*)r delegate] isDescendantOf:_library])
    [self.window makeFirstResponder:_responderBeforeLibrary];
  _responderBeforeLibrary = nil;
  if (_widthBeforeLibrary > 0) [self setSidebarWidth:_widthBeforeLibrary];
  _widthBeforeLibrary = 0;
  [self layoutSidebar];
  [self updateFavoritesGrid];
  [self applyLibraryColors];
}
- (BOOL)libraryShown { return _libraryShown; }  // tests
- (BOOL)libraryInSidebar {  // tests: shown inside the sidebar, and no Archive window was made
  return _libraryShown && [_library isDescendantOf:_sidebar] && !_library.hidden && NSHeight(_library.frame) > 100 &&
         _sidebarScroll.hidden && _archiveWindow == nil;
}
- (NSString*)libraryStyle { return [[self libraryPanel] styleDescription]; }  // tests
- (NSArray<NSString*>*)libraryGroupTitles { return [[self libraryPanel] groupTitles]; }  // tests

- (HistoryStore*)historyStore {
  if (!_history && self.historyPath) _history = [[HistoryStore alloc] initWithPath:self.historyPath];
  return _history;
}

- (NSArray<ArchivedTab*>*)historyVisits { return [self historyStore].visits ?: @[]; }

// Arc: Cmd+Y "Opens your History in a new Today tab." Arc's arc://history is Chromium's own history page, so with
// Chrome-style pages NotArc opens chrome://history the same way. Without them chrome:// pages can't load, and History
// stays in its own window.
- (IBAction)showHistory:(id)sender {
  if (ChromePagesEnabled()) {
    [self openInNewTab:@"chrome://history"];
    return;
  }
  [self showHistoryWindow];
}

- (void)showHistoryWindow {
  if (!_historyWindow) {
    __weak MainWindowController* weakSelf = self;
    _historyWindow = [[ArchiveWindowController alloc]
        initWithProvider:^NSArray<ArchivedTab*>* { return [weakSelf historyVisits]; }
                  reopen:^(ArchivedTab* visit) { [weakSelf openInNewTab:visit.url]; }];
    _historyWindow.baseTitle = @"History";
    [_historyWindow setPlaceholder:@"Search history" dateHeader:@"Visited" reasonHeader:@"Space"];
  }
  [_historyWindow reload];
  [_historyWindow showWindow:nil];
}

- (std::vector<CefRefPtr<CefRequestContext>>)allContexts {
  if (gMainWindow && gMainWindow != self) return [gMainWindow allContexts];
  std::vector<CefRefPtr<CefRequestContext>> out;
  for (auto& kv : _contexts) out.push_back(kv.second);
  if (auto g = CefRequestContext::GetGlobalContext()) out.push_back(g);
  return out;
}

- (void)clearBrowsingDataSince:(NSDate*)since history:(BOOL)history cookies:(BOOL)cookies cache:(BOOL)cache
                          done:(void (^)(NSUInteger, NSUInteger))done {
  NSUInteger historyRemoved = 0;
  if (history) {
    historyRemoved = since ? [[self historyStore] clearSince:since] : [self historyStore].visits.count;
    if (!since) [[self historyStore] clear];
    [_historyWindow reload];
  }
  auto contexts = [self allContexts];
  dispatch_group_t group = dispatch_group_create();
  __block NSUInteger cookiesRemoved = 0;
  double sinceUnix = since ? since.timeIntervalSince1970 : 0;
  for (auto& ctx : contexts) {
    if (cookies) {
      if (auto mgr = ctx->GetCookieManager(nullptr)) {
        dispatch_group_enter(group);
        BOOL started = mgr->VisitAllCookies(new MatchCookieVisitor(mgr,
            [sinceUnix](const CefCookie& c) { return sinceUnix == 0 || CookieCreatedUnix(c) >= sinceUnix - 1; }, true,
            ^(NSUInteger n) {
              cookiesRemoved += n;
              dispatch_group_leave(group);
            }));
        if (!started) dispatch_group_leave(group);
      }
    }
    if (cache) {
      dispatch_group_enter(group);
      ctx->ClearHttpCache(new BlockCompletion(^{ dispatch_group_leave(group); }));
    }
  }
  dispatch_group_notify(group, dispatch_get_main_queue(), ^{
    if (done) done(historyRemoved, cookiesRemoved);
  });
}

- (IBAction)clearBrowsingData:(id)sender {
  ArcAlert* a = [ArcAlert new];
  a.messageText = @"Clear Browsing Data";
  a.informativeText = @"Applies to every Space. Your tabs, Spaces and Archive are not affected.";
  NSView* box = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 300, 110)];
  NSPopUpButton* range = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 82, 220, 26) pullsDown:NO];
  NSArray* titles = @[ @"Last hour", @"Last 24 hours", @"Last 7 days", @"Last 4 weeks", @"All time" ];
  NSArray* secs = @[ @3600, @86400, @604800, @2419200, @0 ];
  [range addItemsWithTitles:titles];
  for (NSUInteger i = 0; i < titles.count; ++i) [range itemAtIndex:i].tag = [secs[i] integerValue];
  [range selectItemAtIndex:4];
  NSButton* hist = [NSButton checkboxWithTitle:@"Browsing history" target:nil action:nil];
  NSButton* cook = [NSButton checkboxWithTitle:@"Cookies (signs you out of sites)" target:nil action:nil];
  NSButton* cach = [NSButton checkboxWithTitle:@"Cached images and files (all time)" target:nil action:nil];
  hist.frame = NSMakeRect(0, 56, 300, 20);
  cook.frame = NSMakeRect(0, 30, 300, 20);
  cach.frame = NSMakeRect(0, 4, 300, 20);
  hist.state = NSControlStateValueOn;
  cach.state = NSControlStateValueOn;
  for (NSView* v in @[ range, hist, cook, cach ]) [box addSubview:v];
  a.accessoryView = box;
  [a addButtonWithTitle:@"Clear Data"];
  [a addButtonWithTitle:@"Cancel"];
  if ([a runModal] != NSAlertFirstButtonReturn) return;
  NSInteger s = range.selectedItem.tag;
  [self clearBrowsingDataSince:s ? [NSDate dateWithTimeIntervalSinceNow:-s] : nil
                       history:hist.state == NSControlStateValueOn
                       cookies:cook.state == NSControlStateValueOn
                         cache:cach.state == NSControlStateValueOn
                          done:nil];
}

- (void)clearCookiesAndRefreshWithDone:(void (^)(NSUInteger))done {
  CefRefPtr<CefBrowser> b = [self currentBrowser];
  if (!b) {
    if (done) done(0);
    return;
  }
  std::string url = MainFrameURL(b);
  std::string host = HostOf(url);
  if (getenv("NOTARC_COOKIE_DEBUG"))
    fprintf(stderr, "COOKIE-CLEARSITE url=%s shown=%s\n", url.c_str(), _shown.url.UTF8String ?: "-");
  NSURL* u = [NSURL URLWithString:[NSString stringWithUTF8String:url.c_str()]];
  if (host.empty() || !([u.scheme isEqualToString:@"http"] || [u.scheme isEqualToString:@"https"])) {
    if (done) done(0);
    return;
  }
  // Site storage (localStorage, IndexedDB, service workers, cache storage) for this origin.
  CefRefPtr<CefDictionaryValue> params = CefDictionaryValue::Create();
  NSString* origin = [NSString stringWithFormat:@"%@://%@%@", u.scheme, u.host, u.port ? [NSString stringWithFormat:@":%@", u.port] : @""];
  params->SetString("origin", origin.UTF8String);
  params->SetString("storageTypes", "local_storage,indexeddb,websql,cache_storage,service_workers,file_systems,shader_cache");
  b->GetHost()->ExecuteDevToolsMethod(0, "Storage.clearDataForOrigin", params);
  auto mgr = b->GetHost()->GetRequestContext()->GetCookieManager(nullptr);
  void (^finish)(NSUInteger) = ^(NSUInteger n) {
    b->Reload();
    if (done) done(n);
  };
  if (!mgr || !mgr->VisitAllCookies(new MatchCookieVisitor(mgr,
                  [host](const CefCookie& c) { return CookieBelongsToHost(c, host); }, true, finish)))
    finish(0);
}

- (IBAction)clearCookiesAndRefresh:(id)sender { [self clearCookiesAndRefreshWithDone:nil]; }

- (void)selfTestSetCookie:(NSString*)url name:(NSString*)name done:(void (^)(void))done {
  CefRefPtr<CefBrowser> b = [self currentBrowser];
  auto mgr = b ? b->GetHost()->GetRequestContext()->GetCookieManager(nullptr) : nullptr;
  if (!mgr) return done();
  CefCookie c;
  CefString(&c.name) = name.UTF8String;
  CefString(&c.value) = "1";
  CefString(&c.path) = "/";
  c.secure = [url hasPrefix:@"https"];
  c.has_expires = true;
  c.expires.val = (int64_t)(([NSDate dateWithTimeIntervalSinceNow:3600].timeIntervalSince1970 + 11644473600.0) * 1e6);
  if (!mgr->SetCookie(url.UTF8String, c, new BlockSetCookie(done))) done();
}

- (void)selfTestCountCookiesNamed:(NSString*)name done:(void (^)(NSUInteger))done {
  CefRefPtr<CefBrowser> b = [self currentBrowser];
  auto mgr = b ? b->GetHost()->GetRequestContext()->GetCookieManager(nullptr) : nullptr;
  std::string n = name.UTF8String;
  if (!mgr || !mgr->VisitAllCookies(new MatchCookieVisitor(mgr,
                  [n](const CefCookie& c) { return CefString(&c.name).ToString() == n; }, false, done)))
    done(0);
}

- (IBAction)clearHistory:(id)sender {
  if (sender) {
    ArcAlert* a = [ArcAlert new];
    a.messageText = @"Clear all browsing history?";
    a.informativeText = @"Your tabs, Spaces and Archive are not affected.";
    [a addButtonWithTitle:@"Clear History"];
    [a addButtonWithTitle:@"Cancel"];
    if ([a runModal] != NSAlertFirstButtonReturn) return;
  }
  [[self historyStore] clear];
  [_historyWindow reload];
}

- (NSUInteger)historyWindowCountForQuery:(NSString*)query {
  [self showHistoryWindow];
  [_historyWindow setQuery:query];
  return _historyWindow.visibleCount;
}

- (NSUInteger)archiveWindowCountForQuery:(NSString*)query {  // tests: the Library's Archive list, without showing it
  [[self libraryPanel] setQuery:query];
  return _library.visibleCount;
}

#pragma mark Windows (#39)

+ (NSUInteger)openWindowCount { return MAX(gWindows.count, (NSUInteger)1); }
- (BOOL)isMainWindowController { return !gMainWindow || gMainWindow == self; }

- (instancetype)initSecondaryFrom:(MainWindowController*)main space:(ArcSpace*)space {
  if ((self = [self initWithSpaces:main->_spaces focusedSpaceID:space.spaceID])) {
    _spaces = main->_spaces;  // the same Spaces, not a copy
    _space = space ?: main->_space;
    self.selfTestProfiles = main.selfTestProfiles;
    self.archivePath = main.archivePath;
    self.historyPath = main.historyPath;
    self.linkRoutingPath = main.linkRoutingPath;
    _client = main->_client;
    _history = [main historyStore];
    _archive = [main archive];
    _boosts = [main boostList];
    if (self.selfTestProfiles) {  // hidden runs: never on screen, never clickable
      self.window.alphaValue = 0.01;
      self.window.ignoresMouseEvents = YES;
    }
    NSRect f = main.window.frame;
    [self.window setFrame:NSOffsetRect(f, 29, -29) display:NO];  // Arc 1.177: +29, +29 (arcvm/sec2d.json)
    [self rebuildSpacePicker];
    [self reloadSidebar];
    [gWindows addObject:self];
    [self showWindow:nil];
    gFrontWindow = self;  // a new window opens in front (hidden test windows never become main)
    [self installSwipeNavigation];
    __weak MainWindowController* weakSelf = self;
    _mediaTimer = [NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer*) { [weakSelf pollMediaNow]; }];
  }
  return self;
}

- (instancetype)initIncognitoFrom:(MainWindowController*)from space:(ArcSpace*)space {
  MainWindowController* main = gMainWindow ?: from;
  if ((self = [self initWithSpaces:@[ space ] focusedSpaceID:space.spaceID])) {
    _incognito = YES;
    self.selfTestProfiles = main.selfTestProfiles;  // no store, history or archive paths: nothing is written
    _client = main->_client;
    _boosts = [main boostList];
    if (self.selfTestProfiles) {  // hidden runs: never on screen, never clickable
      self.window.alphaValue = 0.01;
      self.window.ignoresMouseEvents = YES;
    }
    [self.window setFrame:NSOffsetRect(from.window.frame, 29, -29) display:NO];  // Arc 1.177: +29, +29
    [self applyTheme];
    [self rebuildSpacePicker];
    [self reloadSidebar];
    [gWindows addObject:self];
    [self showWindow:nil];
    gFrontWindow = self;
    [self installSwipeNavigation];
  }
  return self;
}

- (MainWindowController*)openNewWindowShowing:(ArcItem*)item {
  MainWindowController* main = gMainWindow ?: self;
  ArcSpace* space = item ? [self spaceOwningItem:item] : _space;  // Arc: a new window inherits the Space
  MainWindowController* w = [[MainWindowController alloc] initSecondaryFrom:main space:space];
  if (item) [w showItem:item];
  return w;
}

- (IBAction)newWindow:(id)sender {
  MainWindowController* w = [self openNewWindowShowing:nil];
  if (!self.selfTestProfiles) [w showCommandBarForNewTab:YES];
}

// File > Blank Window (Ctrl+Cmd+N), as in Arc: a new window, without the Command Bar New Window opens with.
- (IBAction)newBlankWindow:(id)sender {
  [self openNewWindowShowing:nil];
}

- (void)menuMoveToNewWindow:(NSMenuItem*)sender {
  ArcItem* item = sender.representedObject;
  if (item.url.length) [self openNewWindowShowing:item];
}

- (void)moveItemToMainWindow:(ArcItem*)item {
  if (_incognito) return;  // an incognito tab never moves into a Space
  MainWindowController* main = gMainWindow;
  if (!main || main == self || !item.url.length) return;
  ArcSpace* sp = [self spaceOwningItem:item];
  if (sp != main->_space) [main switchToSpace:sp];
  [main showItem:item];
  if (!self.selfTestProfiles) [main.window makeKeyAndOrderFront:nil];
}

- (IBAction)moveShownToMainWindow:(id)sender { [self moveItemToMainWindow:_shown]; }

- (BOOL)moveToMainButtonShown {  // tests
  NSInteger row = [_outline rowForItem:_space.unpinned];
  NSView* cell = row >= 0 ? [_outline viewAtColumn:0 row:row makeIfNecessary:YES] : nil;
  NSButton* b = [cell viewWithTag:78];
  return b && !b.hidden;
}

- (void)menuMoveToMainWindow:(NSMenuItem*)sender { [self moveItemToMainWindow:sender.representedObject]; }

// The page itself moves (Arc: reassignWebContent): same browser, nothing reloads.
- (void)claimBrowserOfItem:(ArcItem*)item {
  if (!item.browserId) return;
  MainWindowController* owner = OwnerOf(item.browserId, nil);
  if (!owner || owner == self) return;
  [owner giveBrowserOfItem:item to:self];
}

- (void)giveBrowserOfItem:(ArcItem*)item to:(MainWindowController*)dest {
  auto it = _browsers.find(item.browserId);
  if (it == _browsers.end()) return;
  CefRefPtr<CefBrowser> browser = it->second;
  ChromePageHost* host = _chromePages[@(it->first)];
  _browsers.erase(it);
  if (host) {  // Chrome-style page: its page window follows the placeholder into the other window
    [_chromePages removeObjectForKey:@(browser->GetIdentifier())];
    [dest acceptChromePage:host browser:browser];
  } else {
    [dest acceptBrowser:browser];
  }
  [self lostItem:item];
}

- (void)acceptChromePage:(ChromePageHost*)host browser:(CefRefPtr<CefBrowser>)browser {
  NSView* ph = host.placeholder;
  [_content addSubview:ph];  // viewDidMoveToWindow re-attaches the page window to this window
  ph.frame = _content.bounds;
  ph.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  if (!_chromePages) _chromePages = [NSMutableDictionary dictionary];
  _chromePages[@(browser->GetIdentifier())] = host;
  _browsers[browser->GetIdentifier()] = browser;
  [self adoptBrowser:browser->GetIdentifier()];
  [host syncFrame];
}

- (BOOL)chromePageOfItem:(ArcItem*)item isInWindow:(NSWindow*)win {  // tests
  ChromePageHost* host = _chromePages[@(item.browserId)];
  return host && host.placeholder.window == win && (!host.pageWindow.isVisible || host.pageWindow.parentWindow == win);
}

- (void)acceptBrowser:(CefRefPtr<CefBrowser>)browser {
  NSView* view = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(browser->GetHost()->GetWindowHandle());
  [_content addSubview:view];  // reparent directly; the view is never without a window in between
  view.frame = _content.bounds;
  view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  _browsers[browser->GetIdentifier()] = browser;
  [self adoptBrowser:browser->GetIdentifier()];
}

// A tab this window showed went to another window: show the next tab that isn't on screen elsewhere.
- (void)lostItem:(ArcItem*)item {
  if (_shown != item && ![_splitItems containsObject:item]) {
    [self layoutPanes];
    return;
  }
  _shown = nil;
  _splitItems = nil;
  ArcItem* next = nil;
  for (ArcItem* t in _space.allTabs) {
    if (t == item || !t.url.length || t.noteID || t.easelID) continue;
    MainWindowController* o = t.browserId ? OwnerOf(t.browserId, nil) : nil;
    if (o && o != self) continue;
    next = t;
    break;
  }
  if (next) {
    [self showItem:next];
  } else {
    [self layoutPanes];
    [self selectSidebarRowFor:nil];
    [self updateToolbarAddress];
  }
}

- (void)closeSecondaryWindow {
  [gWindows removeObject:self];
  if (_incognito) {  // its tabs go with it; the last one forgets the incognito profile
    std::vector<int> open;
    for (auto& kv : _browsers) open.push_back(kv.first);
    for (int bid : open) _browsers[bid]->GetHost()->CloseBrowser(true);
    _browsers.clear();
    MainWindowController* main = gMainWindow;
    BOOL others = NO;
    for (MainWindowController* x in gWindows) others |= x->_incognito;
    if (main && !others) {
      main->_incognitoContext = nullptr;
      main->_incognitoReady = NO;
    }
  }
  [self stopPointerMonitor];
  [_peekPanel orderOut:nil];
  [MainWindowController saveWindowState];  // closed by hand: it doesn't come back (skipped while quitting)
  [_mediaTimer invalidate];
  _mediaTimer = nil;
  for (LittleWindowController* lw in [_littleWindows copy]) [lw.window close];
  [_peek.window close];
  if (_swipeMonitor) [NSEvent removeMonitor:_swipeMonitor];
  _swipeMonitor = nil;
  std::vector<int> ids;
  for (auto& kv : _browsers) ids.push_back(kv.first);
  for (int bid : ids) {  // its tabs stay in the sidebar; their pages close and reload when shown again
    ArcItem* item = [self itemForBrowser:bid];
    if (item) [self unloadItem:item];
  }
  _browsers.clear();
  [_content removeFromSuperview];
  _content = nil;
  [gMainWindow refreshOtherWindows];
}

// Other windows come back after a restart (Arc: StorableWindows). Saved as Windows.json next to the sidebar:
// each window's Space, shown tab and frame. The main window is the sidebar's own focused Space.
+ (NSString*)windowStatePath {
  MainWindowController* main = gMainWindow;
  if (!main.storePath) return nil;
  return [main.storePath.stringByDeletingLastPathComponent
      stringByAppendingPathComponent:main.selfTestProfiles ? @"SelfTestWindows.json" : @"Windows.json"];
}

+ (NSArray<NSDictionary*>*)windowStateList {
  NSMutableArray* out = [NSMutableArray array];
  for (MainWindowController* w in gWindows) {
    if (w == gMainWindow || !w->_space.spaceID || w->_incognito) continue;  // incognito windows don't come back
    NSMutableDictionary* d = [NSMutableDictionary dictionary];
    d[@"space"] = w->_space.spaceID;
    if (w->_shown.itemID) d[@"item"] = w->_shown.itemID;
    d[@"frame"] = NSStringFromRect(w.window.frame);
    d[@"sidebarWidth"] = @([w savedSidebarWidth]);  // not the Library's 416 pt
    d[@"sidebarHidden"] = @(w->_sidebar.hidden || w->_sidebarPeeking);
    [out addObject:d];
  }
  return out;
}

+ (void)saveWindowState {
  if (gQuitting) return;
  NSString* path = [self windowStatePath];
  if (!path) return;
  NSData* data = [NSJSONSerialization dataWithJSONObject:@{@"version" : @1, @"windows" : [self windowStateList]}
                                                 options:NSJSONWritingPrettyPrinted error:nil];
  [data writeToFile:path atomically:YES];
}

+ (void)prepareForQuit {
  if (gQuitting) return;
  [self saveWindowState];  // frames as they are now
  gQuitting = YES;
}

+ (NSUInteger)savedWindowCount {  // tests
  NSString* path = [self windowStatePath];
  NSDictionary* d = path ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] ?: [NSData data]
                                                           options:0 error:nil] : nil;
  return [d isKindOfClass:NSDictionary.class] ? [d[@"windows"] count] : 0;
}

- (NSArray<MainWindowController*>*)restoreWindowsFromList:(NSArray<NSDictionary*>*)list {
  NSMutableArray* opened = [NSMutableArray array];
  MainWindowController* main = gMainWindow ?: self;
  for (NSDictionary* d in list) {
    if (![d isKindOfClass:NSDictionary.class]) continue;
    ArcSpace* space = nil;
    for (ArcSpace* s in main->_spaces)
      if ([s.spaceID isEqualToString:d[@"space"]]) space = s;
    if (!space) continue;  // the Space was deleted since
    ArcItem* item = nil;
    for (ArcItem* t in space.allTabs)
      if ([t.itemID isEqualToString:d[@"item"]]) item = t;
    MainWindowController* w = [[MainWindowController alloc] initSecondaryFrom:main space:space];
    NSRect f = [d[@"frame"] isKindOfClass:NSString.class] ? NSRectFromString(d[@"frame"]) : NSZeroRect;
    f = [MainWindowController restoredFrameForTest:f];
    if (!NSIsEmptyRect(f)) [w.window setFrame:f display:NO];
    if ([d[@"sidebarWidth"] respondsToSelector:@selector(doubleValue)] && [d[@"sidebarWidth"] doubleValue] > 0)
      [w setSidebarWidth:[d[@"sidebarWidth"] doubleValue]];  // its own width
    if ([d[@"sidebarHidden"] respondsToSelector:@selector(boolValue)]) [w applySavedSidebarHidden:[d[@"sidebarHidden"] boolValue]];
    // A tab already on screen in the main window stays there.
    if (item.url.length && item != main->_shown && ![main->_splitItems containsObject:item]) [w showItem:item];
    [opened addObject:w];
  }
  return opened;
}

- (void)restoreSavedWindows {
  NSString* path = [MainWindowController windowStatePath];
  NSData* data = path ? [NSData dataWithContentsOfFile:path] : nil;
  NSDictionary* d = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
  if (![d isKindOfClass:NSDictionary.class] || ![d[@"windows"] isKindOfClass:NSArray.class]) return;
  [self restoreWindowsFromList:d[@"windows"]];
  [self.window makeKeyAndOrderFront:nil];  // the main window stays in front
}

#pragma mark NSWindowDelegate

- (BOOL)windowShouldClose:(NSWindow*)sender {
  if (gMainWindow && gMainWindow != self) return YES;  // another window: its tabs stay in the shared sidebar
  if (_closing || _browsers.empty() || !_client || _client->open_browser_count() == 0) return YES;
  [self closeAllBrowsers];
  return NO;
}

// CEF destroys a child browser when its host NSView goes away. Removing the content
// view on window close is what actually tears the browsers down (DoClose returns false).
- (void)windowWillClose:(NSNotification*)notification {
  if (notification.object != self.window) return;  // the Archive window closing is not a quit
  [self closeTabSwitcher];
  for (id o in _activeWatchers) [NSNotificationCenter.defaultCenter removeObserver:o];
  _activeWatchers = nil;
  [_thumbTimer invalidate];
  _thumbTimer = nil;
  if (gMainWindow && gMainWindow != self) {
    [self closeSecondaryWindow];
    return;
  }
  for (MainWindowController* w in [gWindows copy])
    if (w != self) [w.window close];
  for (LittleWindowController* lw in [_littleWindows copy]) [lw.window close];
  [_peek.window close];
  [_archiveTimer invalidate];
  [_archiveWindow close];
  [self saveSidebarNow];
  [_content removeFromSuperview];
  _content = nil;
  if (_swipeMonitor) [NSEvent removeMonitor:_swipeMonitor];
  _swipeMonitor = nil;
  _browsers.clear();
  if (!_client || _client->open_browser_count() == 0) CefQuitMessageLoop();
}

@end
