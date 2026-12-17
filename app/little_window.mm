#import "app/little_window.h"
#import <QuartzCore/QuartzCore.h>

#include "app/browser_client.h"
#include "include/cef_browser.h"

// Arc 1.177's Little Arc, measured (shots/arc/11/little-window-*): a 1185x832 window, a 47 pt bar, a pill and the
// "Open in" capsule 8 pt down and 31 pt tall with 6 pt corners, the pill 83 pt in, the capsule 8 pt after it and 7 pt
// from the right, the window buttons centred in the bar (close 17.5 pt in), the page flush under it.
// Arc 1.177's Peek, measured (shots/arc/12/peek-card-*): the card 80% of the window's width, centred, 12 pt from
// its top and bottom, 10 pt corners; 13 pt to its right a column of 34 pt circles, the first 9 pt below its top, 43 pt
// apart. It fades and scales in and out quicker than a 10-frames-a-second capture could catch.
static const CGFloat kPeekWidth = 0.8, kPeekInset = 12, kPeekRadius = 10, kPeekBtnGap = 13, kPeekBtnD = 34,
                     kPeekBtnTop = 9, kPeekBtnStep = 43, kPeekFade = 0.1, kPeekScale = 0.97;
static CATransform3D PeekScaleAbout(CGFloat s, NSPoint c) {
  CATransform3D t = CATransform3DMakeTranslation(c.x, c.y, 0);
  t = CATransform3DScale(t, s, s, 1);
  return CATransform3DTranslate(t, -c.x, -c.y, 0);
}
static const CGFloat kLittleW = 1185, kLittleH = 832, kLittleBar = 47, kLittlePillX = 83, kLittlePillY = 8,
                     kLittlePillH = 31, kLittleRadius = 6, kLittleGap = 8, kLittleRight = 7, kLittleIconInset = 15.5;

// The "Open in <Space> [⌘O] v" capsule: the title and key box on the left, a divider, then the Space list's v.
@interface LittleOpenCapsule : NSView
@property(nonatomic, strong) NSButton* open;
@property(nonatomic, strong) NSTextField* key;
@property(nonatomic, strong) NSButton* chevron;
@property(nonatomic, strong) NSView* divider;
@end
@implementation LittleOpenCapsule
- (void)layout {
  [super layout];
  NSRect b = self.bounds;
  CGFloat chevW = 30;
  _chevron.frame = NSMakeRect(NSWidth(b) - chevW, 0, chevW, NSHeight(b));
  _divider.frame = NSMakeRect(NSWidth(b) - chevW - 1, 7, 1, NSHeight(b) - 14);
  NSSize ks = _key.attributedStringValue.size;
  CGFloat kw = ceil(ks.width) + 8, kh = 18;
  _key.frame = NSMakeRect(NSMinX(_divider.frame) - 8 - kw, round((NSHeight(b) - kh) / 2), kw, kh);
  _open.frame = NSMakeRect(7, 0, NSMinX(_key.frame) - 4 - 7, NSHeight(b));  // Arc: the text 7 pt in
}
@end

@implementation LittleWindowController {
  NSPopUpButton* _spaceMenu;
  CefRefPtr<BrowserClient> _client;
  CefRefPtr<CefBrowser> _browser;
  NSView* _webContainer;
  NSTextField* _titleLabel;
  NSButton* _openButton;
  NSString* _initialURL;
  NSString* _pageTitle;
  NSString* _lastURL;
  LittleWindowMove _onMove;
  LittleWindowClosed _onClose;
  BOOL _moved;
  BOOL _incognito;
  BOOL _peekMode;
  BOOL _tinted;
  NSView* _peekCard;
  NSView* _peekButtons;
  NSView* _toolbar;
  NSView* _pill;
  NSImageView* _magnifier;
  NSButton* _linkButton;
  LittleOpenCapsule* _capsule;
  BOOL _dark;
  BOOL _dismissing;
  NSRect _peekCardRect;
  NSColor* _peekFrame;
  NSColor* _peekAccent;
  BOOL _peekDark;
  double _peekIn, _peekInFrom, _peekInScale, _peekOut, _peekOutTo, _peekOutScale;
}

- (instancetype)initWithURL:(NSString*)url
                    context:(CefRefPtr<CefRequestContext>)context
                     onMove:(LittleWindowMove)onMove
                    onClose:(LittleWindowClosed)onClose {
  NSRect screen = NSScreen.mainScreen.visibleFrame;
  CGFloat fw = MIN(kLittleW, floor(NSWidth(screen))), fh = MIN(kLittleH, floor(NSHeight(screen)));
  NSRect frame = NSMakeRect(round(NSMidX(screen) - fw / 2), round(NSMidY(screen) - fh / 2), fw, fh);
  NSWindow* window = [[NSWindow alloc]
      initWithContentRect:frame
                styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable |
                          NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskFullSizeContentView
                  backing:NSBackingStoreBuffered
                    defer:NO];
  window.titlebarAppearsTransparent = YES;
  window.titleVisibility = NSWindowTitleHidden;
  window.releasedWhenClosed = NO;
  window.level = NSFloatingWindowLevel;  // a quick look stays above the main window
  if (!(self = [super initWithWindow:window])) return nil;
  window.delegate = self;
  self.lastUsedAt = [NSDate date];
  _initialURL = [url copy];
  _lastURL = [url copy];
  _onMove = [onMove copy];
  _onClose = [onClose copy];

  NSView* root = window.contentView;
  NSRect b = root.bounds;
  NSView* toolbar = [[NSView alloc] initWithFrame:NSMakeRect(0, b.size.height - kLittleBar, b.size.width, kLittleBar)];
  toolbar.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
  _toolbar = toolbar;
  // The pill: a magnifier, the site centred, a link button (Copy URL).
  _pill = [[NSView alloc] initWithFrame:NSZeroRect];
  _pill.wantsLayer = YES;
  _pill.layer.cornerRadius = kLittleRadius;
  [toolbar addSubview:_pill];
  NSImageSymbolConfiguration* icfg = [NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightMedium];
  _magnifier = [NSImageView imageViewWithImage:[[NSImage imageWithSystemSymbolName:@"magnifyingglass" accessibilityDescription:nil]
                                                   imageWithSymbolConfiguration:icfg]];
  [_pill addSubview:_magnifier];
  _titleLabel = [NSTextField labelWithString:url];
  _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
  _titleLabel.alignment = NSTextAlignmentCenter;
  _titleLabel.font = [NSFont systemFontOfSize:13];
  _titleLabel.textColor = NSColor.labelColor;
  [_pill addSubview:_titleLabel];
  _linkButton = [NSButton buttonWithImage:[[NSImage imageWithSystemSymbolName:@"link" accessibilityDescription:@"Copy URL"]
                                              imageWithSymbolConfiguration:icfg]
                                   target:self
                                   action:@selector(copyURL:)];
  _linkButton.bordered = NO;
  _linkButton.toolTip = @"Copy URL";
  [_pill addSubview:_linkButton];
  // The "Open in <Space> ⌘O" capsule and its Space list.
  _capsule = [[LittleOpenCapsule alloc] initWithFrame:NSZeroRect];
  _capsule.wantsLayer = YES;
  _capsule.layer.cornerRadius = kLittleRadius;
  NSButton* open = [NSButton buttonWithTitle:@"Open in NotArc" target:self action:@selector(openInMainWindow:)];
  _openButton = open;
  open.bordered = NO;
  open.alignment = NSTextAlignmentLeft;
  open.keyEquivalent = @"o";  // Arc: ⌘O
  open.keyEquivalentModifierMask = NSEventModifierFlagCommand;
  _capsule.open = open;
  [_capsule addSubview:open];
  _capsule.key = [NSTextField labelWithString:@"\u2318O"];
  _capsule.key.alignment = NSTextAlignmentCenter;
  _capsule.key.wantsLayer = YES;
  _capsule.key.layer.cornerRadius = 4;
  [_capsule addSubview:_capsule.key];
  _capsule.divider = [[NSView alloc] initWithFrame:NSZeroRect];
  _capsule.divider.wantsLayer = YES;
  [_capsule addSubview:_capsule.divider];
  NSImageSymbolConfiguration* ccfg = [NSImageSymbolConfiguration configurationWithPointSize:11 weight:NSFontWeightMedium];
  _capsule.chevron = [NSButton buttonWithImage:[[NSImage imageWithSystemSymbolName:@"chevron.down" accessibilityDescription:@"Spaces"]
                                                  imageWithSymbolConfiguration:ccfg]
                                        target:self
                                        action:@selector(showSpaceList:)];
  _capsule.chevron.bordered = NO;
  _capsule.chevron.toolTip = @"Move to Space";
  [_capsule addSubview:_capsule.chevron];
  [toolbar addSubview:_capsule];
  _spaceMenu = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:YES];  // kept for its items; the v shows them
  _spaceMenu.hidden = YES;
  [toolbar addSubview:_spaceMenu];
  [root addSubview:toolbar];

  _webContainer = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, b.size.width, b.size.height - kLittleBar)];
  _webContainer.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [root addSubview:_webContainer];

  __weak LittleWindowController* weakSelf = self;
  _client = new BrowserClient(
      [weakSelf](int, const std::string& title) {
        [weakSelf pageTitleChanged:[NSString stringWithUTF8String:title.c_str()]];
      },
      [weakSelf](int, const std::string& u) { [weakSelf pageURLChanged:[NSString stringWithUTF8String:u.c_str()]]; });

  CefWindowInfo info;
  NSRect r = _webContainer.bounds;
  info.SetAsChild(CAST_NSVIEW_TO_CEF_WINDOW_HANDLE(_webContainer),
                  CefRect(0, 0, static_cast<int>(r.size.width), static_cast<int>(r.size.height)));
  CefBrowserSettings settings;
  _browser = CefBrowserHost::CreateBrowserSync(info, _client, url.UTF8String, settings, nullptr, context);
  if (_browser) {
    NSView* view = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(_browser->GetHost()->GetWindowHandle());
    view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    view.frame = _webContainer.bounds;
  }
  [self paintLittleBar];
  return self;
}

// Places the bar's parts (Arc's measures above) and the window buttons, centred in the bar.
- (void)layoutLittleBar {
  if (_peekMode || !_toolbar) return;
  NSRect tb = _toolbar.bounds;
  CGFloat W = NSWidth(tb), H = NSHeight(tb);
  CGFloat top = H - kLittlePillY - kLittlePillH;  // the toolbar isn't flipped
  NSSize ts = _openButton.attributedTitle.size;
  NSSize ks = _capsule.key.attributedStringValue.size;
  CGFloat capW = _capsule.hidden ? 0 : 10 + ceil(ts.width) + 4 + ceil(ks.width) + 8 + 8 + 1 + 30;
  _capsule.frame = NSMakeRect(W - kLittleRight - capW, top, capW, kLittlePillH);
  CGFloat pillRight = _capsule.hidden ? W - kLittleRight : NSMinX(_capsule.frame) - kLittleGap;
  if (_incognito) pillRight = W - 140;  // the Incognito mark sits at the right
  _pill.frame = NSMakeRect(kLittlePillX, top, MAX(40, pillRight - kLittlePillX), kLittlePillH);
  NSRect pb = _pill.bounds;
  NSSize ms = _magnifier.image.size;
  _magnifier.frame = NSMakeRect(kLittleIconInset - ms.width / 2, round((NSHeight(pb) - ms.height) / 2), ms.width, ms.height);
  _linkButton.frame = NSMakeRect(NSWidth(pb) - kLittleIconInset - 12, round((NSHeight(pb) - 24) / 2), 24, 24);
  CGFloat side = 32;  // centred in the pill, clear of the icons
  _titleLabel.frame = NSMakeRect(side, round((NSHeight(pb) - 17) / 2), NSWidth(pb) - 2 * side, 17);
  [_capsule layout];
  [self placeWindowButtons];
}
- (void)placeWindowButtons {
  NSWindow* win = self.window;
  if (_peekMode || (win.styleMask & NSWindowStyleMaskFullScreen)) return;
  NSButton* close = [win standardWindowButton:NSWindowCloseButton];
  NSView* container = close.superview.superview;
  if (!container) return;
  NSRect cf = container.frame;
  cf.size.height = kLittleBar;
  cf.origin.y = win.frame.size.height - kLittleBar;
  if (!NSEqualRects(cf, container.frame)) container.frame = cf;
  CGFloat cx[3] = {17.5, 40.5, 63.5};  // Arc: the dots 23 pt apart, the close one 17.5 pt in
  NSWindowButton kinds[3] = {NSWindowCloseButton, NSWindowMiniaturizeButton, NSWindowZoomButton};
  for (int i = 0; i < 3; ++i) {
    NSButton* b = [win standardWindowButton:kinds[i]];
    NSRect f = b.frame;
    f.origin.x = round(cx[i] - f.size.width / 2);
    f.origin.y = round((kLittleBar - f.size.height) / 2);
    if (!NSEqualRects(f, b.frame)) b.frame = f;
  }
}
- (void)windowDidResize:(NSNotification*)n { [self layoutLittleBar]; }
// Colours: the pill black 5.5% (white 10% in dark); the capsule white (dark: darker than the bar) with the Space's
// name in its accent; the key box grey.
- (void)paintLittleBar {
  BOOL dark = _dark;
  _pill.layer.backgroundColor = [NSColor colorWithWhite:dark ? 1 : 0 alpha:dark ? 0.10 : 0.055].CGColor;
  NSColor* tint = [self.window.backgroundColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace] ?: NSColor.blackColor;
  NSColor* capFill = dark ? [tint blendedColorWithFraction:0.45 ofColor:NSColor.blackColor] : NSColor.whiteColor;
  _capsule.layer.backgroundColor = capFill.CGColor;
  _capsule.layer.shadowColor = NSColor.blackColor.CGColor;
  _capsule.layer.shadowOpacity = dark ? 0 : 0.08;
  _capsule.layer.shadowRadius = 1;
  _capsule.layer.shadowOffset = CGSizeMake(0, -0.5);
  NSColor* ink = dark ? NSColor.whiteColor : [NSColor colorWithWhite:0 alpha:0.85];
  NSColor* soft = dark ? [NSColor colorWithWhite:1 alpha:0.7] : [NSColor colorWithWhite:0 alpha:0.55];
  _magnifier.contentTintColor = soft;
  _linkButton.contentTintColor = soft;
  _titleLabel.textColor = ink;
  NSString* name = _spaceTitle.length ? _spaceTitle : @"NotArc";
  NSMutableAttributedString* t = [[NSMutableAttributedString alloc]
      initWithString:@"Open in "
          attributes:@{NSForegroundColorAttributeName : soft, NSFontAttributeName : [NSFont systemFontOfSize:13]}];
  NSColor* accent = dark ? NSColor.whiteColor : (_accentColor ?: NSColor.controlAccentColor);
  [t appendAttributedString:[[NSAttributedString alloc]
                                initWithString:name
                                    attributes:@{NSForegroundColorAttributeName : accent,
                                                 NSFontAttributeName : [NSFont systemFontOfSize:13 weight:NSFontWeightMedium]}]];
  _openButton.title = t.string;
  _openButton.attributedTitle = t;
  _capsule.key.attributedStringValue = [[NSAttributedString alloc]
      initWithString:@"\u2318O"
          attributes:@{NSForegroundColorAttributeName : soft,
                       NSFontAttributeName : [NSFont systemFontOfSize:11 weight:NSFontWeightMedium]}];
  _capsule.key.layer.backgroundColor = [NSColor colorWithWhite:dark ? 1 : 0 alpha:dark ? 0.14 : 0.07].CGColor;
  _capsule.divider.layer.backgroundColor = [NSColor colorWithWhite:dark ? 1 : 0 alpha:0.12].CGColor;
  _capsule.chevron.contentTintColor = soft;
  [self layoutLittleBar];
}
- (void)setSpaceTitle:(NSString*)t {
  _spaceTitle = [t copy];
  [self paintLittleBar];
}
- (void)setAccentColor:(NSColor*)c {
  _accentColor = c;
  [self paintLittleBar];
}
- (IBAction)copyURL:(id)sender {
  NSString* url = self.currentURL;
  if (!url.length) return;
  [NSPasteboard.generalPasteboard clearContents];
  [NSPasteboard.generalPasteboard setString:url forType:NSPasteboardTypeString];
}
- (IBAction)showSpaceList:(NSButton*)sender {
  NSMenu* m = [[NSMenu alloc] init];
  for (NSUInteger i = 0; i < _spaceNames.count; ++i) {
    NSMenuItem* mi = [m addItemWithTitle:[@"Open in " stringByAppendingString:_spaceNames[i]]
                                  action:@selector(spaceChosen:)
                           keyEquivalent:@""];
    mi.target = self;
    mi.tag = (NSInteger)i;
  }
  [m popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSHeight(sender.bounds) + 4) inView:sender];
}
- (NSString*)littleBarDescription {
  [self layoutLittleBar];
  NSView* root = self.window.contentView;
  NSRect rb = root.bounds;
  CGFloat W = NSWidth(rb), H = NSHeight(rb);
  NSRect (^top)(NSView*) = ^NSRect(NSView* v) {  // in root coordinates, y measured down from the top
    NSRect r = [v convertRect:v.bounds toView:root];
    if (!root.isFlipped) r.origin.y = H - NSMaxY(r);
    return r;
  };
  NSButton* close = [self.window standardWindowButton:NSWindowCloseButton];
  NSRect cr = [close convertRect:close.bounds toView:nil];
  NSRect wf = self.window.frame;
  CGFloat closeCX = NSMidX(cr), closeCY = NSHeight(wf) - NSMidY(cr);
  NSRect pill = top(_pill), cap = top(_capsule), page = top(_webContainer), bar = top(_toolbar);
  NSRect mag = top(_magnifier), link = top(_linkButton), host = top(_titleLabel);
  NSColor* pf = [NSColor colorWithCGColor:_pill.layer.backgroundColor];
  NSColor* pw = [pf colorUsingColorSpace:NSColorSpace.genericGrayColorSpace];
  NSColor* cf = [[NSColor colorWithCGColor:_capsule.layer.backgroundColor] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
  NSColor* bg = [self.window.backgroundColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
  double lum = cf ? 0.2126 * cf.redComponent + 0.7152 * cf.greenComponent + 0.0722 * cf.blueComponent : -1;
  double blum = bg ? 0.2126 * bg.redComponent + 0.7152 * bg.greenComponent + 0.0722 * bg.blueComponent : -1;
  BOOL keyBox = [_capsule.key.stringValue isEqualToString:@"\u2318O"] && _capsule.key.layer.backgroundColor != nil;
  BOOL cmdO = [_openButton.keyEquivalent isEqualToString:@"o"] &&
              _openButton.keyEquivalentModifierMask == NSEventModifierFlagCommand;
  BOOL chevron = _capsule.chevron && !_capsule.chevron.hidden && _capsule.chevron.action == @selector(showSpaceList:);
  return [NSString stringWithFormat:@" dark=%d w=%.0f h=%.0f bar=%.0f closeCX=%.1f closeCY=%.1f pillX=%.0f pillY=%.0f pillH=%.0f "
                                    @"pillR=%.0f pillA=%.3f pillWhite=%d magCX=%.1f linkCX=%.1f link=%d hostDX=%.1f hostFont=%.0f "
                                    @"host=%@ gap=%.0f btnR=%.0f btnY=%.0f btnH=%.0f btnRad=%.0f btnWhite=%d btnDarker=%d "
                                    @"keyBox=%d cmdO=%d chevron=%d pageX=%.0f pageY=%.0f pageW=%.0f pageH=%.0f title=%@",
                                    _dark, W, H, NSHeight(bar), closeCX, closeCY, NSMinX(pill), NSMinY(pill), NSHeight(pill),
                                    _pill.layer.cornerRadius, pf.alphaComponent, pw.whiteComponent > 0.5,
                                    NSMidX(mag) - NSMinX(pill), NSMaxX(pill) - NSMidX(link),
                                    _linkButton.action == @selector(copyURL:) && !_linkButton.hidden, NSMidX(host) - NSMidX(pill),
                                    _titleLabel.font.pointSize, _titleLabel.stringValue, NSMinX(cap) - NSMaxX(pill),
                                    W - NSMaxX(cap), NSMinY(cap), NSHeight(cap), _capsule.layer.cornerRadius,
                                    lum > 0.99 && cf.alphaComponent > 0.99, lum >= 0 && lum < blum, keyBox, cmdO, chevron,
                                    NSMinX(page), NSMinY(page), NSWidth(page), NSHeight(page), _openButton.title];
}

- (BOOL)incognito { return _incognito; }

- (void)makeIncognito {
  _incognito = YES;
  NSWindow* w = self.window;
  w.level = NSNormalWindowLevel;
  w.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
  w.backgroundColor = [NSColor colorWithSRGBRed:0.13 green:0.12 blue:0.16 alpha:1];
  _openButton.hidden = YES;  // a private page never moves into a saved Space
  _capsule.hidden = YES;
  _spaceMenu.hidden = YES;
  NSImageView* mask = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"eyeglasses" accessibilityDescription:@"Incognito"]];
  mask.contentTintColor = NSColor.whiteColor;
  NSView* toolbar = _toolbar;
  mask.frame = NSMakeRect(toolbar.bounds.size.width - 128, round((kLittleBar - 18) / 2), 20, 18);
  mask.autoresizingMask = NSViewMinXMargin;
  [toolbar addSubview:mask];
  NSTextField* label = [NSTextField labelWithString:@"Incognito"];
  label.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
  label.textColor = NSColor.whiteColor;
  label.frame = NSMakeRect(toolbar.bounds.size.width - 104, round((kLittleBar - 18) / 2), 96, 18);
  label.autoresizingMask = NSViewMinXMargin;
  [toolbar addSubview:label];
  w.title = @"Incognito";
  _dark = YES;
  [self paintLittleBar];
}

- (void)presentAsPeekOver:(NSWindow*)parent { [self presentAsPeekOver:parent inRect:parent.frame]; }

// Arc 1.177's Peek: the page as a large rounded card floating over the frosted window, no title bar; a column of
// round buttons to its right: close, open as a tab, split.
- (void)presentAsPeekOver:(NSWindow*)parent inRect:(NSRect)area {
  NSWindow* w = self.window;
  w.level = NSNormalWindowLevel;
  w.styleMask = w.styleMask & ~(NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable);
  for (NSWindowButton b : {NSWindowCloseButton, NSWindowMiniaturizeButton, NSWindowZoomButton})
    [w standardWindowButton:b].hidden = YES;
  w.opaque = NO;
  w.backgroundColor = NSColor.clearColor;
  w.hasShadow = NO;
  w.movable = NO;
  _openButton.title = @"Open as Tab";
  _peekMode = YES;
  [w setFrame:area display:NO];
  NSView* root = w.contentView;
  root.wantsLayer = YES;
  NSRect b = root.bounds;
  NSView* toolbar = _toolbar;
  toolbar.hidden = YES;
  CGFloat cw = round(NSWidth(b) * kPeekWidth);
  _peekCardRect = NSMakeRect(round((NSWidth(b) - cw) / 2), kPeekInset, cw, NSHeight(b) - 2 * kPeekInset);
  _webContainer.autoresizingMask = NSViewNotSizable;
  _webContainer.frame = _peekCardRect;
  _webContainer.wantsLayer = YES;
  _webContainer.layer.cornerRadius = kPeekRadius;
  _webContainer.layer.masksToBounds = YES;
  _webContainer.layer.borderWidth = 1;
  _webContainer.layer.borderColor = [NSColor colorWithWhite:0 alpha:0.12].CGColor;
  if (!_peekCard) {  // the card's shadow, drawn behind the page (the page view itself is clipped)
    _peekCard = [[NSView alloc] initWithFrame:_peekCardRect];
    _peekCard.wantsLayer = YES;
    [root addSubview:_peekCard positioned:NSWindowBelow relativeTo:_webContainer];
  }
  _peekCard.frame = _peekCardRect;
  // Set once it's in the layer-backed window: AppKit resets a view's layer shadow set before that.
  _peekCard.layer.backgroundColor = (_peekDark ? [NSColor colorWithWhite:0.13 alpha:1] : NSColor.whiteColor).CGColor;
  _peekCard.layer.cornerRadius = kPeekRadius;
  _peekCard.layer.masksToBounds = NO;
  _peekCard.layer.shadowColor = NSColor.blackColor.CGColor;
  _peekCard.layer.shadowOpacity = 0.3;
  _peekCard.layer.shadowRadius = 16;
  _peekCard.layer.shadowOffset = CGSizeMake(0, -4);
  if (!_peekButtons) {
    _peekButtons = [[NSView alloc] initWithFrame:NSZeroRect];
    NSArray* defs = @[ @[ @"xmark", @"closeTab:", @"Close" ],
                       @[ @"arrow.up.left.and.arrow.down.right", @"openInMainWindow:", @"Open as Tab" ],
                       @[ @"rectangle.split.2x1", @"splitPeek:", @"Create Split View" ] ];
    for (NSArray* d in defs) {
      NSButton* btn = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:d[0] accessibilityDescription:d[2]]
                                         target:self
                                         action:NSSelectorFromString(d[1])];
      btn.bordered = NO;
      btn.toolTip = d[2];
      btn.identifier = d[0];
      btn.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightSemibold];
      btn.wantsLayer = YES;
      btn.layer.cornerRadius = kPeekBtnD / 2;
      btn.layer.masksToBounds = NO;
      btn.layer.shadowColor = NSColor.blackColor.CGColor;
      btn.layer.shadowOpacity = 0.18;
      btn.layer.shadowRadius = 3;
      btn.layer.shadowOffset = CGSizeMake(0, -1);
      [_peekButtons addSubview:btn];
    }
    [root addSubview:_peekButtons];
  }
  // The column: 13 pt right of the card, the first circle 9 pt below its top, 43 pt apart (top to bottom).
  NSUInteger n = _peekButtons.subviews.count;
  CGFloat colH = kPeekBtnD + kPeekBtnStep * (n - 1);
  _peekButtons.frame = NSMakeRect(NSMaxX(_peekCardRect) + kPeekBtnGap, NSMaxY(_peekCardRect) - kPeekBtnTop - colH, kPeekBtnD, colH);
  for (NSUInteger i = 0; i < n; ++i)
    _peekButtons.subviews[i].frame = NSMakeRect(0, colH - kPeekBtnD - i * kPeekBtnStep, kPeekBtnD, kPeekBtnD);
  [self paintPeekButtons];
  [parent addChildWindow:w ordered:NSWindowAbove];
  [w makeKeyAndOrderFront:nil];
  // Opens with a quick fade and scale about the card's centre.
  NSPoint c = NSMakePoint(NSMidX(_peekCardRect), NSMidY(_peekCardRect));
  CABasicAnimation* fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
  fade.fromValue = @0.0;
  fade.toValue = @1.0;
  CABasicAnimation* grow = [CABasicAnimation animationWithKeyPath:@"transform"];
  grow.fromValue = [NSValue valueWithCATransform3D:PeekScaleAbout(kPeekScale, c)];
  grow.toValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
  CAAnimationGroup* g = [CAAnimationGroup animation];
  g.animations = @[ fade, grow ];
  g.duration = kPeekFade;
  g.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
  root.layer.opacity = 1;
  [root.layer addAnimation:g forKey:@"peekIn"];
  _peekIn = kPeekFade;
  _peekInFrom = 0;
  _peekInScale = kPeekScale;
}

- (void)applyPeekColoursFrame:(NSColor*)frame accent:(NSColor*)accent dark:(BOOL)dark {
  _peekFrame = [frame colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
  _peekAccent = accent;
  _peekDark = dark;
  if (_peekCard) _peekCard.layer.backgroundColor = (dark ? [NSColor colorWithWhite:0.13 alpha:1] : NSColor.whiteColor).CGColor;
  [self paintPeekButtons];
}
- (NSColor*)peekButtonFill {
  if (!_peekDark) return NSColor.whiteColor;
  NSColor* f = _peekFrame ?: [NSColor colorWithSRGBRed:0.07 green:0.05 blue:0.22 alpha:1];
  return [f blendedColorWithFraction:0.6 ofColor:NSColor.blackColor];  // Arc: a deep shade of the frame
}
- (void)paintPeekButtons {
  NSColor* fill = [self peekButtonFill];
  NSColor* icon = _peekDark ? [NSColor colorWithSRGBRed:0.93 green:0.93 blue:1 alpha:1]
                            : (_peekAccent ?: NSColor.controlAccentColor);
  for (NSButton* b in _peekButtons.subviews) {
    b.layer.backgroundColor = fill.CGColor;
    b.contentTintColor = icon;
  }
}

// Closes a Peek the way Arc does: the owner hears at once (the page underneath is usable straight away, Undo
// offered), then the card fades and shrinks away and its window goes.
- (void)dismissPeek {
  if (!_peekMode) {
    [self.window close];
    return;
  }
  if (_dismissing) return;
  _dismissing = YES;
  // ARC doesn't retain self here, and telling the owner lets it drop the last reference: hold on until the window goes.
  LittleWindowController* keep = self;
  NSWindow* w = self.window;
  NSWindow* parent = w.parentWindow;
  w.ignoresMouseEvents = YES;
  [parent removeChildWindow:w];
  if (w.isKeyWindow) [parent makeKeyWindow];
  NSString* url = self.currentURL;
  NSString* title = self.pageTitle;
  LittleWindowClosed done = _onClose;
  _onClose = nil;
  if (done) done(self, url, title, _moved);
  NSView* root = w.contentView;
  NSPoint c = NSMakePoint(NSMidX(_peekCardRect), NSMidY(_peekCardRect));
  CABasicAnimation* fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
  fade.fromValue = @1.0;
  fade.toValue = @0.0;
  CABasicAnimation* shrink = [CABasicAnimation animationWithKeyPath:@"transform"];
  shrink.fromValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
  shrink.toValue = [NSValue valueWithCATransform3D:PeekScaleAbout(kPeekScale, c)];
  CAAnimationGroup* g = [CAAnimationGroup animation];
  g.animations = @[ fade, shrink ];
  g.duration = kPeekFade;
  g.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
  root.layer.opacity = 0;  // where it ends
  [root.layer addAnimation:g forKey:@"peekOut"];
  _peekOut = kPeekFade;
  _peekOutTo = 0;
  _peekOutScale = kPeekScale;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((kPeekFade + 0.05) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    [keep.window close];
  });
}
- (IBAction)splitPeek:(id)sender {
  NSString* url = self.currentURL;
  if (_incognito || !url.length) return;
  _moved = YES;
  if (_onSplit) _onSplit(url);
  [self dismissPeek];
}

- (NSString*)peekCardDescription {
  NSWindow* w = self.window;
  NSView* root = w.contentView;
  CGFloat H = NSHeight(root.bounds);
  NSArray<NSView*>* bs = _peekButtons.subviews;
  NSRect b0 = bs.count ? [bs[0] convertRect:bs[0].bounds toView:root] : NSZeroRect;
  NSRect b1 = bs.count > 1 ? [bs[1] convertRect:bs[1].bounds toView:root] : NSZeroRect;
  NSMutableArray* order = [NSMutableArray array];
  for (NSButton* b in bs)
    [order addObject:b.action == @selector(closeTab:) ? @"close"
                     : b.action == @selector(openInMainWindow:) ? @"tab"
                     : b.action == @selector(splitPeek:) ? @"split" : @"?"];
  NSButton* split = bs.count > 2 ? (NSButton*)bs[2] : nil;
  NSColor* fill = bs.count ? [[NSColor colorWithCGColor:bs[0].layer.backgroundColor] colorUsingColorSpace:NSColorSpace.sRGBColorSpace] : nil;
  NSColor* icon = bs.count ? [((NSButton*)bs[0]).contentTintColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace] : nil;
  NSColor* acc = [_peekAccent colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
  double (^L)(NSColor*) = ^double(NSColor* c) {
    return c ? 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent : -1;
  };
  BOOL white = fill && L(fill) > 0.99 && fill.alphaComponent > 0.99;
  BOOL darkFill = fill && fill.alphaComponent > 0.99 && L(fill) < 0.1 && (!_peekFrame || L(fill) < L(_peekFrame));
  BOOL iconWhite = icon && L(icon) > 0.9;
  BOOL iconAccent = icon && acc && fabs(icon.redComponent - acc.redComponent) < 0.01 &&
                    fabs(icon.greenComponent - acc.greenComponent) < 0.01 && fabs(icon.blueComponent - acc.blueComponent) < 0.01;
  BOOL btnShadow = bs.count == 3;
  for (NSView* b in bs) btnShadow = btnShadow && b.layer.shadowOpacity > 0 && !b.layer.masksToBounds;
  return [NSString stringWithFormat:@" cardX=%.0f cardTop=%.0f cardW=%.0f cardH=%.0f radius=%.0f shadow=%d btns=%lu btnD=%.0f "
                                    @"btnGap=%.0f btnTop=%.0f btnStep=%.0f order=%@ splitTip=%@ btnShadow=%d btnWhite=%d "
                                    @"btnDark=%d iconWhite=%d iconAccent=%d in=%.2f inFrom=%.2f inScale=%.2f",
                                    NSMinX(_webContainer.frame), H - NSMaxY(_webContainer.frame), NSWidth(_webContainer.frame),
                                    NSHeight(_webContainer.frame), _webContainer.layer.cornerRadius,
                                    _peekCard.layer.shadowOpacity > 0 && NSEqualRects(_peekCard.frame, _webContainer.frame),
                                    (unsigned long)bs.count, NSWidth(b0), NSMinX(b0) - NSMaxX(_webContainer.frame),
                                    NSMaxY(_webContainer.frame) - NSMaxY(b0), NSMaxY(b0) - NSMaxY(b1),
                                    [order componentsJoinedByString:@","], split.toolTip ?: @"", btnShadow, white, darkFill,
                                    iconWhite, iconAccent, _peekIn, _peekInFrom, _peekInScale];
}
- (NSString*)peekAnimationDescription {
  return [NSString stringWithFormat:@" out=%.2f outTo=%.2f outScale=%.2f fading=%d key=%d gone=%d", _peekOut, _peekOutTo,
                                    _peekOutScale, _dismissing && self.window.isVisible, self.window.isKeyWindow,
                                    !self.window.isVisible];
}

- (NSString*)peekStyleDescription {  // tests
  return [NSString stringWithFormat:@"peek=%d titlebar=%d radius=%.0f buttons=%lu clear=%d", _peekMode,
                                    !_toolbar.hidden || ![self.window standardWindowButton:NSWindowCloseButton].hidden,
                                    _webContainer.layer.cornerRadius, (unsigned long)_peekButtons.subviews.count,
                                    !self.window.opaque];
}

- (void)cancelOperation:(id)sender { [self dismissPeek]; }
// View > Exit (Esc), as in Arc: closes a Peek (a Peek is key while it's open). A Little Window stays.
- (IBAction)exit:(id)sender {
  if (_peekMode) [self dismissPeek];
}
- (BOOL)validateMenuItem:(NSMenuItem*)mi {
  if (mi.action == @selector(exit:)) return _peekMode && !_dismissing;
  return YES;  // as before it had this method
}
- (IBAction)closeTab:(id)sender { [self dismissPeek]; }  // Cmd+W closes a Peek or Little Window

- (void)pageTitleChanged:(NSString*)title {
  _pageTitle = [title copy];
  if (!_tinted) _titleLabel.stringValue = title;
  self.window.title = _incognito ? [@"Incognito - " stringByAppendingString:title] : title;
}

- (void)pageURLChanged:(NSString*)url {
  if (url.length) _lastURL = [url copy];
  if (_tinted) [self showHost];
}

// Arc's Little Arc: the page as a rounded card inside a frame in the Space's colour; the thin top bar shows the
// site (not the page title) and an "Open in" capsule at the right.
- (void)applySpaceTint:(NSColor*)tint dark:(BOOL)dark {
  if (_incognito || _peekMode || !tint) return;
  _tinted = YES;
  _dark = dark;
  NSWindow* w = self.window;
  w.appearance = [NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
  w.backgroundColor = tint;
  // Arc 1.177: the page flush under the bar, no frame or rounded card (the window's own corners round it).
  NSRect b = w.contentView.bounds;
  _webContainer.frame = NSMakeRect(0, 0, b.size.width, b.size.height - kLittleBar);
  [self paintLittleBar];
  [self showHost];
}
- (void)showHost {
  NSString* host = [NSURL URLWithString:self.currentURL ?: @""].host ?: @"";
  if ([host hasPrefix:@"www."]) host = [host substringFromIndex:4];
  if (host.length) _titleLabel.stringValue = host;
}
- (NSString*)littleStyleDescription {  // tests (V38)
  return [NSString stringWithFormat:@"tinted=%d card=%.0f host=%@ capsule=%d", _tinted, _webContainer.layer.cornerRadius,
                                    _titleLabel.stringValue, !_capsule.hidden && _capsule.layer.cornerRadius > 0];
}

- (NSString*)currentURL {
  if (_browser) {
    std::string u = MainFrameURL(_browser);
    if (!u.empty()) return [NSString stringWithUTF8String:u.c_str()];
  }
  return _lastURL;
}

- (NSString*)pageTitle { return _pageTitle ?: self.currentURL; }

- (void)setSpaceNames:(NSArray<NSString*>*)names {
  if (_incognito) return;
  _spaceNames = [names copy];
  [_spaceMenu removeAllItems];
  [_spaceMenu addItemWithTitle:@""];  // pull-down title slot
  _spaceMenu.itemArray.firstObject.image = [NSImage imageWithSystemSymbolName:@"rectangle.stack" accessibilityDescription:@"Move to Space"];
  for (NSUInteger i = 0; i < names.count; ++i) {
    NSMenuItem* mi = [_spaceMenu.menu addItemWithTitle:[@"Move to " stringByAppendingString:names[i]]
                                                action:@selector(spaceChosen:) keyEquivalent:@""];
    mi.target = self;
    mi.tag = (NSInteger)i;
  }
  _spaceMenu.hidden = YES;  // the capsule's v shows the list (Arc 1.177)
}

- (void)spaceChosen:(NSMenuItem*)sender { [self openInSpaceAtIndex:(NSUInteger)sender.tag]; }

- (void)openInSpaceAtIndex:(NSUInteger)index {
  NSString* url = self.currentURL;
  if (_incognito || !_onMoveToSpace || !url.length || index >= _spaceNames.count) return;
  _moved = YES;
  _onMoveToSpace(url, index);
  [self.window close];
}

- (IBAction)openInMainWindow:(id)sender {
  NSString* url = self.currentURL;
  if (_incognito) return;
  _moved = YES;
  if (_onMove && url.length) _onMove(url);
  [self dismissPeek];  // a Little Window just closes
}

- (void)windowDidBecomeKey:(NSNotification*)notification {
  self.lastUsedAt = [NSDate date];
  [self placeWindowButtons];
}
- (void)windowDidResignKey:(NSNotification*)notification { self.lastUsedAt = [NSDate date]; }

- (void)windowWillClose:(NSNotification*)notification {
  [self.window.parentWindow removeChildWindow:self.window];
  NSString* url = self.currentURL;
  NSString* title = self.pageTitle;
  if (_browser) {
    _browser->GetHost()->CloseBrowser(true);
    _browser = nullptr;
  }
  [_webContainer removeFromSuperview];  // CEF tears down a child browser when its view goes away
  _webContainer = nil;
  LittleWindowClosed done = _onClose;
  _onClose = nil;
  if (done) done(self, url, title, _moved);
}

@end
