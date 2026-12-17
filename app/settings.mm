#import "app/settings.h"
#import "app/arc_alert.h"
#import "app/app_icons.h"
#import "app/downloads.h"
#import "app/main_window.h"
#import "app/arc_max.h"
#include "app/content_blocker.h"
#import "app/filter_lists.h"
#import "app/ad_blockers_window.h"
#import "app/shortcuts.h"
#import "app/autofill.h"
#import "app/updater.h"

NSString* const kSettingAutoArchiveHours = @"autoArchiveThresholdHours";
NSString* const kSettingSearchEngine = @"searchEngine";
NSString* const kSettingPeekPinnedLinks = @"peekPinnedLinks";
NSString* const kSettingPeekShiftClick = @"peekShiftClick";
NSString* const kSettingExternalLinksLittle = @"externalLinksOpenInLittleWindow";
NSString* const kSettingLinksAsTabsMigrated = @"externalLinksAsTabsMigrated";
NSString* const kSettingLittleArchiveHours = @"littleWindowArchiveHours";
NSString* const kSettingShowToolbar = @"showToolbar";
NSString* const kSettingAutoPiP = @"autoPictureInPicture";
NSString* const kSettingCommandPicks = @"commandBarPicks";
NSString* const kSettingSitePermissions = @"sitePermissions";
NSString* const kSettingShowSpaceHeader = @"showSpaceHeader";
NSString* const kSettingFavoritesHintDismissed = @"favoritesHintDismissed";
NSString* const kSettingWarnBeforeQuit = @"warnBeforeQuitting";

void SettingsRegisterDefaults(void) {
  [NSUserDefaults.standardUserDefaults registerDefaults:@{
    kSettingAutoArchiveHours : @12,
    kSettingSearchEngine : @"google",
    kSettingPeekPinnedLinks : @YES,
    kSettingPeekShiftClick : @YES,
    kSettingExternalLinksLittle : @NO,  // Omar, Nov 2026: links from other apps open as a tab in the front window
    kSettingLittleArchiveHours : @6,
    kSettingShowToolbar : @NO,
    kSettingAutoPiP : @YES,
    kSettingSearchSuggestions : @YES,
    kSettingTidyTitles : @YES,
    kSettingCalendar : @NO,
    kSettingTranslateOffer : @YES,
    kSettingLittleHotkey : @YES,
    kSettingLittleModifierClick : @YES,
    kSettingBlockAds : @NO,
    kSettingAdBlockBuiltIn : @YES,
    kSettingSoundEffects : @YES,
    kSettingReorderHaptics : @YES,
    kSettingShowSpaceHeader : @YES,
    kSettingFavoritesHintDismissed : @NO,
    kSettingWarnBeforeQuit : @YES,  // Arc's default
    kSettingSpaceAppearance : @"auto",
    kSettingDeveloperModeLocal : @YES,
    kSettingAppIcon : @"notarc",  // kAppIconBundle
  }];
  [NSUserDefaults.standardUserDefaults registerDefaults:MaxDefaultSettings()];  // Settings > Max (#58, #59)
}

static NSMutableDictionary* g_memorySettings;
void SettingsUseMemoryOnly(void) { g_memorySettings = [NSMutableDictionary dictionary]; }
BOOL SettingsMemoryOnly(void) { return g_memorySettings != nil; }
// What a key reads as when it isn't set in memory. Memory-only (self-test) runs skip the user's saved preferences
// (read through cfprefsd even with CFFIXED_USER_HOME set, so a real "appIcon" or "defaultSpaceAppearance" made checks
// fail) and read only the argument domain (tests' volatile overrides) and the registered defaults.
static id FallbackObject(NSString* key) {
  NSUserDefaults* d = NSUserDefaults.standardUserDefaults;
  if (!g_memorySettings) return [d objectForKey:key];
  return [d volatileDomainForName:NSArgumentDomain][key] ?: [d volatileDomainForName:NSRegistrationDomain][key];
}
void SettingSetBool(NSString* key, BOOL value) {
  if (g_memorySettings) g_memorySettings[key] = @(value);
  else [NSUserDefaults.standardUserDefaults setBool:value forKey:key];
}
id SettingObject(NSString* key) {
  if (g_memorySettings) return g_memorySettings[key];
  return [NSUserDefaults.standardUserDefaults objectForKey:key];
}
void SettingSetObject(NSString* key, id value) {
  if (g_memorySettings) g_memorySettings[key] = value;
  else [NSUserDefaults.standardUserDefaults setObject:value forKey:key];
}
BOOL SettingBool(NSString* key) {
  if (NSNumber* v = g_memorySettings[key]) return v.boolValue;
  if (g_memorySettings) return [FallbackObject(key) respondsToSelector:@selector(boolValue)] && [FallbackObject(key) boolValue];
  return [NSUserDefaults.standardUserDefaults boolForKey:key];
}
double SettingDouble(NSString* key) {
  if (g_memorySettings) {
    id v = g_memorySettings[key] ?: FallbackObject(key);
    return [v respondsToSelector:@selector(doubleValue)] ? [v doubleValue] : 0;
  }
  return [NSUserDefaults.standardUserDefaults doubleForKey:key];
}
id SettingValueOrDefault(NSString* key) { return SettingObject(key) ?: FallbackObject(key); }

static NSArray<NSArray<NSString*>*>* Engines() {
  return @[
    @[ @"google", @"Google", @"https://www.google.com/search?q=" ],
    @[ @"duckduckgo", @"DuckDuckGo", @"https://duckduckgo.com/?q=" ],
    @[ @"bing", @"Bing", @"https://www.bing.com/search?q=" ],
    @[ @"ecosia", @"Ecosia", @"https://www.ecosia.org/search?q=" ],
    @[ @"kagi", @"Kagi", @"https://kagi.com/search?q=" ],
  ];
}

NSString* const kSettingSearchSuggestions = @"searchSuggestions";
NSString* const kSettingTidyTitles = @"tidyTitles";
NSString* const kSettingCalendar = @"calendarNextMeeting";
NSString* const kSettingTranslateOffer = @"translateOffer";
NSString* const kSettingLittleHotkey = @"littleHotkey";
NSString* const kSettingLittleModifierClick = @"littleModifierClick";
NSString* const kSettingBlockAds = @"blockAdsAndTrackers";
NSString* const kSettingSoundEffects = @"soundEffects";
NSString* const kSettingReorderHaptics = @"reorderHaptics";

static NSInteger g_soundsPlayed = 0, g_haptics = 0;

BOOL PlaySoundEffect(NotArcSound sound) {
  if (!SettingBool(kSettingSoundEffects)) return NO;
  if (g_memorySettings) {  // self-test: never make noise
    ++g_soundsPlayed;
    return YES;
  }
  static NSSound* capture;
  if (!capture) {
    NSString* sys = @"/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/";
    capture = [[NSSound alloc] initWithContentsOfFile:[sys stringByAppendingString:@"Screen Capture.aif"] byReference:YES]
                  ?: [NSSound soundNamed:@"Tink"];
  }
  NSSound* s = sound == NotArcSoundCapture ? capture : nil;
  [s stop];
  [s play];
  return YES;
}
NSInteger SoundEffectsPlayedForTest(void) { return g_soundsPlayed; }

void ReorderHaptic(void) {
  if (!SettingBool(kSettingReorderHaptics)) return;
  ++g_haptics;
  if (g_memorySettings) return;
  [NSHapticFeedbackManager.defaultPerformer performFeedbackPattern:NSHapticFeedbackPatternAlignment
                                                   performanceTime:NSHapticFeedbackPerformanceTimeNow];
}
NSInteger ReorderHapticsForTest(void) { return g_haptics; }
NSString* const kSettingAdBlockExceptions = @"adBlockExceptions";

void ApplyContentBlockerSettings(void) {
  content_blocker::SetEnabled(SettingBool(kSettingBlockAds));
  std::vector<std::string> hosts;
  for (id h in SettingObject(kSettingAdBlockExceptions))
    if ([h isKindOfClass:NSString.class]) hosts.push_back(((NSString*)h).UTF8String);
  content_blocker::SetExceptions(hosts);
  content_blocker::SetBuiltInEnabled(SettingBool(kSettingAdBlockBuiltIn));
  [FilterListManager.shared reloadRules];  // parses subscribed lists in the background (only when blocking is on)
  [FilterListManager.shared startDailyRefresh];
}

NSURL* DefaultBrowserAppURL(void) {
  return [NSWorkspace.sharedWorkspace URLForApplicationToOpenURL:[NSURL URLWithString:@"https://example.com"]];
}

BOOL NotArcIsDefaultBrowser(void) {
  NSURL* app = DefaultBrowserAppURL();
  if (!app) return NO;
  NSString* bid = [NSBundle bundleWithURL:app].bundleIdentifier;
  return [bid isEqualToString:NSBundle.mainBundle.bundleIdentifier];
}

void MakeNotArcDefaultBrowser(void (^done)(BOOL ok)) {
  NSURL* me = NSBundle.mainBundle.bundleURL;
  NSWorkspace* ws = NSWorkspace.sharedWorkspace;
  // http first; macOS asks once and applies the choice to https too.
  [ws setDefaultApplicationAtURL:me toOpenURLsWithScheme:@"http" completionHandler:^(NSError* e1) {
    [NSWorkspace.sharedWorkspace setDefaultApplicationAtURL:me toOpenURLsWithScheme:@"https" completionHandler:^(NSError* e2) {
      dispatch_async(dispatch_get_main_queue(), ^{ if (done) done(!e1 && !e2 && NotArcIsDefaultBrowser()); });
    }];
  }];
}

// Translate page (#52): Arc used Chromium's translate bubble, which isn't in CEF. NotArc opens the page through
// Google's page translator into your language; "Show Original" goes back to the page itself.
NSString* TranslateURLFor(NSString* url, NSString* lang) {
  NSURL* u = [NSURL URLWithString:url];
  if (!u.host.length || !([u.scheme isEqualToString:@"http"] || [u.scheme isEqualToString:@"https"])) return nil;
  if (OriginalURLForTranslated(url)) return nil;  // already translated
  NSString* tl = lang.length ? lang : @"en";
  NSURLComponents* c = [NSURLComponents componentsWithString:@"https://translate.google.com/translate"];
  c.queryItems = @[ [NSURLQueryItem queryItemWithName:@"sl" value:@"auto"], [NSURLQueryItem queryItemWithName:@"tl" value:tl],
                    [NSURLQueryItem queryItemWithName:@"u" value:url] ];
  return c.URL.absoluteString;
}

NSString* OriginalURLForTranslated(NSString* url) {
  NSURLComponents* c = [NSURLComponents componentsWithString:url];
  if (!c.host) return nil;
  if ([c.host isEqualToString:@"translate.google.com"]) {
    for (NSURLQueryItem* q in c.queryItems)
      if ([q.name isEqualToString:@"u"] && q.value.length) return q.value;
    return nil;
  }
  // The translator serves pages from <host with dots as dashes>.translate.goog; map back to the real host.
  if ([c.host hasSuffix:@".translate.goog"]) {
    NSString* h = [c.host substringToIndex:c.host.length - @".translate.goog".length];
    h = [[h stringByReplacingOccurrencesOfString:@"--" withString:@"\x01"] stringByReplacingOccurrencesOfString:@"-" withString:@"."];
    h = [h stringByReplacingOccurrencesOfString:@"\x01" withString:@"-"];
    NSMutableArray* keep = [NSMutableArray array];
    for (NSURLQueryItem* q in c.queryItems)
      if (![q.name hasPrefix:@"_x_tr_"]) [keep addObject:q];
    c.host = h;
    c.queryItems = keep.count ? keep : nil;
    return c.URL.absoluteString;
  }
  return nil;
}

NSString* PreferredTranslateLanguage(void) {
  NSString* l = NSLocale.preferredLanguages.firstObject ?: @"en";
  if ([l hasPrefix:@"zh"]) return [l containsString:@"Hant"] || [l containsString:@"TW"] ? @"zh-TW" : @"zh-CN";
  return [l componentsSeparatedByString:@"-"].firstObject;
}

NSString* SuggestURLForQuery(NSString* q) {
  NSDictionary* urls = @{
    @"google" : @"https://suggestqueries.google.com/complete/search?client=firefox&q=",
    @"duckduckgo" : @"https://duckduckgo.com/ac/?type=list&q=",
    @"bing" : @"https://api.bing.com/osjson.aspx?query=",
    @"ecosia" : @"https://ac.ecosia.org/autocomplete?type=list&q=",
    @"kagi" : @"https://kagi.com/api/autosuggest?q=",
  };
  NSString* chosen = [NSUserDefaults.standardUserDefaults stringForKey:kSettingSearchEngine];
  return [(urls[chosen ?: @"google"] ?: urls[@"google"]) stringByAppendingString:q];
}

// ["query", ["s1", "s2", ...], ...] (OpenSearch); also accepts [{"phrase": ...}] lists.
NSArray<NSString*>* ParseSearchSuggestions(NSData* json) {
  if (!json.length) return @[];
  id o = [NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
  NSMutableArray* out = [NSMutableArray array];
  NSArray* list = nil;
  if ([o isKindOfClass:NSArray.class]) {
    NSArray* a = o;
    if (a.count >= 2 && [a[1] isKindOfClass:NSArray.class]) list = a[1];
    else list = a;
  }
  for (id x in list) {
    NSString* s = [x isKindOfClass:NSString.class] ? x
                : ([x isKindOfClass:NSDictionary.class] && [x[@"phrase"] isKindOfClass:NSString.class] ? x[@"phrase"] : nil);
    if (s.length && ![out containsObject:s]) [out addObject:s];
    if (out.count >= 5) break;
  }
  return out;
}

NSString* SearchEngineName(void) {
  NSString* chosen = [NSUserDefaults.standardUserDefaults stringForKey:kSettingSearchEngine];
  for (NSArray<NSString*>* e in Engines())
    if ([e[0] isEqualToString:chosen]) return e[1];
  return Engines()[0][1];
}

NSString* SearchURLForQuery(NSString* q) {
  NSString* chosen = [NSUserDefaults.standardUserDefaults stringForKey:kSettingSearchEngine];
  for (NSArray<NSString*>* e in Engines())
    if ([e[0] isEqualToString:chosen]) return [e[2] stringByAppendingString:q];
  return [Engines()[0][2] stringByAppendingString:q];
}

NSString* const kSettingSpaceAppearance = @"defaultSpaceAppearance";
NSString* const kSettingChromePages = @"chromePages";
NSString* const kSettingPinnedExtensions = @"pinnedExtensions";
NSString* const kSettingDeveloperModeLocal = @"developerModeLocalSites";
NSString* const kSettingDeveloperModeHosts = @"developerModeHosts";

// Memory-only runs keep only what they changed, so fall back to the registered defaults.
static id SettingValue(NSString* key) { return SettingValueOrDefault(key); }

NSString* DefaultSpaceAppearance(void) {
  id v = SettingValue(kSettingSpaceAppearance);
  return [v isEqual:@"light"] || [v isEqual:@"dark"] ? v : @"auto";
}

void SettingsDidChange(void) { [MainWindowController settingsDidChange]; }

#pragma mark Developer Mode (#68)

static NSString* DevHostKey(NSString* host) {
  NSString* h = host.lowercaseString;
  if ([h hasPrefix:@"["] && [h hasSuffix:@"]"] && h.length > 2) h = [h substringWithRange:NSMakeRange(1, h.length - 2)];
  if ([h hasSuffix:@"."]) h = [h substringToIndex:h.length - 1];
  if ([h hasPrefix:@"www."]) h = [h substringFromIndex:4];
  return h;
}

BOOL DeveloperModeIsLocalHost(NSString* host) {
  NSString* h = DevHostKey(host);
  if (!h.length) return NO;
  if ([h isEqualToString:@"localhost"] || [h hasSuffix:@".localhost"] || [h hasSuffix:@".local"]) return YES;
  if ([h isEqualToString:@"::1"] || [h isEqualToString:@"0.0.0.0"]) return YES;
  NSArray* parts = [h componentsSeparatedByString:@"."];
  if (parts.count != 4 || ![parts[0] isEqualToString:@"127"]) return NO;
  NSCharacterSet* nonDigits = NSCharacterSet.decimalDigitCharacterSet.invertedSet;
  for (NSString* p in parts)
    if (!p.length || [p rangeOfCharacterFromSet:nonDigits].location != NSNotFound) return NO;
  return YES;
}

static NSDictionary* DevHosts() {
  id d = SettingValue(kSettingDeveloperModeHosts);
  return [d isKindOfClass:NSDictionary.class] ? d : @{};
}

static BOOL DevDefaultFor(NSString* h) { return SettingBool(kSettingDeveloperModeLocal) && DeveloperModeIsLocalHost(h); }

BOOL DeveloperModeOnForHost(NSString* host) {
  NSString* h = DevHostKey(host);
  if (!h.length) return NO;
  NSNumber* v = DevHosts()[h];
  if ([v isKindOfClass:NSNumber.class]) return v.boolValue;
  return DevDefaultFor(h);
}

BOOL DeveloperModeOnForURL(NSString* url) {
  NSURL* u = url.length ? [NSURL URLWithString:url] : nil;
  if (!([u.scheme isEqualToString:@"http"] || [u.scheme isEqualToString:@"https"])) return NO;
  return DeveloperModeOnForHost(u.host);
}

void SetDeveloperMode(BOOL on, NSString* host) {
  NSString* h = DevHostKey(host);
  if (!h.length) return;
  NSMutableDictionary* d = [DevHosts() mutableCopy];
  if (on == DevDefaultFor(h)) [d removeObjectForKey:h];  // keep only choices that differ from the default
  else d[h] = @(on);
  SettingSetObject(kSettingDeveloperModeHosts, d);
  SettingsDidChange();
}

NSArray<NSString*>* DeveloperModeChosenHosts(void) {
  NSMutableArray* out = [NSMutableArray array];
  [DevHosts() enumerateKeysAndObjectsUsingBlock:^(NSString* k, NSNumber* v, BOOL*) {
    if ([v isKindOfClass:NSNumber.class] && v.boolValue) [out addObject:k];
  }];
  return [out sortedArrayUsingSelector:@selector(compare:)];
}

void ResetDeveloperModeHosts(void) {
  SettingSetObject(kSettingDeveloperModeHosts, @{});
  SettingsDidChange();
}

NSString* SidebarAddressTextForURL(NSString* url) {
  // Arc's own pages read as their whole address, arc://history/ (Chromium's chrome://history/ underneath).
  if ([url.lowercaseString hasPrefix:@"chrome://"]) return [@"arc://" stringByAppendingString:[url substringFromIndex:9]];
  if (DeveloperModeOnForURL(url)) {
    // The whole address with its port; the scheme is left out so host:port stays visible in the narrow pill.
    NSRange r = [url rangeOfString:@"://"];
    return r.location == NSNotFound ? url : [url substringFromIndex:NSMaxRange(r)];
  }
  NSString* host = [NSURL URLWithString:url].host ?: url;
  if ([host hasPrefix:@"www."]) host = [host substringFromIndex:4];
  return host;
}

#pragma mark Warn before quitting

BOOL QuitShouldWarn(id sender) {
  return [sender isKindOfClass:NSMenuItem.class] && SettingBool(kSettingWarnBeforeQuit);
}

ArcAlert* QuitWarningAlert(void) {  // Arc: "Quit Arc?" with Quit (Return), Cancel (Esc), "Quit, and don't ask again"
  ArcAlert* a = [ArcAlert new];
  a.messageText = @"Quit NotArc?";
  [a addButtonWithTitle:@"Quit"];
  [a addButtonWithTitle:@"Cancel"];
  [a addButtonWithTitle:@"Quit, and don\u2019t ask again"];
  return a;
}

#pragma mark Reset settings

static NSArray<NSString*>* ResettableKeys() {
  return @[
    kSettingAutoArchiveHours, kSettingSearchEngine, kSettingPeekPinnedLinks, kSettingPeekShiftClick,
    kSettingExternalLinksLittle, kSettingLittleArchiveHours, kSettingShowToolbar, kSettingAutoPiP,
    kSettingSearchSuggestions, kSettingBlockAds, kSettingSoundEffects, kSettingReorderHaptics, kSettingShowSpaceHeader,
    kSettingDownloadFolder, kSettingChromePages, kSettingSpaceAppearance, kSettingAppIcon, kSettingDeveloperModeLocal,
    kSettingDeveloperModeHosts,
  ];
}

void ResetAllSettings(void) {
  for (NSString* k in ResettableKeys()) {
    if (g_memorySettings) [g_memorySettings removeObjectForKey:k];
    else [NSUserDefaults.standardUserDefaults removeObjectForKey:k];
  }
  ApplyContentBlockerSettings();
  ApplyAppIcon();
  SettingsDidChange();
}

NSDictionary* SettingsMemorySnapshotForTest(void) { return [g_memorySettings copy]; }
void SettingsMemoryRestoreForTest(NSDictionary* snapshot) {
  if (g_memorySettings) g_memorySettings = [snapshot mutableCopy] ?: [NSMutableDictionary dictionary];
}

#pragma mark Settings window

// Arc's "Archive tabs after" pop-up (arc-parity 5, shots/arc/5/settings-auto-archive-menu-light.png): 12 hours
// (default), 24 hours, 7 days, 30 days. A value saved before that isn't one of them (NotArc used to offer 6 hours and
// Never) stays chosen, listed last, so nobody's setting changes silently.
NSArray<NSArray*>* AutoArchiveMenuChoices(double currentHours) {
  NSMutableArray* c = [@[ @[ @"12 hours (default)", @12 ], @[ @"24 hours", @24 ], @[ @"7 days", @(24 * 7) ],
                          @[ @"30 days", @(24 * 30) ] ] mutableCopy];
  for (NSArray* e in c)
    if (fabs([e[1] doubleValue] - currentHours) < 0.01) return c;
  [c addObject:@[ currentHours <= 0 ? @"Never" : [NSString stringWithFormat:@"%g hours", currentHours], @(currentHours) ]];
  return c;
}
static NSArray* LittleArchiveChoices() {
  return @[ @[ @"After 1 hour", @1 ], @[ @"After 6 hours", @6 ], @[ @"After 12 hours", @12 ],
            @[ @"After 24 hours", @24 ], @[ @"Never", @0 ] ];
}

static const CGFloat kPaneWidth = 684;  // Arc 1.177: a 684x650 window (shots/arc/17)
// Every pane gets the same size and scrolls when it's taller (General). NSTabViewController's own window resizing per
// pane left the panes drifting above the window's visible area on each tab switch: Settings looked blank (Nov 18).
static const CGFloat kPaneHeight = 570;
static const CGFloat kWindowWidth = 684, kWindowHeight = 650;
static const CGFloat kPaneMargin = 64, kInner = 684 - 2 * 64;  // Arc: 556 pt groups, 64 pt from each side

@interface SettingsPaneDocument : NSView  // flipped, so a pane starts at the top of its scroll view
@end
@implementation SettingsPaneDocument
- (BOOL)isFlipped { return YES; }
@end

// Visual parity V58: Arc's settings panes are grouped cards of rows (label at the left, switch or control at the
// right, inset hairlines between rows), small section titles above the cards, and flat rounded buttons in Arc's
// PreferencesButton colours. Drawn by NotArc; the values come from Arc 1.169's colour assets.
static BOOL PrefsDark(NSView* v) {
  return [[v.effectiveAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]]
      isEqualToString:NSAppearanceNameDarkAqua];
}

@interface SettingsCardView : NSView  // a rounded group of rows
@end
@implementation SettingsCardView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
  BOOL dark = PrefsDark(self);
  NSBezierPath* p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 0.5, 0.5) xRadius:10 yRadius:10];
  [(dark ? [NSColor colorWithWhite:1 alpha:0.05] : [NSColor colorWithWhite:0 alpha:0.03]) setFill];
  [p fill];
  [(dark ? [NSColor colorWithWhite:1 alpha:0.08] : [NSColor colorWithWhite:0 alpha:0.08]) setStroke];
  p.lineWidth = 1;
  [p stroke];
}
- (void)viewDidChangeEffectiveAppearance { self.needsDisplay = YES; }
@end

@interface SettingsPillView : NSView  // Arc's pill around one line and its button (not a settings group)
@end
@implementation SettingsPillView
- (void)drawRect:(NSRect)dirty {
  BOOL dark = PrefsDark(self);
  NSBezierPath* p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 0.5, 0.5) xRadius:9 yRadius:9];
  [(dark ? [NSColor colorWithWhite:1 alpha:0.06] : NSColor.whiteColor) setFill];
  [p fill];
  [(dark ? [NSColor colorWithWhite:1 alpha:0.1] : [NSColor colorWithWhite:0 alpha:0.1]) setStroke];
  [p stroke];
}
- (void)viewDidChangeEffectiveAppearance { self.needsDisplay = YES; }
@end

@interface SettingsHairline : NSView
@end
@implementation SettingsHairline
- (void)drawRect:(NSRect)dirty {
  [(PrefsDark(self) ? [NSColor colorWithWhite:1 alpha:0.08] : [NSColor colorWithWhite:0 alpha:0.08]) setFill];
  NSRectFill(NSMakeRect(0, 0, NSWidth(self.bounds), 1));
}
- (void)viewDidChangeEffectiveAppearance { self.needsDisplay = YES; }
@end

@interface PrefsButton : NSButton  // Arc's flat settings button
@property(nonatomic) BOOL hovered;
@property(nonatomic) BOOL primary;  // Arc's blue one (Turn On Max, Make Arc your default)
@end
@implementation PrefsButton
- (instancetype)initWithFrame:(NSRect)f {
  if ((self = [super initWithFrame:f])) {
    self.bordered = NO;
    self.font = [NSFont systemFontOfSize:13];
  }
  return self;
}
- (NSSize)intrinsicContentSize {
  NSSize t = [self.title sizeWithAttributes:@{ NSFontAttributeName : self.font }];
  return NSMakeSize(ceil(t.width) + 24, 24);
}
- (void)updateTrackingAreas {
  for (NSTrackingArea* t in self.trackingAreas) [self removeTrackingArea:t];
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                     options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect
                                                       owner:self userInfo:nil]];
  [super updateTrackingAreas];
}
- (void)mouseEntered:(NSEvent*)e { self.hovered = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent*)e { self.hovered = NO; self.needsDisplay = YES; }
- (void)viewDidChangeEffectiveAppearance { self.needsDisplay = YES; }
- (void)drawRect:(NSRect)dirty {
  BOOL dark = PrefsDark(self), down = self.cell.isHighlighted;
  // PreferencesButtonBackgroundColor: dark (0.878,0.875,0.878,0.07), light (0,0,0,0.15 at most; NotArc uses 0.07
  // at rest so the light pane stays calm, 0.15 when pressed).
  CGFloat a = dark ? (down ? 0.16 : self.hovered ? 0.12 : 0.07) : (down ? 0.15 : self.hovered ? 0.1 : 0.06);
  NSColor* face = dark ? [NSColor colorWithSRGBRed:0.878 green:0.875 blue:0.878 alpha:a] : [NSColor colorWithWhite:0 alpha:a];
  if (self.primary)
    face = [NSColor colorWithSRGBRed:0.192 green:0.224 blue:0.945 alpha:down ? 0.8 : self.hovered ? 0.9 : 1];
  [face setFill];
  [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:6 yRadius:6] fill];
  NSColor* fg = self.primary ? NSColor.whiteColor
                : !self.enabled ? NSColor.tertiaryLabelColor
                : dark ? [NSColor colorWithSRGBRed:0.878 green:0.875 blue:0.878 alpha:1]
                       : [NSColor colorWithWhite:0.373 alpha:1];
  NSDictionary* attrs = @{ NSFontAttributeName : self.font, NSForegroundColorAttributeName : fg };
  NSSize t = [self.title sizeWithAttributes:attrs];
  [self.title drawAtPoint:NSMakePoint(round(NSMidX(self.bounds) - t.width / 2), round(NSMidY(self.bounds) - t.height / 2))
           withAttributes:attrs];
}
@end

// Max's banner: Arc's blue band with a wavy lower edge and the name in white.
@interface MaxBannerView : NSView
@end
@implementation MaxBannerView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
  NSRect b = self.bounds;
  NSBezierPath* p = [NSBezierPath bezierPath];
  [p moveToPoint:NSMakePoint(0, 0)];
  [p lineToPoint:NSMakePoint(NSWidth(b), 0)];
  [p lineToPoint:NSMakePoint(NSWidth(b), NSHeight(b) - 6)];
  for (CGFloat x = NSWidth(b); x > 0; x -= 12)
    [p curveToPoint:NSMakePoint(x - 12, NSHeight(b) - 6) controlPoint1:NSMakePoint(x - 3, NSHeight(b))
      controlPoint2:NSMakePoint(x - 9, NSHeight(b))];
  [p closePath];
  [[NSColor colorWithSRGBRed:0.192 green:0.224 blue:0.945 alpha:1] setFill];
  [p fill];
  NSDictionary* a = @{
    NSFontAttributeName : [NSFont systemFontOfSize:44 weight:NSFontWeightHeavy],
    NSForegroundColorAttributeName : NSColor.whiteColor
  };
  NSSize t = [@"Max" sizeWithAttributes:a];
  [@"Max" drawAtPoint:NSMakePoint(round(NSMidX(b) - t.width / 2), round(NSMidY(b) - t.height / 2 - 3)) withAttributes:a];
}
@end

// Icon pane rows: Arc's round radio (blue fill, white ring when chosen).
@interface IconRadio : NSButton
@end
@implementation IconRadio
- (instancetype)initWithFrame:(NSRect)f {
  if ((self = [super initWithFrame:f])) {
    self.bordered = NO;
    self.title = @"";
    [self setButtonType:NSButtonTypeOnOff];
  }
  return self;
}
- (NSSize)intrinsicContentSize { return NSMakeSize(22, 22); }
- (void)drawRect:(NSRect)dirty {
  NSRect r = NSInsetRect(NSMakeRect(0, 0, 22, 22), 1, 1);
  if (self.state == NSControlStateValueOn) {
    [[NSColor colorWithSRGBRed:0.192 green:0.224 blue:0.945 alpha:1] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:r] fill];
    [NSColor.whiteColor setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(r, 6, 6)] fill];
  } else {
    [(PrefsDark(self) ? [NSColor colorWithWhite:1 alpha:0.3] : [NSColor colorWithWhite:0 alpha:0.25]) setStroke];
    NSBezierPath* o = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(r, 0.5, 0.5)];
    o.lineWidth = 1.5;
    [o stroke];
  }
}
@end

// Arc titles its Settings window with the chosen tab's name.
@interface SettingsTabsController : NSTabViewController
@end
@implementation SettingsTabsController
- (void)tabView:(NSTabView*)tv didSelectTabViewItem:(NSTabViewItem*)item {
  [super tabView:tv didSelectTabViewItem:item];
  if (item.label.length) tv.window.title = item.label;
}
@end

@interface SettingsWindowController () <NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate>
@end

@implementation SettingsWindowController {
  NSTabViewController* _tabs;
  NSMutableDictionary<NSString*, NSView*>* _paneViews;  // pane identifier -> the pane itself (inside its scroll view)
  NSPopUpButton* _engine;
  NSPopUpButton* _archive;
  NSPopUpButton* _littleArchive;
  NSPopUpButton* _appearance;
  NSTextField* _folderLabel;
  NSTextField* _defaultLabel;
  NSButton* _defaultButton;
  NSTableView* _profileTable;
  NSArray<NSString*>* _profileDirs;
  NSMutableDictionary<NSString*, NSButton*>* _iconTiles;  // icon name -> its radio in the Icon pane
  NSMutableDictionary<NSString*, NSTextField*>* _iconTags;  // icon name -> its "CURRENT ICON" tag
  NSButton* _maxButton;                                     // Max: Turn On Max / Turn Off Max
  NSMutableDictionary<NSString*, NSSwitch*>* _checks;   // setting key -> switch
  NSTextField* _devSites;
}

+ (instancetype)shared {
  static SettingsWindowController* shared;
  if (!shared) shared = [SettingsWindowController new];
  return shared;
}

static MainWindowController* Browser() { return [MainWindowController mainController]; }

#pragma mark Building blocks

- (NSPopUpButton*)popup:(NSArray*)choices key:(NSString*)key action:(SEL)action {
  NSPopUpButton* p = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
  double current = SettingDouble(key);
  for (NSArray* c in choices) {
    [p addItemWithTitle:c[0]];
    p.lastItem.representedObject = c[1];
    if (fabs([c[1] doubleValue] - current) < 0.01) [p selectItem:p.lastItem];
  }
  p.target = self;
  p.action = action;
  return p;
}

// A switch row: the label at the left, Arc's switch at the right of the card.
- (NSView*)check:(NSString*)title key:(NSString*)key { return [self check:title key:key accessory:nil]; }
- (NSView*)check:(NSString*)title key:(NSString*)key accessory:(NSView*)accessory {
  NSSwitch* sw = [NSSwitch new];
  sw.controlSize = NSControlSizeSmall;
  sw.identifier = key;
  sw.target = self;
  sw.action = @selector(toggled:);
  sw.state = SettingBool(key) ? NSControlStateValueOn : NSControlStateValueOff;
  _checks[key] = sw;
  NSTextField* label = [NSTextField wrappingLabelWithString:title];
  label.font = [NSFont systemFontOfSize:13];
  [label setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
  NSStackView* row = [NSStackView stackViewWithViews:accessory ? @[ label, accessory, sw ] : @[ label, sw ]];
  row.distribution = NSStackViewDistributionFill;
  row.spacing = 12;
  row.identifier = @"settingsSwitchRow";
  return row;
}

- (NSButton*)button:(NSString*)title action:(SEL)action target:(id)target {
  PrefsButton* b = [PrefsButton new];
  b.title = title;
  b.target = target;
  b.action = action;
  return b;
}

- (NSTextField*)note:(NSString*)text {
  NSTextField* f = [NSTextField wrappingLabelWithString:text];
  f.font = [NSFont systemFontOfSize:11];
  f.textColor = NSColor.secondaryLabelColor;
  f.identifier = @"settingsNote";
  return f;
}

- (NSTextField*)heading:(NSString*)text {
  NSTextField* f = [NSTextField labelWithString:text];
  f.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
  f.identifier = @"settingsHeading";
  return f;
}

// Pane layout markers (Arc's panes are untitled groups): end the open card; a line of text outside any card; any
// view placed as it is (two columns, a picture).
- (NSView*)cardBreak {
  NSView* v = [NSView new];
  v.identifier = @"settingsCardBreak";
  return v;
}
- (NSTextField*)intro:(NSString*)text {
  NSTextField* f = [NSTextField wrappingLabelWithString:text];
  f.font = [NSFont systemFontOfSize:12];
  f.textColor = NSColor.secondaryLabelColor;
  f.identifier = @"settingsIntro";
  return f;
}
- (NSTextField*)groupTitle:(NSString*)text {  // a group's caption above it ("Your Data and Settings")
  NSTextField* f = [NSTextField labelWithString:text];
  f.font = [NSFont systemFontOfSize:11];
  f.textColor = NSColor.secondaryLabelColor;
  f.identifier = @"settingsIntro";
  return f;
}
- (NSTextField*)cardText:(NSString*)text {  // words at the top of a card (Links: what Little Arc and Peek are)
  NSTextField* f = [NSTextField wrappingLabelWithString:text];
  f.font = [NSFont systemFontOfSize:12];
  f.textColor = NSColor.secondaryLabelColor;
  return f;
}
// A switch row with Arc's coloured icon square at the left (Advanced).
- (NSView*)check:(NSString*)title key:(NSString*)key symbol:(NSString*)symbol color:(NSColor*)color {
  NSStackView* row = (NSStackView*)[self check:title key:key];
  [row insertArrangedSubview:[self iconSquare:symbol color:color] atIndex:0];
  return row;
}
- (NSImageView*)iconSquare:(NSString*)symbol color:(NSColor*)color {
  NSImageSymbolConfiguration* c = [NSImageSymbolConfiguration configurationWithPointSize:11 weight:NSFontWeightSemibold];
  NSImageView* icon = [NSImageView imageViewWithImage:[[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil]
                                                          imageWithSymbolConfiguration:c]];
  icon.contentTintColor = NSColor.whiteColor;
  icon.wantsLayer = YES;
  icon.layer.backgroundColor = color.CGColor;
  icon.layer.cornerRadius = 5;
  [icon.widthAnchor constraintEqualToConstant:22].active = YES;
  [icon.heightAnchor constraintEqualToConstant:22].active = YES;
  return icon;
}
// A view centred across the pane's width (Arc's default-browser pill, "Start with the basics").
- (NSView*)centered:(NSView*)v {
  NSView* box = [NSView new];
  v.translatesAutoresizingMaskIntoConstraints = NO;
  [box addSubview:v];
  [NSLayoutConstraint activateConstraints:@[
    [box.widthAnchor constraintEqualToConstant:kInner], [v.centerXAnchor constraintEqualToAnchor:box.centerXAnchor],
    [v.topAnchor constraintEqualToAnchor:box.topAnchor], [v.bottomAnchor constraintEqualToAnchor:box.bottomAnchor]
  ]];
  return [self block:box];
}
// Arc's pill: a rounded card around a short line and its button.
- (NSView*)pill:(NSArray<NSView*>*)views {
  NSStackView* row = [NSStackView stackViewWithViews:views];
  row.spacing = 10;
  row.edgeInsets = NSEdgeInsetsMake(6, 14, 6, 6);
  row.translatesAutoresizingMaskIntoConstraints = NO;
  SettingsPillView* card = [SettingsPillView new];
  [card addSubview:row];
  [NSLayoutConstraint activateConstraints:@[
    [row.topAnchor constraintEqualToAnchor:card.topAnchor], [row.bottomAnchor constraintEqualToAnchor:card.bottomAnchor],
    [row.leadingAnchor constraintEqualToAnchor:card.leadingAnchor], [row.trailingAnchor constraintEqualToAnchor:card.trailingAnchor]
  ]];
  return [self centered:card];
}
- (NSView*)block:(NSView*)v {
  v.identifier = @"settingsBlock";
  return v;
}

// Two columns side by side, each a list of rows and cards like a pane's (Arc's Profiles and Shortcuts panes).
- (NSView*)columns:(NSArray<NSView*>*)left width:(CGFloat)leftWidth right:(NSArray<NSView*>*)right {
  const CGFloat inner = kInner, gap = 10;
  NSStackView* l = [self column:left inner:leftWidth];
  NSStackView* r = [self column:right inner:inner - gap - leftWidth];
  NSStackView* both = [NSStackView stackViewWithViews:@[ l, r ]];
  both.alignment = NSLayoutAttributeTop;
  both.spacing = gap;
  return [self block:both];
}

// A wrapping label with a button at the card's right edge (General: "Manage your default search engine...").
- (NSView*)wrapLabeled:(NSString*)title control:(NSView*)control {
  NSTextField* label = [NSTextField wrappingLabelWithString:title];
  label.font = [NSFont systemFontOfSize:13];
  [label setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
  NSStackView* row = [NSStackView stackViewWithViews:@[ label, control ]];
  row.spacing = 16;
  row.distribution = NSStackViewDistributionFill;
  row.identifier = @"settingsSwitchRow";
  return row;
}

// Profiles > Your Data and Settings: a coloured icon, the name, and an arrow; the whole row is the button.
- (NSView*)dataRow:(NSString*)title symbol:(NSString*)symbol color:(NSColor*)color action:(SEL)action {
  NSImageView* icon = [self iconSquare:symbol color:color];
  NSButton* b = [NSButton buttonWithTitle:title target:self action:action];
  b.bordered = NO;
  b.font = [NSFont systemFontOfSize:13];
  b.alignment = NSTextAlignmentLeft;
  NSView* gap = [NSView new];
  [gap setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  NSImageView* arrow = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"arrow.right" accessibilityDescription:nil]];
  arrow.contentTintColor = NSColor.controlAccentColor;
  NSStackView* row = [NSStackView stackViewWithViews:@[ icon, b, gap, arrow ]];
  row.spacing = 10;
  row.identifier = @"settingsSwitchRow";
  return row;
}

- (NSStackView*)row:(NSArray<NSView*>*)views {
  NSStackView* row = [NSStackView stackViewWithViews:views];
  row.spacing = 10;
  return row;
}

// A column of blocks: section titles and intro text outside cards; every other view is a row of the open card (a
// card break or a title ends it); a note sits under the row before it. `inner` is the cards' width.
- (NSStackView*)column:(NSArray<NSView*>*)views inner:(CGFloat)inner {
  const CGFloat rowInset = 14;
  NSMutableArray<NSView*>* blocks = [NSMutableArray array];
  __block NSMutableArray<NSView*>* rows = nil;  // rows of the open card
  void (^flush)(void) = ^{
    if (!rows.count) return;
    NSMutableArray* parts = [NSMutableArray array];
    for (NSUInteger i = 0; i < rows.count; ++i) {
      if (i) {
        SettingsHairline* h = [SettingsHairline new];
        [h.heightAnchor constraintEqualToConstant:1].active = YES;
        [h.widthAnchor constraintEqualToConstant:inner - 2 * rowInset].active = YES;
        [parts addObject:h];
      }
      [parts addObject:rows[i]];
    }
    NSStackView* stack = [NSStackView stackViewWithViews:parts];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 0;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    SettingsCardView* card = [SettingsCardView new];
    card.identifier = @"settingsCard";
    [card addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
      [stack.topAnchor constraintEqualToAnchor:card.topAnchor constant:2],
      [stack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-2],
      [stack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:rowInset],
      [stack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-rowInset],
      [card.widthAnchor constraintEqualToConstant:inner],
    ]];
    [blocks addObject:card];
    rows = nil;
  };
  for (NSView* v in views) {
    NSString* kind = v.identifier;
    if ([kind isEqualToString:@"settingsCardBreak"]) {
      flush();
      continue;
    }
    if ([kind isEqualToString:@"settingsHeading"] || [kind isEqualToString:@"settingsIntro"] ||
        [kind isEqualToString:@"settingsBlock"]) {
      flush();
      if ([v isKindOfClass:NSTextField.class] && ((NSTextField*)v).cell.wraps)
        [v.widthAnchor constraintEqualToConstant:inner].active = YES;
      [blocks addObject:v];
      continue;
    }
    if (!rows) rows = [NSMutableArray array];
    NSStackView* last = (NSStackView*)rows.lastObject;
    if ([kind isEqualToString:@"settingsNote"] && [last.identifier isEqualToString:@"settingsRow"]) {
      [v.widthAnchor constraintEqualToConstant:inner - 2 * rowInset].active = YES;
      [last addArrangedSubview:v];  // under the row it explains
      continue;
    }
    if ([v isKindOfClass:NSTextField.class] && ((NSTextField*)v).cell.wraps)
      [v.widthAnchor constraintEqualToConstant:inner - 2 * rowInset].active = YES;
    if ([kind isEqualToString:@"settingsSwitchRow"])
      [v.widthAnchor constraintEqualToConstant:inner - 2 * rowInset].active = YES;
    NSStackView* row = [NSStackView stackViewWithViews:@[ v ]];
    row.orientation = NSUserInterfaceLayoutOrientationVertical;
    row.alignment = NSLayoutAttributeLeading;
    row.spacing = 4;
    row.edgeInsets = NSEdgeInsetsMake(9, 0, 9, 0);
    row.identifier = @"settingsRow";
    [rows addObject:row];
  }
  flush();
  NSStackView* stack = [NSStackView stackViewWithViews:blocks];
  stack.orientation = NSUserInterfaceLayoutOrientationVertical;
  stack.alignment = NSLayoutAttributeLeading;
  stack.spacing = 8;
  for (NSUInteger i = 0; i + 1 < blocks.count; ++i)  // more room after a card than after a title
    if ([blocks[i] isKindOfClass:SettingsCardView.class]) [stack setCustomSpacing:10 afterView:blocks[i]];
  [stack.widthAnchor constraintEqualToConstant:inner].active = YES;
  return stack;
}

// A pane: a column the window's width, with Arc's margins. A fixed width so every pane lines up.
- (NSView*)pane:(NSArray<NSView*>*)views {
  NSStackView* stack = [self column:views inner:kInner];
  for (NSLayoutConstraint* c in stack.constraints)
    if (c.firstAttribute == NSLayoutAttributeWidth && c.firstItem == stack && !c.secondItem) c.active = NO;
  stack.edgeInsets = NSEdgeInsetsMake(20, kPaneMargin, 24, kPaneMargin);
  [stack.widthAnchor constraintEqualToConstant:kPaneWidth].active = YES;
  return stack;
}

- (void)addPane:(NSString*)identifier title:(NSString*)title symbol:(NSString*)sfSymbol view:(NSView*)view {
  NSViewController* vc = [NSViewController new];
  [view layoutSubtreeIfNeeded];
  NSSize fit = view.fittingSize;
  SettingsPaneDocument* doc = [[SettingsPaneDocument alloc] initWithFrame:NSMakeRect(0, 0, kPaneWidth, MAX(fit.height, kPaneHeight))];
  view.translatesAutoresizingMaskIntoConstraints = NO;
  [doc addSubview:view];
  [NSLayoutConstraint activateConstraints:@[
    [view.topAnchor constraintEqualToAnchor:doc.topAnchor], [view.leadingAnchor constraintEqualToAnchor:doc.leadingAnchor],
    [view.widthAnchor constraintEqualToConstant:kPaneWidth]
  ]];
  NSScrollView* scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, kPaneWidth, kPaneHeight)];
  scroll.hasVerticalScroller = fit.height > kPaneHeight;
  scroll.autohidesScrollers = YES;
  scroll.drawsBackground = NO;
  scroll.borderType = NSNoBorder;
  scroll.documentView = doc;
  [doc scrollPoint:NSZeroPoint];
  if (!_paneViews) _paneViews = [NSMutableDictionary dictionary];
  _paneViews[identifier] = view;
  vc.view = scroll;
  vc.title = title;
  vc.preferredContentSize = NSMakeSize(kPaneWidth, kPaneHeight);
  NSTabViewItem* item = [NSTabViewItem tabViewItemWithViewController:vc];
  item.identifier = identifier;
  item.label = title;
  item.image = [sfSymbol isEqualToString:@"app"] ? NSApp.applicationIconImage
                                                 : [NSImage imageWithSystemSymbolName:sfSymbol accessibilityDescription:title];
  [_tabs addTabViewItem:item];
}

// The panes, in Arc's toolbar order (Arc 1.177): its first tab (Arc's account, here NotArc itself: default browser,
// version, updates), General, Profiles, Max, Links, Shortcuts, Icon, Advanced. NotArc's own settings that Arc keeps
// elsewhere (Space appearance, Calendar, Translate, ad blocking, Developer Mode) sit in cards of their own.
- (void)buildPanes {
  _checks = [NSMutableDictionary dictionary];
  [self addPane:@"notarc" title:@"NotArc" symbol:@"app" view:[self notarcPane]];
  [self addPane:@"general" title:@"General" symbol:@"gearshape" view:[self generalPane]];
  [self addPane:@"profiles" title:@"Profiles" symbol:@"person.crop.circle" view:[self profilesPane]];
  [self addPane:@"max" title:@"Max" symbol:@"sparkles" view:[self maxPane]];  // #58, #59
  [self addPane:@"links" title:@"Links" symbol:@"macwindow.on.rectangle" view:[self linksPane]];
  [self addPane:@"shortcuts" title:@"Shortcuts" symbol:@"keyboard" view:[self shortcutsPane]];
  [self addPane:@"icon" title:@"Icon" symbol:@"app.badge" view:[self iconPane]];
  [self addPane:@"advanced" title:@"Advanced" symbol:@"slider.horizontal.3" view:[self advancedPane]];
}

- (instancetype)init {
  NSTabViewController* tabs = [SettingsTabsController new];
  tabs.tabStyle = NSTabViewControllerTabStyleToolbar;
  tabs.transitionOptions = NSViewControllerTransitionCrossfade | NSViewControllerTransitionAllowUserInteraction;
  NSWindow* w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, kPaneWidth, kPaneHeight)
                                            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                              backing:NSBackingStoreBuffered
                                                defer:YES];
  w.toolbarStyle = NSWindowToolbarStylePreference;
  w.releasedWhenClosed = NO;
  self = [super initWithWindow:w];
  if (!self) return nil;
  _tabs = tabs;
  w.delegate = self;  // refresh the default-browser line and the profile list whenever Settings comes forward
  [DownloadManager shared];  // registers the folder default
  [self buildPanes];
  w.contentViewController = tabs;  // after the panes exist, so the toolbar is built with all of them
  [self selectPane:@"general"];
  [w center];
  return self;
}

// Arc's size, whichever pane is chosen (NSTabViewController sizes the window to the pane otherwise).
- (void)fitWindow {
  NSRect f = self.window.frame;
  if (NSWidth(f) == kWindowWidth && NSHeight(f) == kWindowHeight) return;
  [self.window setFrame:NSMakeRect(NSMinX(f), NSMaxY(f) - kWindowHeight, kWindowWidth, kWindowHeight) display:NO];
}

- (void)showWindow:(id)sender {
  [self fitWindow];
  [super showWindow:sender];
}

- (void)windowDidBecomeKey:(NSNotification*)n {
  [self refreshDefaultBrowser];
  [self refreshProfiles];
  [self refreshDeveloperSites];
}

- (NSArray<NSString*>*)paneIdentifiers {
  NSMutableArray* out = [NSMutableArray array];
  for (NSTabViewItem* i in _tabs.tabViewItems) [out addObject:i.identifier];
  return out;
}

- (NSArray<NSString*>*)paneLabels {
  NSMutableArray* out = [NSMutableArray array];
  for (NSTabViewItem* i in _tabs.tabViewItems) [out addObject:i.label];
  return out;
}

static void WalkViews(NSView* v, void (^f)(NSView*)) {
  f(v);
  NSArray* kids = [v isKindOfClass:NSStackView.class] ? ((NSStackView*)v).arrangedSubviews : v.subviews;
  for (NSView* c in kids) WalkViews(c, f);
  if ([v isKindOfClass:NSStackView.class])  // anything added outside the stack's arrangement
    for (NSView* c in v.subviews)
      if (![kids containsObject:c]) WalkViews(c, f);
}

- (NSArray<NSString*>*)textsOfPane:(NSString*)identifier {
  NSMutableArray* out = [NSMutableArray array];
  NSView* pane = _paneViews[identifier];
  if (pane) WalkViews(pane, ^(NSView* v) {
    NSString* t = [v isKindOfClass:NSTextField.class] ? ((NSTextField*)v).stringValue
                  : [v isKindOfClass:NSPopUpButton.class] ? nil
                  : [v isKindOfClass:NSButton.class] ? ((NSButton*)v).title : nil;
    if (t.length) [out addObject:t];
  });
  return out;
}

- (NSArray<NSString*>*)headingsOfPane:(NSString*)identifier {
  NSMutableArray* out = [NSMutableArray array];
  NSView* pane = _paneViews[identifier];
  if (pane) WalkViews(pane, ^(NSView* v) {
    if ([v.identifier isEqual:@"settingsHeading"]) [out addObject:((NSTextField*)v).stringValue];
  });
  return out;
}

- (NSButton*)buttonTitled:(NSString*)title inPane:(NSString*)identifier {
  __block NSButton* found = nil;
  NSView* pane = _paneViews[identifier];
  if (pane) WalkViews(pane, ^(NSView* v) {
    if (!found && [v isKindOfClass:NSButton.class] && [((NSButton*)v).title isEqual:title]) found = (NSButton*)v;
  });
  return found;
}

- (NSTabViewItem*)paneItem:(NSString*)identifier {
  for (NSTabViewItem* i in _tabs.tabViewItems)
    if ([i.identifier isEqual:identifier]) return i;
  return nil;
}

- (void)selectPane:(NSString*)identifier {
  NSTabViewItem* item = [self paneItem:identifier];
  if (item) _tabs.selectedTabViewItemIndex = [_tabs.tabViewItems indexOfObject:item];
  if (item) self.window.title = item.label;
  [self fitWindow];
}

- (NSString*)selectedPane {
  NSInteger i = _tabs.selectedTabViewItemIndex;
  return i >= 0 && i < (NSInteger)_tabs.tabViewItems.count ? _tabs.tabViewItems[i].identifier : nil;
}

- (NSView*)viewOfPane:(NSString*)identifier { return _paneViews[identifier]; }

- (BOOL)writePaneSnapshotsTo:(NSString*)folder {  // <pane>.png (light) and <pane>-dark.png, on the window background
  BOOL ok = YES;
  for (NSTabViewItem* item in _tabs.tabViewItems) {
    NSView* v = _paneViews[item.identifier];
    for (NSString* mode in @[ @"", @"-dark" ]) {
      v.appearance = [NSAppearance appearanceNamed:mode.length ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
      [v setFrameSize:v.fittingSize];
      [v layoutSubtreeIfNeeded];
      NSBitmapImageRep* rep = [v bitmapImageRepForCachingDisplayInRect:v.bounds];
      [v.appearance performAsCurrentDrawingAppearance:^{
        NSGraphicsContext* g = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext = g;
        [NSColor.windowBackgroundColor setFill];
        NSRectFill(v.bounds);
        [NSGraphicsContext restoreGraphicsState];
      }];
      [v cacheDisplayInRect:v.bounds toBitmapImageRep:rep];
      NSString* path = [folder stringByAppendingPathComponent:[NSString stringWithFormat:@"%@%@.png", item.identifier, mode]];
      ok = [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES] && ok;
    }
    v.appearance = nil;
  }
  return ok;
}

- (NSString*)shownPaneReport:(NSString*)shotPath {
  NSWindow* win = self.window;
  NSView* content = win.contentView;
  [content layoutSubtreeIfNeeded];
  NSView* pane = [self viewOfPane:self.selectedPane];
  __block int texts = 0, controls = 0;
  __block void (^walk)(NSView*) = nil;
  void (^visit)(NSView*) = ^(NSView* v) {
    if (v.isHiddenOrHasHiddenAncestor || v.alphaValue < 0.05) return;
    NSRect r = NSIntersectionRect([v convertRect:v.bounds toView:content], content.bounds);
    if (v.window == win && r.size.width >= 4 && r.size.height >= 4) {
      if ([v isKindOfClass:NSTextField.class] && ((NSTextField*)v).stringValue.length) ++texts;
      else if ([v isKindOfClass:NSControl.class]) ++controls;
    }
    for (NSView* c in v.subviews) walk(c);
  };
  walk = visit;
  if (pane) walk(pane);
  walk = nil;
  // Draw the whole content view the way the window does and count pixels that differ from its background.
  NSView* frameView = content.superview ?: content;  // draws the window background too
  NSRect area = [content convertRect:content.bounds toView:frameView];
  NSBitmapImageRep* rep = [frameView bitmapImageRepForCachingDisplayInRect:area];
  [frameView cacheDisplayInRect:area toBitmapImageRep:rep];
  NSInteger ink = 0;
  NSColor* bg = [[rep colorAtX:2 y:rep.pixelsHigh - 3] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
  NSInteger top = (NSInteger)(rep.pixelsHigh * 0.12);  // below the toolbar tabs
  for (NSInteger y = top; y < rep.pixelsHigh; y += 2)
    for (NSInteger x = 0; x < rep.pixelsWide; x += 2) {
      NSColor* c = [[rep colorAtX:x y:y] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
      if (fabs(c.redComponent - bg.redComponent) + fabs(c.greenComponent - bg.greenComponent) + fabs(c.blueComponent - bg.blueComponent) > 0.25) ++ink;
    }
  if (shotPath.length) [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:shotPath atomically:YES];
  NSSize fit = pane.fittingSize;
  NSRect inContent = [pane convertRect:pane.bounds toView:content];
  double topGap = content.isFlipped ? NSMinY(inContent) : content.bounds.size.height - NSMaxY(inContent);
  return [NSString stringWithFormat:@"pane=%@ win=%.0fx%.0f content=%.0fx%.0f topGap=%.0f origin=%.0f,%.0f view=%.0fx%.0f fit=%.0fx%.0f inWindow=%d texts=%d controls=%d ink=%ld",
                                    self.selectedPane, win.frame.size.width, win.frame.size.height, content.bounds.size.width,
                                    content.bounds.size.height, topGap, [pane convertPoint:NSZeroPoint toView:content].x, [pane convertPoint:NSZeroPoint toView:content].y, pane.frame.size.width, pane.frame.size.height, fit.width, fit.height,
                                    pane.window == win, texts, controls, (long)ink];
}

#pragma mark General

// Default Browser (#69): shows which app opens links now, and a button that asks macOS to make it NotArc.
- (NSView*)defaultBrowserRow {
  _defaultLabel = [NSTextField labelWithString:@""];
  _defaultButton = [self button:@"Make NotArc my default browser" action:@selector(makeDefault:) target:self];
  ((PrefsButton*)_defaultButton).primary = YES;  // Arc's blue button
  [self refreshDefaultBrowser];
  // The choice can change outside NotArc (macOS's own prompt, System Settings > Desktop & Dock): re-read on coming back.
  [NSNotificationCenter.defaultCenter removeObserver:self name:NSApplicationDidBecomeActiveNotification object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refreshDefaultBrowser)
                                             name:NSApplicationDidBecomeActiveNotification object:nil];
  return [self row:@[ _defaultLabel, _defaultButton ]];
}

- (void)refreshDefaultBrowser {
  BOOL mine = NotArcIsDefaultBrowser();
  NSURL* app = DefaultBrowserAppURL();
  NSString* name = app ? [NSFileManager.defaultManager displayNameAtPath:app.path].stringByDeletingPathExtension : @"another app";
  _defaultLabel.stringValue = mine ? @"NotArc is your default browser."
                                    : [NSString stringWithFormat:@"NotArc isn't your default browser. Links open in %@.", name];
  _defaultButton.hidden = mine;
}

- (void)makeDefault:(id)sender {
  __weak SettingsWindowController* weakSelf = self;
  MakeNotArcDefaultBrowser(^(BOOL ok) { [weakSelf refreshDefaultBrowser]; });
}

- (NSString*)defaultBrowserButtonTitle {  // tests
  if (!_defaultButton) [self defaultBrowserRow];
  return _defaultButton.title;
}

- (BOOL)defaultBrowserRowConsistent {  // tests
  if (!_defaultLabel) [self defaultBrowserRow];
  return _defaultButton.hidden == NotArcIsDefaultBrowser() && _defaultLabel.stringValue.length > 0;
}

- (BOOL)hasCheckboxForKey:(NSString*)key { return [self checkboxForSetting:key] != nil; }  // tests

// Arc's first tab is its account; NotArc's is NotArc itself: the default-browser line on top, then the app (icon,
// name, version) beside its updates.
- (NSView*)notarcPane {
  NSDictionary* info = NSBundle.mainBundle.infoDictionary;
  NSImageView* icon = [NSImageView imageViewWithImage:NSApp.applicationIconImage];
  [icon.widthAnchor constraintEqualToConstant:96].active = YES;
  [icon.heightAnchor constraintEqualToConstant:96].active = YES;
  NSTextField* name = [NSTextField labelWithString:@"NotArc"];
  name.font = [NSFont systemFontOfSize:20 weight:NSFontWeightSemibold];
  NSTextField* tagline = [NSTextField labelWithString:@"Arc's look and feel, kept alive."];
  tagline.textColor = NSColor.secondaryLabelColor;
  NSStackView* app = [NSStackView stackViewWithViews:@[ icon, name, tagline ]];
  app.orientation = NSUserInterfaceLayoutOrientationVertical;
  app.spacing = 8;
  app.edgeInsets = NSEdgeInsetsMake(18, 0, 18, 0);
  NSString* version = [NSString stringWithFormat:@"%@ (%@)", info[@"CFBundleShortVersionString"] ?: @"",
                                                 info[@"CFBundleVersion"] ?: @""];
  NSTextField* v = [NSTextField labelWithString:version];
  v.textColor = NSColor.secondaryLabelColor;
  [self defaultBrowserRow];
  return [self pane:@[
    [self pill:@[ _defaultLabel, _defaultButton ]],
    [self columns:@[ app ] width:205
            right:@[
              [self labeled:@"Version" control:v],
              [self labeled:@"Updates" control:[self button:@"Check for Updates\u2026" action:@selector(checkForUpdates:)
                                                     target:nil]],
              [self check:@"Check for updates automatically" key:kSettingCheckForUpdates],
              [self cardBreak],
              [self labeled:@"Release notes" control:[self button:@"What's New\u2026" action:@selector(showReleaseNotes:)
                                                           target:nil]],
            ]],
  ]];
}

- (NSView*)generalPane {
  _archive = [self popup:AutoArchiveMenuChoices(SettingDouble(kSettingAutoArchiveHours)) key:kSettingAutoArchiveHours
                  action:@selector(archiveChanged:)];
  return [self pane:@[
    [self check:@"Warn before quitting" key:kSettingWarnBeforeQuit],
    [self labeled:@"Archive tabs after" control:_archive],  // Arc's words
    [self note:@"Pinned tabs, Favorites and sites in Developer Mode are never archived. Archived tabs stay searchable in the Archive (Cmd+Y)."],
    [self cardBreak],
    [self labeled:@"Previews" control:[self button:@"Previews Settings\u2026" action:@selector(showLinksPane:) target:self]],
    [self wrapLabeled:@"Manage your default search engine, Auto-Archive, and downloads in Profile Settings."
              control:[self button:@"Profile Settings\u2026" action:@selector(showProfilesPane:) target:self]],
    [self cardBreak],
    [self check:@"Tidy tab titles when pinning" key:kSettingTidyTitles],
    [self spaceAppearanceRow],
    [self note:@"For every Space that uses the default. A Space can pick its own in its theme picker."],
    [self cardBreak],
    [self check:@"Show my next meeting from Calendar in the sidebar" key:kSettingCalendar],
    [self check:@"Offer to translate pages in other languages" key:kSettingTranslateOffer],
    [self check:@"Block ads & trackers" key:kSettingBlockAds
         accessory:[self button:@"Manage..." action:@selector(showManageAdBlockers:) target:self]],
  ]];
}

- (void)showLinksPane:(id)sender { [self selectPane:@"links"]; }
- (void)showProfilesPane:(id)sender { [self selectPane:@"profiles"]; }

// "Label ........ control": a row with the control at the card's right edge.
- (NSView*)labeled:(NSString*)title control:(NSView*)control {
  NSTextField* label = [NSTextField labelWithString:title];
  label.font = [NSFont systemFontOfSize:13];
  NSView* gap = [NSView new];
  [gap setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  NSStackView* row = [NSStackView stackViewWithViews:@[ label, gap, control ]];
  row.spacing = 10;
  row.identifier = @"settingsSwitchRow";  // full card width, like a switch row
  return row;
}

- (void)chooseFolder:(id)sender {
  NSOpenPanel* panel = [NSOpenPanel openPanel];
  panel.canChooseDirectories = YES;
  panel.canChooseFiles = NO;
  panel.canCreateDirectories = YES;
  panel.prompt = @"Choose";
  if ([panel runModal] != NSModalResponseOK || !panel.URL) return;
  [NSUserDefaults.standardUserDefaults setObject:panel.URL.path forKey:kSettingDownloadFolder];
  _folderLabel.stringValue = panel.URL.path.stringByAbbreviatingWithTildeInPath;
}

- (void)showManageAdBlockers:(id)sender { [ManageAdBlockersWindowController.shared showWindow:sender]; }

- (void)toggled:(NSControl*)sender {
  SettingSetBool(sender.identifier, [(NSSwitch*)sender state] == NSControlStateValueOn);
  if ([sender.identifier isEqualToString:kSettingBlockAds]) {
    ApplyContentBlockerSettings();
    [NSNotificationCenter.defaultCenter postNotificationName:FilterListsDidChangeNotification object:nil];
  }
  if ([sender.identifier isEqualToString:kSettingDeveloperModeLocal]) SettingsDidChange();
  if ([sender.identifier isEqualToString:kSettingMaxEnabled]) [self refreshMaxFeatures];
}
- (void)engineChanged:(NSPopUpButton*)sender {
  [NSUserDefaults.standardUserDefaults setObject:sender.selectedItem.representedObject forKey:kSettingSearchEngine];
}
- (void)archiveChanged:(NSPopUpButton*)sender {
  [NSUserDefaults.standardUserDefaults setObject:sender.selectedItem.representedObject forKey:kSettingAutoArchiveHours];
}
- (void)littleArchiveChanged:(NSPopUpButton*)sender {
  [NSUserDefaults.standardUserDefaults setObject:sender.selectedItem.representedObject
                                          forKey:kSettingLittleArchiveHours];
}

#pragma mark Profiles

// Arc's Profiles pane: its words on top; the profile list at the left; search, downloads and "Your Data and
// Settings" at the right.
- (NSView*)profilesPane {
  _profileTable = [NSTableView new];
  for (NSArray* c in @[ @[ @"name", @"Profile", @90 ], @[ @"spaces", @"Spaces", @120 ] ]) {
    NSTableColumn* col = [[NSTableColumn alloc] initWithIdentifier:c[0]];
    col.title = c[1];
    col.width = [c[2] doubleValue];
    [_profileTable addTableColumn:col];
  }
  _profileTable.headerView = nil;
  _profileTable.usesAlternatingRowBackgroundColors = NO;
  _profileTable.backgroundColor = NSColor.clearColor;
  _profileTable.style = NSTableViewStylePlain;
  _profileTable.rowHeight = 26;
  _profileTable.dataSource = self;
  _profileTable.delegate = self;
  _profileTable.target = self;
  _profileTable.doubleAction = @selector(renameProfile:);
  NSScrollView* scroll = [NSScrollView new];
  scroll.documentView = _profileTable;
  scroll.hasVerticalScroller = YES;
  scroll.borderType = NSNoBorder;
  scroll.drawsBackground = NO;
  [scroll.widthAnchor constraintEqualToConstant:205 - 28].active = YES;
  [scroll.heightAnchor constraintEqualToConstant:300].active = YES;
  NSTextField* listTitle = [NSTextField labelWithString:@"Your Profiles"];
  listTitle.font = [NSFont systemFontOfSize:11];
  listTitle.textColor = NSColor.secondaryLabelColor;
  NSButton* add = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"plus" accessibilityDescription:@"New Profile"]
                                     target:self action:@selector(newProfile:)];
  NSButton* edit = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"square.and.pencil"
                                                     accessibilityDescription:@"Rename Profile"]
                                      target:self action:@selector(renameProfile:)];
  for (NSButton* b in @[ add, edit ]) {
    b.bordered = NO;
    b.contentTintColor = NSColor.secondaryLabelColor;
  }
  add.toolTip = @"New Profile...";
  edit.toolTip = @"Rename...";
  [self refreshProfiles];

  _engine = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
  NSString* chosen = [NSUserDefaults.standardUserDefaults stringForKey:kSettingSearchEngine];
  for (NSArray<NSString*>* e in Engines()) {
    [_engine addItemWithTitle:e[1]];
    _engine.lastItem.representedObject = e[0];
    if ([e[0] isEqualToString:chosen]) [_engine selectItem:_engine.lastItem];
  }
  _engine.target = self;
  _engine.action = @selector(engineChanged:);
  _folderLabel = [NSTextField labelWithString:[NSUserDefaults.standardUserDefaults stringForKey:kSettingDownloadFolder]
                                                  .stringByAbbreviatingWithTildeInPath ?: @""];
  _folderLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
  _folderLabel.textColor = NSColor.secondaryLabelColor;
  [_folderLabel.widthAnchor constraintLessThanOrEqualToConstant:150].active = YES;
  NSButton* choose = [self button:@"Change..." action:@selector(chooseFolder:) target:self];

  return [self pane:@[
    [self intro:@"Profiles help keep your data separate across Spaces, like history, logins, cookies, and extensions. "
                @"You can use any Profile across one or more Spaces."],
    [self columns:@[
      listTitle,
      scroll,
      [self row:@[ add, edit ]],
      [self intro:@"Each Space belongs to a profile, with its own logins, history and Favorites. To move a Space to "
                  @"another profile, use its menu (Space name > Profile)."],
    ]
            width:205
            right:@[
              [self labeled:@"Search engine" control:_engine],
              [self check:@"Include search engine suggestions" key:kSettingSearchSuggestions],
              [self cardBreak],
              [self labeled:@"Download location" control:[self row:@[ _folderLabel, choose ]]],
              [self groupTitle:@"Your Data and Settings"],
              [self dataRow:@"Privacy and Security" symbol:@"lock.fill" color:NSColor.systemBlueColor
                     action:@selector(openSiteSettingsPage:)],
              [self dataRow:@"Passwords" symbol:@"key.fill" color:NSColor.systemGreenColor action:@selector(openPasswords:)],
              [self dataRow:@"Credit Cards" symbol:@"creditcard.fill" color:NSColor.systemYellowColor
                     action:@selector(openCards:)],
              [self dataRow:@"Notifications" symbol:@"bell.fill" color:NSColor.systemOrangeColor
                     action:@selector(openNotificationsPage:)],
              [self dataRow:@"Clear Browsing Data" symbol:@"trash.fill" color:NSColor.systemRedColor
                     action:@selector(clearBrowsingData:)],
              [self groupTitle:@"Import from Arc"],
              [self button:@"Import Everything from Arc..." action:@selector(importEverythingFromArcMenu:) target:nil],
              [self note:@"Copies Arc's logins (so you stay signed in), history, extensions, saved passwords, addresses "
                         @"and cards into the matching profiles. Safe to run again: it brings Arc's latest logins and "
                         @"adds nothing twice."],
            ]],
  ]];
}

- (void)openSiteSettingsPage:(id)sender { [Browser() openInNewTab:@"chrome://settings/content/all"]; }
- (void)openNotificationsPage:(id)sender { [Browser() openInNewTab:@"chrome://settings/content/notifications"]; }
- (void)openPasswords:(id)sender { [Browser() showPasswords:nil]; }
- (void)openCards:(id)sender {
  [Browser() showPasswords:nil];
  [PasswordsWindowController shared].section = 2;  // Passwords, Addresses, Cards
}

- (void)refreshProfiles {
  _profileDirs = [Browser() profileDirectories] ?: @[];
  [_profileTable reloadData];
}

- (NSString*)spacesOfProfile:(NSString*)dir {
  NSMutableArray* names = [NSMutableArray array];
  for (ArcSpace* s in [Browser() spaces])
    if ([s.profileDirectory isEqualToString:dir]) [names addObject:s.title.length ? s.title : @"Space"];
  return names.count ? [names componentsJoinedByString:@", "] : @"No Spaces";
}

- (NSInteger)numberOfRowsInTableView:(NSTableView*)tv { return _profileDirs.count; }

- (NSView*)tableView:(NSTableView*)tv viewForTableColumn:(NSTableColumn*)col row:(NSInteger)row {
  NSString* dir = _profileDirs[row];
  BOOL name = [col.identifier isEqualToString:@"name"];
  NSTextField* f = [NSTextField labelWithString:name ? [Browser() nameOfProfile:dir] : [self spacesOfProfile:dir]];
  f.lineBreakMode = NSLineBreakByTruncatingTail;
  if (!name) f.textColor = NSColor.secondaryLabelColor;
  return f;
}

- (NSArray<NSString*>*)profileRows {
  [self refreshProfiles];
  NSMutableArray* out = [NSMutableArray array];
  for (NSString* dir in _profileDirs)
    [out addObject:[NSString stringWithFormat:@"%@: %@", [Browser() nameOfProfile:dir], [self spacesOfProfile:dir]]];
  return out;
}

- (NSString*)askForName:(NSString*)title initial:(NSString*)initial {
  ArcAlert* a = [ArcAlert new];
  a.messageText = title;
  NSTextField* field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)];
  field.stringValue = initial ?: @"";
  a.accessoryView = field;
  [a addButtonWithTitle:@"OK"];
  [a addButtonWithTitle:@"Cancel"];
  a.window.initialFirstResponder = field;
  if ([a runModal] != NSAlertFirstButtonReturn) return nil;
  return [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
}

- (NSString*)createProfileNamed:(NSString*)name {
  if (!name.length || !Browser()) return nil;
  NSString* dir = [Browser() createProfileNamed:name];
  [self refreshProfiles];
  NSUInteger row = [_profileDirs indexOfObject:dir];
  if (row != NSNotFound) [_profileTable selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
  return dir;
}

- (BOOL)renameProfileAtRow:(NSInteger)row to:(NSString*)name {
  if (row < 0 || row >= (NSInteger)_profileDirs.count || !name.length) return NO;
  [Browser() renameProfile:_profileDirs[row] to:name];
  [self refreshProfiles];
  return YES;
}

- (IBAction)newProfile:(id)sender {
  NSString* name = [self askForName:@"New Profile" initial:@""];
  if (name.length) [self createProfileNamed:name];
}

- (IBAction)renameProfile:(id)sender {
  NSInteger row = _profileTable.clickedRow >= 0 ? _profileTable.clickedRow : _profileTable.selectedRow;
  if (row < 0 || row >= (NSInteger)_profileDirs.count) {
    NSBeep();
    return;
  }
  NSString* name = [self askForName:@"Rename Profile" initial:[Browser() nameOfProfile:_profileDirs[row]]];
  if (name.length) [self renameProfileAtRow:row to:name];
}

#pragma mark Icon

// Arc's Icon pane: one card, one row per icon (radio, a preview, the name in bold).
- (NSView*)iconRow:(NSString*)name {
  IconRadio* radio = [IconRadio new];
  radio.identifier = name;
  radio.target = self;
  radio.action = @selector(iconClicked:);
  NSButton* preview = [NSButton buttonWithImage:AppIconImage(name) target:self action:@selector(iconClicked:)];
  preview.identifier = name;
  preview.bordered = NO;
  preview.imageScaling = NSImageScaleProportionallyUpOrDown;
  [preview.widthAnchor constraintEqualToConstant:54].active = YES;
  [preview.heightAnchor constraintEqualToConstant:54].active = YES;
  NSTextField* label = [NSTextField labelWithString:AppIconTitle(name)];
  label.font = [NSFont systemFontOfSize:13 weight:NSFontWeightBold];
  NSTextField* tag = [NSTextField labelWithString:@""];  // Arc: "CURRENT ICON" under the chosen one's name
  tag.font = [NSFont systemFontOfSize:10 weight:NSFontWeightSemibold];
  tag.textColor = NSColor.secondaryLabelColor;
  NSStackView* words = [NSStackView stackViewWithViews:@[ label, tag ]];
  words.orientation = NSUserInterfaceLayoutOrientationVertical;
  words.alignment = NSLayoutAttributeLeading;
  words.spacing = 2;
  NSStackView* row = [NSStackView stackViewWithViews:@[ radio, preview, words ]];
  row.spacing = 14;
  _iconTiles[name] = radio;
  _iconTags[name] = tag;
  return row;
}

- (void)refreshIconTiles {
  NSString* current = CurrentAppIconName();
  [_iconTiles enumerateKeysAndObjectsUsingBlock:^(NSString* name, NSButton* radio, BOOL*) {
    radio.state = [name isEqualToString:current] ? NSControlStateValueOn : NSControlStateValueOff;
    radio.needsDisplay = YES;
    self->_iconTags[name].stringValue = [name isEqualToString:current] ? @"CURRENT ICON" : @"";
  }];
}

- (NSView*)spaceAppearanceRow {
  _appearance = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
  for (NSArray* o in @[ @[ @"Automatic (follows macOS)", @"auto" ], @[ @"Light", @"light" ], @[ @"Dark", @"dark" ] ]) {
    [_appearance addItemWithTitle:o[0]];
    _appearance.lastItem.representedObject = o[1];
  }
  [_appearance selectItemAtIndex:[@[ @"auto", @"light", @"dark" ] indexOfObject:DefaultSpaceAppearance()]];
  _appearance.target = self;
  _appearance.action = @selector(appearanceChosen:);
  return [self labeled:@"Appearance" control:_appearance];
}

- (NSView*)iconPane {
  _iconTiles = [NSMutableDictionary dictionary];
  _iconTags = [NSMutableDictionary dictionary];
  NSMutableArray* rows = [NSMutableArray array];
  for (NSString* name in AppIconNames()) [rows addObject:[self iconRow:name]];
  [rows addObject:[self note:@"Shown in the Dock while NotArc is open. Finder, and the Dock when NotArc is closed, show the NotArc icon."]];
  [self refreshIconTiles];
  return [self pane:rows];
}

- (void)appearanceChosen:(NSPopUpButton*)sender { [self chooseSpaceAppearance:sender.selectedItem.representedObject]; }

- (void)chooseSpaceAppearance:(NSString*)scheme {
  NSString* s = [scheme isEqual:@"light"] || [scheme isEqual:@"dark"] ? scheme : @"auto";
  SettingSetObject(kSettingSpaceAppearance, s);
  [_appearance selectItemAtIndex:[@[ @"auto", @"light", @"dark" ] indexOfObject:s]];
  SettingsDidChange();
}

- (void)iconClicked:(NSButton*)sender { [self chooseAppIcon:sender.identifier]; }

- (void)chooseAppIcon:(NSString*)name {
  if (!AppIconImage(name)) return;
  SettingSetObject(kSettingAppIcon, name);
  ApplyAppIcon();
  [self refreshIconTiles];
}

- (NSString*)appIconShownAsChosen {
  __block NSString* out = nil;
  [_iconTiles enumerateKeysAndObjectsUsingBlock:^(NSString* name, NSButton* radio, BOOL*) {
    if (radio.state == NSControlStateValueOn) out = name;
  }];
  return out;
}

#pragma mark Links

// Arc's Links pane: Little Arc's words and switches, then Peek's, then Air Traffic Control.
- (NSView*)linksPane {
  _littleArchive = [self popup:LittleArchiveChoices() key:kSettingLittleArchiveHours action:@selector(littleArchiveChanged:)];
  return [self pane:@[
    [self cardText:@"A Little Window is a smaller, simpler NotArc window for links you open from other apps. Keep "
                   @"it for a moment, or move it into a Space with one click."],
    [self check:@"Open a Little Window when I press \u2325\u2318N in any app" key:kSettingLittleHotkey],
    [self check:@"Open a Little Window when clicking on links with \u2325\u2318 held" key:kSettingLittleModifierClick],
    [self check:@"Links from other apps open in a Little Window" key:kSettingExternalLinksLittle],
    [self labeled:@"Archive Little Windows" control:_littleArchive],
    [self cardBreak],
    [self cardText:@"Peek is a way to preview a link without opening a new tab. Close it and you're right back "
                   @"where you were."],
    [self check:@"Open a Peek window when clicking on links with Shift held" key:kSettingPeekShiftClick],
    [self check:@"Open a Peek window when clicking on links to other sites" key:kSettingPeekPinnedLinks],
    [self note:@"Note: This only affects Favorites and Pinned tabs"],
    [self cardBreak],
    [self labeled:@"Air Traffic Control" control:[self button:@"Air Traffic Control..." action:@selector(showAirTrafficControl:)
                                                         target:nil]],
    [self note:@"Rules that send links from other apps to a Space or a Little Window. Your Arc rules come over on first launch."],
  ]];
}

#pragma mark Max

// Arc's Max pane: its words, Enable Max with a Turn On Max button, then one card per feature with its switch
// (off while Max is off), and where the data goes.
- (NSView*)maxPane {
  _maxButton = [self button:@"" action:@selector(maxButtonPressed:) target:self];
  ((PrefsButton*)_maxButton).primary = YES;
  NSView* pane = [self pane:@[
    [self intro:@"Let NotArc do more for you with Max, a set of features that use AI on this Mac to save you time."],
    [self labeled:@"Enable Max" control:_maxButton],
    [self cardBreak],
    [self check:@"Ask on Page and page summaries (Cmd+Shift+A)" key:kSettingMaxAskOnPage],
    [self check:@"\"Ask ChatGPT\" in the command bar" key:kSettingMaxChatGPT],
    [self check:@"5-second previews: hold Shift while pointing at a link" key:kSettingMaxPreviews],
    [self check:@"Tidy Tabs" key:kSettingMaxTidyTabs],
    [self note:@"Sorts Today's tabs into folders."],
    [self check:@"Tidy tab titles with Apple's model (else the built-in rules)" key:kSettingMaxTidyTitles],
    [self intro:[MaxModelStatusText(MaxModelAvailability()) stringByAppendingString:
                    @" Nothing is sent to a NotArc server. ChatGPT opens chatgpt.com with your own sign-in."]],
  ]];
  [self refreshMaxFeatures];
  MaxBannerView* banner = [MaxBannerView new];
  [banner.heightAnchor constraintEqualToConstant:118].active = YES;
  [banner.widthAnchor constraintEqualToConstant:kPaneWidth].active = YES;
  NSStackView* all = [NSStackView stackViewWithViews:@[ banner, pane ]];
  all.orientation = NSUserInterfaceLayoutOrientationVertical;
  all.spacing = 0;
  return all;
}
- (void)maxButtonPressed:(id)sender {
  SettingSetBool(kSettingMaxEnabled, !SettingBool(kSettingMaxEnabled));
  [self refreshMaxFeatures];
}
- (void)refreshMaxFeatures {
  BOOL on = SettingBool(kSettingMaxEnabled);
  _maxButton.title = on ? @"Turn Off Max" : @"Turn On Max";
  [_maxButton invalidateIntrinsicContentSize];
  for (NSString* k in @[ kSettingMaxAskOnPage, kSettingMaxChatGPT, kSettingMaxPreviews, kSettingMaxTidyTabs, kSettingMaxTidyTitles ])
    _checks[k].enabled = on;
}

#pragma mark Shortcuts

// Arc's Shortcuts pane: "Start with the basics" on top; the searchable list of every command and its keys at the
// left (the editor that used to be its own window); custom shortcuts and Reset All Shortcuts at the right.
- (NSView*)shortcutsPane {
  ShortcutsWindowController* keys = [ShortcutsWindowController shared];
  NSView* editor = [keys contentForSettingsPaneWithWidth:330 - 28];
  PrefsButton* learn = (PrefsButton*)[self button:@"Learn the Essential Shortcuts" action:@selector(showEssentialShortcuts:)
                                           target:keys];
  learn.primary = YES;
  NSTextField* basics = [NSTextField labelWithString:@"Start with the basics"];
  return [self pane:@[
    [self pill:@[ basics, learn ]],
    [self columns:@[ [self groupTitle:@"Default Shortcuts"], editor ]
            width:330
            right:@[
              [self groupTitle:@"Custom Shortcuts"],
              [self intro:@"Double-click a command, then press the keys you want. A key combination belongs to one "
                          @"command: giving it to another takes it away from the first."],
              [self block:[self button:@"Reset All Shortcuts" action:@selector(resetAllShortcuts:) target:keys]],
            ]],
  ]];
}

#pragma mark Advanced

- (NSView*)advancedPane {
  _devSites = [self note:@""];
  [self refreshDeveloperSites];
  return [self pane:@[
    [self check:@"Play NotArc sound effects" key:kSettingSoundEffects symbol:@"speaker.wave.2.fill"
          color:NSColor.systemBlueColor],
    [self check:@"Haptic feedback when reordering tabs" key:kSettingReorderHaptics symbol:@"hand.tap.fill"
          color:NSColor.systemBlueColor],
    [self check:@"Enable Picture in Picture when you leave a video tab" key:kSettingAutoPiP symbol:@"pip.fill"
          color:NSColor.systemPurpleColor],
    [self check:@"Chrome-style pages (extensions, password manager, autofill)" key:kSettingChromePages
         symbol:@"puzzlepiece.extension.fill" color:NSColor.systemGrayColor],
    [self note:@"Takes effect the next time NotArc starts."],
    [self cardBreak],
    [self check:@"Turn on Developer Mode for localhost, 127.0.0.1 and .local sites" key:kSettingDeveloperModeLocal
         symbol:@"hammer.fill" color:NSColor.systemOrangeColor],
    [self note:@"Developer Mode shows a site's full address with its port in the sidebar, keeps its tabs from being "
               @"archived and adds Developer Tools to the address pill. Turn it on for any site with View > Turn On "
               @"Developer Mode for This Site, or in Site Settings."],
    _devSites,
    [self button:@"Reset Developer Mode Sites" action:@selector(resetDeveloperModeSites:) target:self],
    [self cardBreak],
    [self labeled:@"Browsing data" control:[self button:@"Clear Browsing Data..." action:@selector(clearBrowsingData:) target:self]],
    [self labeled:@"All settings" control:[self button:@"Reset All Settings..." action:@selector(resetAllSettings:) target:self]],
    [self note:@"Puts every setting in this window back to its default. Spaces, tabs, profiles, history and site "
               @"permissions are kept."],
  ]];
}

// Tests (V58): what a pane is made of.
- (NSString*)paneLook:(NSString*)identifier {
  __block int cards = 0, switches = 0, checkboxes = 0, flat = 0, system = 0, radios = 0;
  __block void (^walk)(NSView*);
  void (^w)(NSView*) = ^(NSView* v) {
    if ([v isKindOfClass:SettingsCardView.class]) cards++;
    else if ([v isKindOfClass:NSSwitch.class]) switches++;
    else if ([v isKindOfClass:IconRadio.class]) radios++;
    else if ([v isKindOfClass:PrefsButton.class]) flat++;
    else if ([v isKindOfClass:NSButton.class] && ((NSButton*)v).bezelStyle == NSBezelStyleRounded && ((NSButton*)v).isBordered &&
             ((NSButton*)v).title.length) system++;
    else if ([v isKindOfClass:NSButton.class] && [NSStringFromClass([v class]) isEqualToString:@"NSButton"] &&
             [(NSButtonCell*)((NSButton*)v).cell showsStateBy] == NSContentsCellMask && ((NSButton*)v).title.length &&
             ((NSButton*)v).imagePosition == NSImageLeft)
      checkboxes++;
    for (NSView* c in v.subviews) walk(c);
  };
  walk = w;
  walk([self viewOfPane:identifier]);
  walk = nil;
  return [NSString stringWithFormat:@"cards=%d switches=%d checkboxes=%d flatButtons=%d systemButtons=%d radios=%d", cards, switches,
                                    checkboxes, flat, system, radios];
}

- (NSNumber*)checkboxForSetting:(NSString*)settingKey {
  if ([settingKey isEqualToString:kSettingMaxEnabled] && _maxButton)
    return @([_maxButton.title isEqualToString:@"Turn Off Max"]);
  NSSwitch* b = _checks[settingKey];
  return b ? @(b.state == NSControlStateValueOn) : nil;
}

- (void)refreshDeveloperSites {
  NSArray* hosts = DeveloperModeChosenHosts();
  _devSites.stringValue = hosts.count ? [@"Also on for: " stringByAppendingString:[hosts componentsJoinedByString:@", "]]
                                      : @"No other sites are in Developer Mode.";
}

- (NSString*)developerModeSitesText {
  [self refreshDeveloperSites];
  return _devSites.stringValue;
}

- (IBAction)resetDeveloperModeSites:(id)sender {
  ResetDeveloperModeHosts();
  [self refreshDeveloperSites];
}

- (IBAction)clearBrowsingData:(id)sender { [Browser() clearBrowsingData:sender]; }

- (IBAction)resetAllSettings:(id)sender {
  ArcAlert* a = [ArcAlert new];
  a.messageText = @"Reset all settings?";
  a.informativeText = @"Every setting goes back to its default. Your Spaces, tabs, profiles, history and site permissions are kept.";
  [a addButtonWithTitle:@"Reset"];
  [a addButtonWithTitle:@"Cancel"];
  if ([a runModal] != NSAlertFirstButtonReturn) return;
  ResetAllSettings();
  [self rebuildPanes];
}

// Rebuilds every pane from the current settings, staying on the same pane.
- (void)rebuildPanes {
  NSString* shown = [self selectedPane];
  for (NSTabViewItem* i in [_tabs.tabViewItems copy]) [_tabs removeTabViewItem:i];
  [_paneViews removeAllObjects];
  [self buildPanes];
  if (shown) [self selectPane:shown];
}
@end

NSString* TranslateOfferFor(NSString* pageLang, NSArray<NSString*>* preferredLanguages) {
  NSString* (^primary)(NSString*) = ^NSString*(NSString* l) {
    return [[l.lowercaseString stringByReplacingOccurrencesOfString:@"_" withString:@"-"] componentsSeparatedByString:@"-"].firstObject;
  };
  NSString* page = primary([pageLang stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] ?: @"");
  if (page.length < 2 || page.length > 3 || [page isEqualToString:@"und"] || [page isEqualToString:@"mul"]) return nil;
  for (NSString* l in preferredLanguages)
    if ([primary(l) isEqualToString:page]) return nil;
  return page;
}
