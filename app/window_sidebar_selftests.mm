#import "app/window_sidebar_selftests.h"

#include <cstdio>

#import "app/browser_client.h"
#import "app/chrome_page.h"
#import "app/main_window.h"
#import "app/status_bubble.h"

static void After(double seconds, dispatch_block_t block) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
}

// `overlay` is a child of the main window and in front of the shown tab's page window (Chrome-style pages are child
// windows too, attached again on every tab switch). With plain pages, being a child is enough.
static BOOL AbovePage(MainWindowController* w, NSWindow* overlay) {
  NSArray* kids = w.window.childWindows;
  NSUInteger at = [kids indexOfObject:overlay];
  if (!overlay || overlay.parentWindow != w.window || at == NSNotFound || !overlay.isVisible) return NO;
  NSWindow* page = w.chromePageOfShownForTest.pageWindow;
  if (!page) return YES;
  NSUInteger p = [kids indexOfObject:page];
  return p == NSNotFound || p < at;
}

// SELFTEST-STATUSBUBBLE: pointing at a link shows its address in a small capsule at the page card's bottom-left, as
// in Arc (Chromium's status bubble), above the page in both page modes, and it goes when the pointer leaves the link.
// Fields: shown (a link's address shows), text (https:// kept, as Chromium shows it), plainHttp ("http://" and a lone
// "/" dropped), bottomLeft (inside the card, within 12 pt of its bottom-left corner), above (a child window of the main
// window, ordered above every page window), notBackground (a background tab's link doesn't show), hides (an empty
// status hides it within 0.7 s), switchHides (showing another tab hides it), maxKept (Max's link previews still get it).
static void RunStatusBubbleCheck(MainWindowController* w, void (^done)(void)) {
  BrowserClient::SetTestResponse("https://bubble-a.example/",
                                 "<html><head><title>Bubble A</title></head><body><a href='/x'>link</a></body></html>");
  [w openInNewTab:@"https://bubble-a.example/"];
  After(3, ^{
    int bid = [w shownBrowserIdForTest];
    StatusBubble* bubble = [w statusBubbleForTest];
    [w browser:bid statusText:@"https://news.example/story?id=7"];
    After(0.4, ^{
      BOOL shown = bubble.shown && bubble.window.isVisible;
      BOOL text = [bubble.text isEqualToString:@"https://news.example/story?id=7"];
      NSRect card = [w.window convertRectToScreen:[w pageCardFrame]];
      NSRect f = bubble.window.frame;
      BOOL bottomLeft = shown && NSMinX(f) >= NSMinX(card) && NSMinX(f) - NSMinX(card) <= 12 && NSMinY(f) >= NSMinY(card) &&
                        NSMinY(f) - NSMinY(card) <= 12 && NSMaxX(f) < NSMaxX(card) && f.size.height >= 16 && f.size.height <= 30;
      NSArray* kids = w.window.childWindows;
      NSUInteger at = [kids indexOfObject:bubble.window];
      BOOL above = shown && AbovePage(w, bubble.window);
      NSString* firstText = bubble.text ?: @"-";
      [w browser:bid statusText:@"http://plain.example/"];
      BOOL plainHttp = [bubble.text isEqualToString:@"plain.example"] &&
                       [StatusBubbleText(@"http://plain.example/a/") isEqualToString:@"plain.example/a/"];
      [w browser:bid + 9999 statusText:@"https://other.example/"];
      BOOL notBackground = [bubble.text isEqualToString:@"plain.example"];
      [w browser:bid statusText:@""];
      After(0.7, ^{
        BOOL hides = !bubble.window.isVisible && !bubble.shown;
        [w browser:bid statusText:@"https://news.example/again"];
        After(0.3, ^{
          BOOL showsAgain = bubble.shown;
          [w openInNewTab:@"https://bubble-a.example/second"];
          After(2, ^{
            BOOL switchHides = showsAgain && !bubble.shown && !bubble.window.isVisible;
            std::printf("SELFTEST-STATUSBUBBLE chromePages=%d shown=%d text=%d plainHttp=%d bottomLeft=%d above=%d "
                        "notBackground=%d hides=%d switchHides=%d\n",
                        ChromePagesEnabled(), shown, text, plainHttp, bottomLeft, above, notBackground, hides, switchHides);
            if (!(shown && text && bottomLeft && above))
              std::printf("SELFTEST-STATUSBUBBLE-DEBUG text=%s frame=%s card=%s kids=%lu at=%ld\n", firstText.UTF8String,
                          NSStringFromRect(f).UTF8String, NSStringFromRect(card).UTF8String,
                          (unsigned long)kids.count, at == NSNotFound ? -1L : (long)at);
            std::fflush(stdout);
            BrowserClient::SetTestResponse("https://bubble-a.example/", "");
            done();
          });
        });
      });
    });
  });
}

// SELFTEST-REDUCEMOTION: macOS's Reduce Motion turns NotArc's animations off, as Arc's do (Arc wraps its animations in
// AnimationRespectingReduceMotionModifier). The check forces Reduce Motion off, then on, whatever this Mac is set to.
// Fields (each: animates with it off AND doesn't with it on): spaceSlide (switching Space slides the sidebar), cardPop
// (the page card pops on tab change), rowGrow (a new tab's row grows in), sidebarSlide (Cmd+S slides the sidebar out
// and back in).
static void RunReduceMotionCheck(MainWindowController* w, void (^done)(void)) {
  ArcSpace* home = [w currentSpace];
  ArcSpace* other = nil;
  for (ArcSpace* s in w.spaces) if (s != home) other = s;
  if (!other) other = [w createSpaceNamed:@"SelfTest Motion"];
  [w selectSpaceAtIndex:[w.spaces indexOfObject:home]];
  BrowserClient::SetTestResponse("https://motion.example/", "<html><head><title>Motion</title></head><body>m</body></html>");
  [w openInNewTab:@"https://motion.example/a"];
  [w openInNewTab:@"https://motion.example/b"];
  // One pass with Reduce Motion forced to `on`; returns "slide pop row sidebar" as 0/1 for "it animated".
  NSString* (^pass)(int) = ^NSString*(int on) {
    SetReduceMotionForTest(on);
    NSUInteger homeIdx = [w.spaces indexOfObject:home], otherIdx = [w.spaces indexOfObject:other];
    [w selectSpaceAtIndex:otherIdx];
    NSString* slideA = w.lastSpaceSlide;
    [w selectSpaceAtIndex:homeIdx];
    NSString* slideB = w.lastSpaceSlide;
    BOOL slide = ![slideA isEqual:@"none"] && ![slideB isEqual:@"none"] && slideA.length && slideB.length;
    NSArray<ArcItem*>* tabs = home.unpinned.children;
    NSUInteger pops = w.cardPopCount;
    if (tabs.count > 1) { [w showItem:tabs[1]]; [w showItem:tabs[0]]; }
    BOOL pop = w.cardPopCount > pops;
    [w openInNewTab:[NSString stringWithFormat:@"https://motion.example/row%d", on]];
    BOOL row = [w.sidebarRowMotion hasPrefix:@"grow=1 "];
    [w closeCurrentTab];
    [w toggleSidebar:nil];
    BOOL side = [w.lastSidebarMotion hasPrefix:@"slide=1"];
    [w toggleSidebar:nil];
    side = side && [w.lastSidebarMotion hasPrefix:@"slide=1"];
    return [NSString stringWithFormat:@"%d %d %d %d", slide, pop, row, side];
  };
  After(3, ^{
    NSString* off = pass(0);
    After(1.5, ^{
      NSString* onPass = pass(1);
      SetReduceMotionForTest(-1);
      NSArray* a = [off componentsSeparatedByString:@" "], *b = [onPass componentsSeparatedByString:@" "];
      int f[4];
      for (int i = 0; i < 4; ++i) f[i] = [a[i] intValue] == 1 && [b[i] intValue] == 0;
      std::printf("SELFTEST-REDUCEMOTION spaceSlide=%d cardPop=%d rowGrow=%d sidebarSlide=%d\n", f[0], f[1], f[2], f[3]);
      if (!(f[0] && f[1] && f[2] && f[3]))
        std::printf("SELFTEST-REDUCEMOTION-DEBUG motionOff=[%s] motionOn=[%s] (slide pop row sidebar)\n", off.UTF8String,
                    onPass.UTF8String);
      std::fflush(stdout);
      BrowserClient::SetTestResponse("https://motion.example/", "");
      done();
    });
  });
}

// A toast button's target for the check.
@interface ToastCheckTarget : NSObject
@property(nonatomic) int clicks;
- (void)undoForCheck:(id)sender;
@end
@implementation ToastCheckTarget
- (void)undoForCheck:(id)sender { self.clicks++; }
@end

// SELFTEST-TOASTLOOK: Arc's toasts ("Copied URL" with Undo, and the rest) show over the page: a dark capsule centred
// near the bottom of the page card that fades in and out (no fade with Reduce Motion) and goes by itself.
// Fields: abovePage (its own child window, ordered above every Chrome-style page window: a view in NotArc's window was
// hidden under those pages), place (centred on the card, 20 pt above its bottom), dark (dark in light mode too),
// fadeIn (it starts see-through and fades in), button (its Undo works), autoHide (gone after its time), noFadeReduced
// (with Reduce Motion it shows at once).
static void RunToastLookCheck(MainWindowController* w, void (^done)(void)) {
  ToastCheckTarget* target = [ToastCheckTarget new];
  w.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
  SetReduceMotionForTest(0);
  [w showToast:@"Copied URL" buttons:@[ @[ @"Undo", @"undoForCheck:" ] ] target:target duration:1.5];
  NSButton* undo = [w toastButtonTitled:@"Undo"];
  NSWindow* tw = undo.window;
  CGFloat startAlpha = tw.alphaValue;
  After(0.6, ^{
    NSArray* kids = w.window.childWindows;
    NSUInteger at = [kids indexOfObject:tw];
    BOOL abovePage = tw && tw != w.window && AbovePage(w, tw);
    NSRect card = [w.window convertRectToScreen:[w pageCardFrame]];
    NSView* capsule = undo.superview;  // the capsule holds the buttons
    NSRect cap = capsule.window ? [capsule.window convertRectToScreen:[capsule convertRect:capsule.bounds toView:nil]] : NSZeroRect;
    BOOL place = fabs(NSMidX(cap) - NSMidX(card)) <= 1 && fabs(NSMinY(cap) - (NSMinY(card) + 20)) <= 1;
    BOOL dark = [[capsule.effectiveAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]]
        isEqualToString:NSAppearanceNameDarkAqua];
    // (hidden test windows are 1% opaque, so compare with the main window's own opacity)
    CGFloat full = w.window.alphaValue;
    BOOL fadeIn = abovePage && fabs(w.lastToastFade - 0.15) < 0.001 && tw.alphaValue >= full * 0.95;
    [undo performClick:nil];
    BOOL button = target.clicks == 1;
    NSString* debug = [NSString stringWithFormat:@"tw=%@ parent=%d at=%ld kids=%lu start=%.2f now=%.2f cap=%@ card=%@",
                                                 NSStringFromClass(tw.class), tw.parentWindow == w.window,
                                                 at == NSNotFound ? -1L : (long)at, (unsigned long)kids.count, startAlpha,
                                                 tw.alphaValue, NSStringFromRect(cap), NSStringFromRect(card)];
    [w showToast:@"Copied URL" buttons:@[] target:nil duration:1.0];
    After(1.8, ^{
      BOOL autoHide = w.toastText == nil && !([w toastButtonTitled:@"Undo"].window.isVisible);
      [w showToast:@"Copied URL" buttons:@[ @[ @"Undo", @"undoForCheck:" ] ] target:target duration:3];
      BrowserClient::SetTestResponse("https://toast-switch.example/", "<html><title>Switch</title><body>s</body></html>");
      [w openInNewTab:@"https://toast-switch.example/"];
      After(1.5, ^{
      BOOL afterSwitch = AbovePage(w, [w toastButtonTitled:@"Undo"].window);
      SetReduceMotionForTest(1);
      [w showToast:@"Copied URL" buttons:@[ @[ @"Undo", @"undoForCheck:" ] ] target:target duration:1.0];
      NSWindow* tw2 = [w toastButtonTitled:@"Undo"].window;
      BOOL noFadeReduced = tw2 && tw2 != w.window && w.lastToastFade == 0 && tw2.alphaValue >= w.window.alphaValue * 0.95;
      SetReduceMotionForTest(-1);
      w.window.appearance = nil;
      [w hideToast];
      BrowserClient::SetTestResponse("https://toast-switch.example/", "");
      std::printf("SELFTEST-TOASTLOOK chromePages=%d abovePage=%d afterSwitch=%d place=%d dark=%d fadeIn=%d button=%d "
                  "autoHide=%d noFadeReduced=%d\n", ChromePagesEnabled(), abovePage, afterSwitch, place, dark, fadeIn,
                  button, autoHide, noFadeReduced);
      if (!(abovePage && place && fadeIn && autoHide)) std::printf("SELFTEST-TOASTLOOK-DEBUG %s\n", debug.UTF8String);
      std::fflush(stdout);
      done();
      });
    });
  });
}

void RunWindowSidebarChecks(MainWindowController* window, void (^then)(void)) {
  RunStatusBubbleCheck(window, ^{ RunReduceMotionCheck(window, ^{ RunToastLookCheck(window, then); }); });
}

BOOL RunWindowSidebarSelfTest(MainWindowController* window, NSString* only, void (^done)(void)) {
  if ([only isEqualToString:@"winside"]) {
    After(3, ^{ RunWindowSidebarChecks(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"statusbubble"]) {
    After(3, ^{ RunStatusBubbleCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"toastlook"]) {
    [window openInNewTab:@"about:blank"];
    After(4, ^{ RunToastLookCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"reducemotion"]) {
    After(3, ^{ RunReduceMotionCheck(window, done); });
    return YES;
  }
  return NO;
}
