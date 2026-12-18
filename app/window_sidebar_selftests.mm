#import "app/window_sidebar_selftests.h"

#include <cstdio>

#import "app/browser_client.h"
#import "app/chrome_page.h"
#import "app/main_window.h"
#import "app/arc_max.h"
#import "app/settings.h"
#import "app/status_bubble.h"

static void After(double seconds, dispatch_block_t block) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
}

// Calls then once cond holds (checked every 0.1 s), or after timeout seconds either way.
static void WaitUntil(BOOL (^cond)(void), double timeout, dispatch_block_t then) {
  if (cond() || timeout <= 0) {
    then();
    return;
  }
  After(0.1, ^{ WaitUntil(cond, timeout - 0.1, then); });
}
// Runs `then` once `cond` holds, checking every 0.1 s, or after `timeout` seconds either way.
static void PollUntil(BOOL (^cond)(void), double timeout, dispatch_block_t then) {
  if (cond() || timeout <= 0) return then();
  After(0.1, ^{ PollUntil(cond, timeout - 0.1, then); });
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
  ArcItem* tab = w.shownItem;
  // It's the first check in its part: on a busy CI runner the window can still be resized (or the launch's tab
  // shown) in the first seconds, and either hides the bubble by design. Start once the window's frame has held still
  // for 1 s with this tab shown (CI Dec 18: hidden within 0.4 s, "kids=1 at=-1").
  __block NSRect lastFrame = w.window.frame;
  __block double still = 0;
  PollUntil(^BOOL {
    NSRect f = w.window.frame;
    still = NSEqualRects(f, lastFrame) && w.shownItem == tab ? still + 0.1 : 0;
    lastFrame = f;
    return still >= 1.0;
  }, 12, ^{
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
      NSString* hiddenBy = [w lastStatusBubbleHideForTest];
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
              std::printf("SELFTEST-STATUSBUBBLE-DEBUG text=%s frame=%s card=%s kids=%lu at=%ld hiddenBy=%s\n",
                          firstText.UTF8String, NSStringFromRect(f).UTF8String, NSStringFromRect(card).UTF8String,
                          (unsigned long)kids.count, at == NSNotFound ? -1L : (long)at, hiddenBy.UTF8String);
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
// Fields (each: animates with it off AND doesn't with it on): spaceSlide (switching Space slides the sidebar),
// noCardPop (Arc 1.177, shots/arc/20/card-pop-*: the page card never pops on tab change, with Reduce Motion off or on),
// rowGrow (a new tab's row grows in), sidebarSlide (Cmd+S slides the sidebar out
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
    BOOL pop = NO;
    if (tabs.count > 1) {
      [w showItem:tabs[1]];
      pop = w.cardAnimationKeysForTest.count > 0;
      [w showItem:tabs[0]];
      pop = pop || w.cardAnimationKeysForTest.count > 0;
    }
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
      f[1] = [a[1] intValue] == 0 && [b[1] intValue] == 0;  // Arc: no pop either way
      std::printf("SELFTEST-REDUCEMOTION spaceSlide=%d noCardPop=%d rowGrow=%d sidebarSlide=%d\n", f[0], f[1], f[2], f[3]);
      if (!(f[0] && f[1] && f[2] && f[3]))
        std::printf("SELFTEST-REDUCEMOTION-DEBUG motionOff=[%s] motionOn=[%s] (slide pop row sidebar)\n", off.UTF8String,
                    onPass.UTF8String);
      std::fflush(stdout);
      BrowserClient::SetTestResponse("https://motion.example/", "");
      done();
    });
  });
}

// SELFTEST-ARCMOTION (section 20, Arc 1.177 frames 0.1 s apart in shots/arc/20): noPop: changing tab swaps the card's
// page at once (no scale, fade or slide on the card); rowIn: a new tab's row is in place within Arc's first frame
// (grows over 0.1 s or less); rowOut: a closed row leaves and the rows below slide up over 0.2 s or less; sidebar:
// Cmd+S hides and shows the sidebar, done within 0.3 s each way (Arc's first frame). Reduce Motion: no motion at all.
static void RunArcMotionCheck(MainWindowController* w, void (^done)(void)) {
  ArcSpace* home = w.currentSpace;
  BrowserClient::SetTestResponse("https://arcmotion.example/", "<html><head><title>M</title></head><body>m</body></html>");
  [w openInNewTab:@"https://arcmotion.example/a"];
  [w openInNewTab:@"https://arcmotion.example/b"];
  After(1.0, ^{
    SetReduceMotionForTest(0);
    NSArray<ArcItem*>* tabs = home.unpinned.children;
    [w showItem:tabs[1]];
    NSArray* k1 = w.cardAnimationKeysForTest;
    [w showItem:tabs[0]];
    NSArray* k2 = w.cardAnimationKeysForTest;
    BOOL noPop = k1.count == 0 && k2.count == 0;
    [w openInNewTab:@"https://arcmotion.example/c"];
    NSString* open = w.sidebarRowMotion;
    [w closeCurrentTab];
    NSString* close = w.sidebarRowMotion;
    NSDictionary* (^parse)(NSString*) = ^NSDictionary*(NSString* l) {
      NSMutableDictionary* d = [NSMutableDictionary dictionary];
      for (NSString* kv in [l componentsSeparatedByString:@" "]) {
        NSArray* p = [kv componentsSeparatedByString:@"="];
        if (p.count == 2) d[p[0]] = p[1];
      }
      return d;
    };
    NSDictionary* o = parse(open), *c = parse(close);
    BOOL rowIn = [o[@"grow"] intValue] == 1 && o[@"growSecs"] && [o[@"growSecs"] doubleValue] <= 0.1001;
    BOOL rowOut = [c[@"ghosts"] intValue] == 1 && c[@"slideSecs"] && [c[@"slideSecs"] doubleValue] <= 0.2001 &&
                  [c[@"ghostSecs"] doubleValue] <= 0.2001;
    [w toggleSidebar:nil];
    double hideSecs = w.lastSidebarMotionSecsForTest;
    NSString* hideMotion = w.lastSidebarMotion;
    [w toggleSidebar:nil];
    double showSecs = w.lastSidebarMotionSecsForTest;
    NSString* showMotion = w.lastSidebarMotion;
    BOOL sidebar = [hideMotion hasPrefix:@"slide=1"] && [showMotion hasPrefix:@"slide=1"] && hideSecs > 0 &&
                   hideSecs <= 0.3001 && showSecs > 0 && showSecs <= 0.3001;
    SetReduceMotionForTest(-1);
    std::printf("SELFTEST-ARCMOTION noPop=%d rowIn=%d rowOut=%d sidebar=%d\n", noPop, rowIn, rowOut, sidebar);
    if (!(noPop && rowIn && rowOut && sidebar))
      std::printf("SELFTEST-ARCMOTION-DEBUG card=[%s|%s] open=[%s] close=[%s] sidebar=%.3f/%.3f\n",
                  [k1 componentsJoinedByString:@","].UTF8String, [k2 componentsJoinedByString:@","].UTF8String,
                  open.UTF8String, close.UTF8String, hideSecs, showSecs);
    std::fflush(stdout);
    BrowserClient::SetTestResponse("https://arcmotion.example/", "");
    done();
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
  // 5 s: a busy CI Mac can stall the main thread past a shorter toast's timer before the look is checked (autoHide
  // has its own 1 s toast below).
  [w showToast:@"Copied URL" buttons:@[ @[ @"Undo", @"undoForCheck:" ] ] target:target duration:5];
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
      // A long toast, and the check waits for the new tab's page window to be attached (up to 8 s): on a busy CI Mac
      // creating the page stalled the main thread past a 3 s toast's timer, so the toast had gone before the check.
      [w showToast:@"Copied URL" buttons:@[ @[ @"Undo", @"undoForCheck:" ] ] target:target duration:12];
      BrowserClient::SetTestResponse("https://toast-switch.example/", "<html><title>Switch</title><body>s</body></html>");
      [w openInNewTab:@"https://toast-switch.example/"];
      PollUntil(^BOOL {
        if (!ChromePagesEnabled()) return YES;
        NSWindow* page = w.chromePageOfShownForTest.pageWindow;
        return page && page.parentWindow == w.window;
      }, 8, ^{
      After(0.3, ^{
      NSWindow* sw = [w toastButtonTitled:@"Undo"].window;
      BOOL afterSwitch = AbovePage(w, sw);
      if (!afterSwitch) {
        NSWindow* page = w.chromePageOfShownForTest.pageWindow;
        NSArray* kids = w.window.childWindows;
        std::printf("SELFTEST-TOASTLOOK-DEBUG afterSwitch toast=%d text=%s parent=%d visible=%d at=%ld page=%d pageAt=%ld kids=%lu\n",
                    sw != nil, (w.toastText ?: @"-").UTF8String, sw.parentWindow == w.window, sw.isVisible,
                    sw && [kids containsObject:sw] ? (long)[kids indexOfObject:sw] : -1L, page != nil,
                    page && [kids containsObject:page] ? (long)[kids indexOfObject:page] : -1L, (unsigned long)kids.count);
      }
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
  });
}

// A press (one click, or the second click of a double-click) at `p` (window coordinates) on whatever view is there,
// as AppKit delivers it: hit-tested from the frame view. Returns the hit view's class.
static NSString* ClickInWindow(NSWindow* win, NSPoint p, NSInteger clicks) {
  NSView* frameView = win.contentView.superview ?: win.contentView;
  NSView* hit = [frameView hitTest:p];
  if (!hit) return @"nothing";
  NSEvent* (^event)(NSEventType, NSInteger) = ^NSEvent*(NSEventType type, NSInteger n) {
    return [NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                          windowNumber:win.windowNumber context:nil eventNumber:0 clickCount:n
                              pressure:type == NSEventTypeLeftMouseDown ? 1 : 0];
  };
  for (NSInteger n = 1; n <= clicks; ++n) {
    [NSApp postEvent:event(NSEventTypeLeftMouseUp, n) atStart:NO];  // ends any tracking loop the press starts
    [hit mouseDown:event(NSEventTypeLeftMouseDown, n)];
    while ([NSApp nextEventMatchingMask:NSEventMaskLeftMouseUp untilDate:nil inMode:NSDefaultRunLoopMode dequeue:YES]) {
    }
  }
  return NSStringFromClass(hit.class);
}

// SELFTEST-SIDEBARDOUBLECLICK: double-clicking the empty top of the sidebar does what macOS's "Double-click a
// window's title bar to" says, as in Arc (its WindowDraggableView reads AppleActionOnDoubleClick: Maximize, Minimize,
// None); double-clicking empty sidebar space below the rows does nothing (Arc 1.177, arcvm/sec2a.json).
// Fields: zoom (Maximize zooms), minimize (Minimize minimises), none (None does nothing), unset (no setting zooms, as
// macOS), single (one click does nothing), emptyNothing (a double-click on empty space under the rows opens nothing
// and doesn't zoom), rowNoNewTab (a double-click on a tab row doesn't open a new tab).
static void RunSidebarDoubleClickCheck(MainWindowController* w, void (^done)(void)) {
  BrowserClient::SetTestResponse("https://dblclick.example/", "<html><title>Double</title><body>d</body></html>");
  [w openInNewTab:@"https://dblclick.example/"];  // a Today row to double-click
  After(1, ^{
  NSWindow* win = w.window;
  NSPoint top = [w emptySidebarTopPointForTest];
  NSString* (^topAction)(NSString*, NSInteger) = ^NSString*(NSString* pref, NSInteger clicks) {
    [MainWindowController setTitleBarDoubleClickActionForTest:pref];
    NSString* before = [w lastTitleBarDoubleClickForTest];
    ClickInWindow(win, top, clicks);
    NSString* after = [w lastTitleBarDoubleClickForTest];  // "<count>:<action>"
    if ([after isEqual:before]) return @"-";
    return [after substringFromIndex:[after rangeOfString:@":"].location + 1];
  };
  NSString* hitTop = ClickInWindow(win, top, 0);
  BOOL zoom = [topAction(@"Maximize", 2) isEqual:@"zoom"];
  BOOL minimize = [topAction(@"Minimize", 2) isEqual:@"minimize"];
  NSString* noneGot = topAction(@"None", 2);
  BOOL none = [noneGot isEqual:@"none"];
  BOOL unset = [topAction(@"", 2) isEqual:@"zoom"];
  BOOL single = [topAction(@"Maximize", 1) isEqual:@"-"];
  [MainWindowController setTitleBarDoubleClickActionForTest:nil];
  // Empty space under the rows: in a Space of its own with one tab (after the other checks the sidebar can be full).
  ArcSpace* home = [w currentSpace];
  ArcSpace* scratch = [w createSpaceNamed:@"SelfTest Double-click"];
  [w selectSpaceAtIndex:[w.spaces indexOfObject:scratch]];
  [w openInNewTab:@"https://dblclick.example/space"];
  After(1, ^{
  NSPoint space = [w emptySidebarSpacePointForTest];
  [w hideCommandBar];
  NSString* topBefore = [w lastTitleBarDoubleClickForTest];
  NSString* hitSpace = NSEqualPoints(space, NSZeroPoint) ? @"no-space" : ClickInWindow(win, space, 2);
  BOOL emptyNothing = ![hitSpace isEqual:@"no-space"] && ![w commandBarOpenForNewTabForTest] &&
                      [[w lastTitleBarDoubleClickForTest] isEqual:topBefore];
  [w hideCommandBar];
  [w selectSpaceAtIndex:[w.spaces indexOfObject:home]];
  [w deleteSpace:scratch];
  After(0.5, ^{
    NSRect row = [w sidebarRowFrameForTest:w.shownItem];
    NSPoint rp = NSMakePoint(NSMidX(row), NSMidY(row));
    ClickInWindow(win, rp, 2);
    BOOL rowNoNewTab = !NSIsEmptyRect(row) && ![w commandBarOpenForNewTabForTest];
    [w hideCommandBar];
    std::printf("SELFTEST-SIDEBARDOUBLECLICK zoom=%d minimize=%d none=%d unset=%d single=%d emptyNothing=%d rowNoNewTab=%d\n",
                zoom, minimize, none, unset, single, emptyNothing, rowNoNewTab);
    if (!(zoom && minimize && none && unset && emptyNothing))
      std::printf("SELFTEST-SIDEBARDOUBLECLICK-DEBUG hitTop=%s hitSpace=%s none=%s top=%s\n", hitTop.UTF8String,
                  hitSpace.UTF8String, noneGot.UTF8String, NSStringFromPoint(top).UTF8String);
    std::fflush(stdout);
    BrowserClient::SetTestResponse("https://dblclick.example/", "");
    done();
  });
  });
  });
}

// SELFTEST-WINDOWMINSIZE: Arc's main window can't be made smaller than 470 x 382 pt (measured on Arc 1.177,
// shots/arc/2/window-minimum-size-*.png), and at that size the sidebar and the page card still fit side by side.
// Fields: minSize (the window's minimum is Arc's), userClamp (a resize below it stops at it, as dragging the corner
// does), restoreClamp (a saved frame smaller than it comes back at it), cardFits (at the minimum the card sits right
// of the sidebar and inside the window), sidebarKept (the sidebar keeps at least Arc's 200 pt minimum width).
static void RunWindowMinSizeCheck(MainWindowController* w, void (^done)(void)) {
  NSWindow* win = w.window;
  NSRect before = win.frame;
  NSSize minS = win.minSize;
  BOOL minSize = fabs(minS.width - 470) < 0.5 && fabs(minS.height - 382) < 0.5;
  NSSize asked = NSMakeSize(300, 200);
  NSSize got = [win.delegate respondsToSelector:@selector(windowWillResize:toSize:)]
                   ? [win.delegate windowWillResize:win toSize:asked]
                   : asked;
  got = NSMakeSize(MAX(got.width, minS.width), MAX(got.height, minS.height));  // what AppKit applies on a drag
  BOOL userClamp = minSize && got.width == 470 && got.height == 382;
  NSRect restored = [MainWindowController restoredFrameForTest:NSMakeRect(before.origin.x, before.origin.y, 420, 330)];
  BOOL restoreClamp = restored.size.width == 470 && restored.size.height == 382;
  [win setFrame:NSMakeRect(before.origin.x, before.origin.y, 470, 382) display:YES];
  After(0.5, ^{
    NSRect card = [w pageCardFrame];
    NSRect content = win.contentView.bounds;
    CGFloat sidebar = w.sidebarWidth;
    BOOL cardFits = NSMinX(card) >= sidebar - 1 && NSMaxX(card) <= NSMaxX(content) && card.size.width >= 120 &&
                    card.size.height >= 300;
    BOOL sidebarKept = sidebar >= 200;
    std::printf("SELFTEST-WINDOWMINSIZE minSize=%d userClamp=%d restoreClamp=%d cardFits=%d sidebarKept=%d\n", minSize,
                userClamp, restoreClamp, cardFits, sidebarKept);
    if (!(minSize && restoreClamp && cardFits))
      std::printf("SELFTEST-WINDOWMINSIZE-DEBUG min=%s restored=%s card=%s sidebar=%.0f\n", NSStringFromSize(minS).UTF8String,
                  NSStringFromRect(restored).UTF8String, NSStringFromRect(card).UTF8String, sidebar);
    std::fflush(stdout);
    [win setFrame:before display:YES];
    After(0.5, done);
  });
}

// AppKit's rule for a press that drags the window (no movableByWindowBackground): it lands in the title bar band and
// every view from the hit one up lets the window move (mouseDownCanMoveWindow). A Chrome-style page is its own window,
// so a press on it never moves NotArc's.
static BOOL PressMovesWindow(NSWindow* win, NSPoint p) {
  if (NSEqualPoints(p, NSZeroPoint)) return NO;
  NSView* frameView = win.contentView.superview ?: win.contentView;
  NSView* hit = [frameView hitTest:p];
  if (!hit) return NO;
  for (NSWindow* kid in win.childWindows)  // a page window over the point takes the press
    if (kid.isVisible && kid.ignoresMouseEvents == NO && NSPointInRect([win convertPointToScreen:p], kid.frame) &&
        kid.alphaValue > 0 && kid.level == win.level)
      return NO;
  if (win.isMovableByWindowBackground) return hit.mouseDownCanMoveWindow;
  BOOL inTitleBar = p.y >= NSMaxY(win.contentLayoutRect);
  return inTitleBar && hit.mouseDownCanMoveWindow;
}

// SELFTEST-WINDOWDRAGAREAS: where a press drags the window, as measured on Arc 1.177 (arcvm/sec2drag.json): the strip above
// the card and the gaps in the sidebar's top row move it; the address pill, the bottom bar, the margins right of and
// below the card and the page don't. Empty sidebar space under the tabs moves it too: Arc moved its window from four
// spots there with the pointer resting first (test Mac, Dec 17, one-at/vm/sec0probe-arc.json); sec2drag.json has the
// same spot (120,650) once moving and once not, the "not" from a press with no hover before it. SELFTEST-WINDOWDRAG
// (sidebarEmpty) says it moves too. The press is judged the way NotArc's window judges it.
// Fields: one per spot, 1 when NotArc does what Arc does.
static void RunWindowDragCheck(MainWindowController* w, void (^done)(void)) {
  // In a Space of its own with one tab, so there's empty sidebar space under the rows.
  ArcSpace* home = [w currentSpace];
  ArcSpace* scratch = [w createSpaceNamed:@"SelfTest Drag"];
  [w selectSpaceAtIndex:[w.spaces indexOfObject:scratch]];
  BrowserClient::SetTestResponse("https://drag.example/", "<html><title>Drag</title><body>d</body></html>");
  [w openInNewTab:@"https://drag.example/"];
  After(2, ^{
  NSWindow* win = w.window;
  NSDictionary<NSString*, NSNumber*>* arc = @{
    @"topStrip" : @YES, @"sidebarTopGap" : @YES, @"pill" : @NO, @"emptyList" : @YES, @"bottomBarGap" : @NO,
    @"rightMargin" : @NO, @"bottomMargin" : @NO, @"page" : @NO
  };
  NSArray* order = @[ @"topStrip", @"sidebarTopGap", @"pill", @"emptyList", @"bottomBarGap", @"rightMargin", @"bottomMargin", @"page" ];
  NSMutableString* line = [NSMutableString string], *dbg = [NSMutableString string];
  BOOL all = YES;
  for (NSString* k in order) {
    NSPoint p = [w dragProbePointForTest:k];
    // As NotArc's window decides it (NotArcBrowserWindow -sendEvent:): its own drag areas first, never from the page,
    // else AppKit's rule.
    BOOL moves = !NSEqualPoints(p, NSZeroPoint) &&
                 ([w windowDragsFromPoint:p] || (![w pressIsOnPage:p] && PressMovesWindow(win, p)));
    BOOL ok = !NSEqualPoints(p, NSZeroPoint) && moves == arc[k].boolValue;
    all = all && ok;
    [line appendFormat:@" %@=%d", k, ok];
    NSView* hit = [(win.contentView.superview ?: win.contentView) hitTest:p];
    [dbg appendFormat:@" %@@%@:%@:%d", k, NSStringFromPoint(p), NSStringFromClass(hit.class), moves];
  }
  std::printf("SELFTEST-WINDOWDRAGAREAS chromePages=%d%s\n", ChromePagesEnabled(), line.UTF8String);
  if (!all)
    std::printf("SELFTEST-WINDOWDRAGAREAS-DEBUG titleBar=%.0f%s\n", NSMaxY(win.contentLayoutRect), dbg.UTF8String);
  std::fflush(stdout);
  [w selectSpaceAtIndex:[w.spaces indexOfObject:home]];
  [w deleteSpace:scratch];
  BrowserClient::SetTestResponse("https://drag.example/", "");
  After(0.5, done);
  });
}

// SELFTEST-LOADINGBAR: Arc 1.177 while the shown page loads (shots/arc/2/page-loading-*.png): a short capsule (~46 x 4
// pt) centred over the page card in the margin above it, the reload button turns into Stop (an X), and nothing changes
// in the tab row or the pill. When loading ends all of it goes back.
// Fields: bar (shown while loading), centred, aboveCard (in the top margin, not on the page), size, stop (reload is an
// X that stops), noRowSpinner, gone (bar hidden after), reloadBack (the arrow back, reloading).
static void RunLoadingBarCheck(MainWindowController* w, void (^done)(void)) {
  // Starts once the shown page has really finished loading: the drag check before it switches Space and back, and on a
  // busy CI Mac that page's own load ended after the faked one and put the bar back (PR #294's run 50084080576:
  // gone=0 reloadBack=0, the reload button still Stop).
  WaitUntil(^{ return (BOOL)(w.shownItem && !w.shownItem.loading); }, 10, ^{
  ArcItem* tab = w.shownItem;
  [w setItem:tab loadingForTest:YES];
  After(0.3, ^{
    NSRect bar = [w loadingBarFrameForTest];
    NSRect card = [w pageCardFrame];
    NSRect content = w.window.contentView.bounds;
    BOOL shown = !NSIsEmptyRect(bar);
    BOOL centred = shown && fabs(NSMidX(bar) - NSMidX(card)) <= 1;
    BOOL aboveCard = shown && NSMinY(bar) >= NSMaxY(card) - 0.5 && NSMaxY(bar) <= NSMaxY(content);
    BOOL size = shown && bar.size.width >= 40 && bar.size.width <= 52 && bar.size.height >= 3 && bar.size.height <= 4.5;
    NSString* reload = [w reloadButtonStateForTest];
    BOOL stop = [reload isEqual:@"Stop stopLoadingPage:"];
    BOOL noRowSpinner = ![w rowSpinnerShownForItem:tab];
    [w setItem:tab loadingForTest:NO];
    After(0.3, ^{
      BOOL gone = NSIsEmptyRect([w loadingBarFrameForTest]);
      NSString* after = [w reloadButtonStateForTest];
      BOOL reloadBack = [after isEqual:@"Reload reloadPage:"];
      std::printf("SELFTEST-LOADINGBAR bar=%d centred=%d aboveCard=%d size=%d stop=%d noRowSpinner=%d gone=%d reloadBack=%d\n",
                  shown, centred, aboveCard, size, stop, noRowSpinner, gone, reloadBack);
      if (!(centred && aboveCard && size && stop && reloadBack))
        std::printf("SELFTEST-LOADINGBAR-DEBUG bar=%s card=%s reload=%s after=%s\n", NSStringFromRect(bar).UTF8String,
                    NSStringFromRect(card).UTF8String, reload.UTF8String, after.UTF8String);
      std::fflush(stdout);
      done();
    });
  });
  });
}

// SELFTEST-SIDEBARWIDTH: Arc 1.177's sidebar widths (arcvm/sec3.json, shots/arc/3/sidebar-width-*): a new window's
// sidebar is 228 pt, dragging its edge stops at 164 and 500 pt, and dragging well past the minimum collapses it (as
// Cmd+S does), keeping the width it had for when it comes back.
// Fields: defaultW, minW, maxW, collapses, keepsWidth.
static void RunSidebarWidthCheck(MainWindowController* w, void (^done)(void)) {
  NSRect before = w.window.frame;
  CGFloat start = w.sidebarWidth;
  [w.window setFrame:NSMakeRect(before.origin.x, before.origin.y, 1400, MAX(before.size.height, 800)) display:YES];
  BOOL defaultW = kSidebarDefaultWidth == 228;
  [w setSidebarWidth:300];
  [w dragSidebarEdgeForTest:-120];  // to 180
  [w dragSidebarEdgeForTest:-40];   // to 140: stops at the minimum
  CGFloat wmin = w.sidebarWidth;
  [w dragSidebarEdgeForTest:600];
  CGFloat wmax = w.sidebarWidth;
  BOOL minW = fabs(wmin - 164) < 0.5, maxW = fabs(wmax - 500) < 0.5;
  // The top row at the minimum: Arc drops the sidebar toggle and reload into a "..." button so back, forward and
  // "..." fit right of the window buttons (shots/arc/3/sidebar-width-min-light.png); at the default all four show.
  [w setSidebarWidth:164];
  NSString* navMin = [w navButtonsLayoutForTest];
  [w setSidebarWidth:228];
  NSString* navDefault = [w navButtonsLayoutForTest];
  BOOL (^fits)(NSString*, CGFloat) = ^BOOL(NSString* layout, CGFloat width) {
    CGFloat lastMax = 70;  // the zoom button ends at 72
    for (NSString* part in [layout componentsSeparatedByString:@" "]) {
      NSArray* xs = [[part componentsSeparatedByString:@"@"].lastObject componentsSeparatedByString:@"-"];
      if (xs.count != 2 || [xs[0] doubleValue] < lastMax || [xs[1] doubleValue] > width) return NO;
      lastMax = [xs[1] doubleValue];
    }
    return layout.length > 0;
  };
  BOOL names = [navMin componentsSeparatedByString:@" "].count == 3;
  BOOL compactTop = [navMin hasPrefix:@"back@"] && [navMin containsString:@"forward@"] && [navMin containsString:@"more@"] &&
                    ![navMin containsString:@"toggle@"] && ![navMin containsString:@"reload@"] && names && fits(navMin, 164);
  BOOL fullTop = [navDefault hasPrefix:@"toggle@"] && [navDefault containsString:@"reload@"] &&
                 ![navDefault containsString:@"more@"] && fits(navDefault, 228);
  [w setSidebarWidth:260];
  BOOL wasHidden = w.sidebarHidden;
  [w dragSidebarEdgeForTest:-200];  // well past the minimum
  BOOL collapses = !wasHidden && w.sidebarHidden;
  if (w.sidebarHidden) [w toggleSidebar:nil];
  After(0.6, ^{
    BOOL keepsWidth = fabs(w.sidebarWidth - 260) < 0.5;
    std::printf("SELFTEST-SIDEBARWIDTH defaultW=%d minW=%d maxW=%d collapses=%d keepsWidth=%d compactTop=%d fullTop=%d\n",
                defaultW, minW, maxW, collapses, keepsWidth, compactTop, fullTop);
    if (!(minW && maxW && collapses && keepsWidth && compactTop && fullTop))
      std::printf("SELFTEST-SIDEBARWIDTH-DEBUG default=%.0f min=%.0f max=%.0f after=%.0f navMin=[%s] navDefault=[%s]\n",
                  kSidebarDefaultWidth, wmin, wmax, w.sidebarWidth, navMin.UTF8String, navDefault.UTF8String);
    std::fflush(stdout);
    [w setSidebarWidth:start];
    [w.window setFrame:before display:YES];
    After(0.5, done);
  });
}

// SELFTEST-NAVBUTTONS: the sidebar's top row as Arc 1.177 draws it at its 228 pt default (shots/arc/3/top-*-hover-*):
// 32 x 32 buttons 7 pt from the top, the toggle at x 77 and back / forward / reload at 122 / 156 / 190. Hovering an
// enabled one shows a rounded square (radius ~6) of black ~7% (light) / white ~8% (dark); a disabled one shows none.
// Each has Arc's tooltip ("Hide sidebar", "Go back", "Go forward", "Reload this page").
// Fields: frames, hoverSquare (toggle and reload, light and dark), noSquareDisabled (back with no history), squareGoes
// (gone when the pointer leaves), tips, iconInk (how dark the icons are, enabled and disabled, light and dark).
static void RunNavButtonsCheck(MainWindowController* w, void (^done)(void)) {
  CGFloat start = w.sidebarWidth;
  [w setSidebarWidth:228];
  ArcSpace* sp = w.currentSpace;
  NSString* scheme = sp.colorScheme;
  NSDictionary* want = @{ @"toggle" : @"77,7,32,32", @"back" : @"122,7,32,32", @"forward" : @"156,7,32,32", @"reload" : @"190,7,32,32" };
  NSMutableString* dbg = [NSMutableString string];
  BOOL frames = YES, tips = YES;
  NSDictionary* wantTip = @{ @"toggle" : @"Hide sidebar", @"back" : @"Go back", @"forward" : @"Go forward", @"reload" : @"Reload this page" };
  for (NSString* k in @[ @"toggle", @"back", @"forward", @"reload" ]) {
    NSDictionary* st = [w navButtonStateForTest:k hovered:NO];
    if (![st[@"frame"] isEqual:want[k]]) frames = NO;
    if (![st[@"tip"] hasPrefix:wantTip[k]]) tips = NO;
    [dbg appendFormat:@" %@=[%@ en=%@ tip=%@]", k, st[@"frame"], st[@"enabled"], st[@"tip"]];
  }
  BOOL hoverSquare = YES, iconInk = YES;
  NSString* off0 = ![[w navButtonStateForTest:@"forward" hovered:NO][@"enabled"] boolValue] ? @"forward" : @"back";
  for (NSString* mode in @[ @"light", @"dark" ]) {
    [w setColorScheme:mode forSpace:sp];
    // Arc's icons (darkest pixel over the sidebar): light 57% black, disabled 22%; dark 60% white, disabled 25%.
    BOOL dark = [mode isEqual:@"dark"];
    double on = [[w navButtonStateForTest:@"toggle" hovered:NO][@"iconAlpha"] doubleValue];
    double dis = [[w navButtonStateForTest:off0 hovered:NO][@"iconAlpha"] doubleValue];
    double wantOn = dark ? 0.60 : 0.57, wantDis = dark ? 0.25 : 0.22;
    if (fabs(on - wantOn) > 0.05 || fabs(dis - wantDis) > 0.05) iconInk = NO;
    [dbg appendFormat:@" %@-ink:on=%.2f off=%.2f", mode, on, dis];
    for (NSString* k in @[ @"toggle", @"reload" ]) {
      NSDictionary* st = [w navButtonStateForTest:k hovered:YES];
      double a = [st[@"alpha"] doubleValue], r = [st[@"radius"] doubleValue];
      if (![st[@"square"] boolValue] || a < 0.05 || a > 0.10 || r < 5 || r > 7) hoverSquare = NO;
      [dbg appendFormat:@" %@-%@:sq=%@ a=%.3f r=%.1f", mode, k, st[@"square"], a, r];
      [w navButtonStateForTest:k hovered:NO];
    }
  }
  [w setColorScheme:scheme forSpace:sp];
  NSString* off = ![[w navButtonStateForTest:@"forward" hovered:NO][@"enabled"] boolValue] ? @"forward" : @"back";
  NSDictionary* dis = [w navButtonStateForTest:off hovered:YES];
  BOOL noSquareDisabled = ![dis[@"enabled"] boolValue] && ![dis[@"square"] boolValue];
  [w navButtonStateForTest:off hovered:NO];
  [w navButtonStateForTest:@"toggle" hovered:YES];
  BOOL squareGoes = ![[w navButtonStateForTest:@"toggle" hovered:NO][@"square"] boolValue];
  std::printf("SELFTEST-NAVBUTTONS frames=%d hoverSquare=%d noSquareDisabled=%d squareGoes=%d tips=%d iconInk=%d\n", frames,
              hoverSquare, noSquareDisabled, squareGoes, tips, iconInk);
  if (!(frames && hoverSquare && noSquareDisabled && tips && iconInk)) std::printf("SELFTEST-NAVBUTTONS-DEBUG%s\n", dbg.UTF8String);
  std::fflush(stdout);
  [w setSidebarWidth:start];
  After(0.3, done);
}

// SELFTEST-PILLLOOK: Arc 1.177's address pill at its 228 pt sidebar (shots/arc/3/pill-*, sidebar-scroll-top-*): x 8,
// 46 pt from the top, 212 x 36, radius 10; fill black 5% (hovered 10%) in light, white 10% (15%) in dark; the domain
// only, 13 pt medium, at ~55% black in light; hover icons like the text, 28 pt apart at the right.
// Fields: frame, radius, fill (both modes, idle and hovered), domainOnly, font, ink, weight, siteIcon, iconInk, buttons.
static void RunPillLookCheck(MainWindowController* w, void (^done)(void)) {
  CGFloat start = w.sidebarWidth;
  [w setSidebarWidth:228];
  BrowserClient::SetTestResponse("https://pill.example.com/some/path?q=1", "<html><title>Pill</title><body>p</body></html>");
  [w openInNewTab:@"https://pill.example.com/some/path?q=1"];
  After(2.5, ^{
    ArcSpace* sp = w.currentSpace;
    NSString* scheme = sp.colorScheme;
    NSMutableString* dbg = [NSMutableString string];
    [w setColorScheme:@"light" forSpace:sp];
    NSDictionary* idle = [w addressPillStateForTest:NO];
    NSDictionary* hov = [w addressPillStateForTest:YES];
    [w setColorScheme:@"dark" forSpace:sp];
    NSDictionary* didle = [w addressPillStateForTest:NO];
    NSDictionary* dhov = [w addressPillStateForTest:YES];
    [w addressPillStateForTest:NO];
    [w setColorScheme:scheme forSpace:sp];
    BOOL frame = [idle[@"frame"] isEqual:@"8,46,212,36"];
    BOOL radius = fabs([idle[@"radius"] doubleValue] - 10) < 0.5;
    BOOL (^near)(id, double) = ^BOOL(id v, double want) { return fabs([v doubleValue] - want) < 0.011; };
    BOOL fill = near(idle[@"fill"], 0.05) && near(hov[@"fill"], 0.10) && near(didle[@"fill"], 0.10) && near(dhov[@"fill"], 0.15);
    BOOL domainOnly = [idle[@"text"] isEqual:@"pill.example.com"];
    BOOL font = [idle[@"font"] doubleValue] == 13;
    BOOL ink = fabs([idle[@"ink"] doubleValue] - 0.55) < 0.025;
    // Arc's text is medium weight; its hover icons (Copy URL, then the site control center as sliders in a rounded
    // square) are drawn like the text (55% black), centred 47 and 19 pt in from the pill's right end.
    BOOL weight = fabs([idle[@"weight"] doubleValue] - NSFontWeightMedium) < 0.01;
    BOOL siteIcon = [idle[@"siteIcon"] boolValue];
    BOOL iconInk = fabs([idle[@"iconInk"] doubleValue] - 0.55) < 0.025;
    BOOL buttons = [idle[@"buttons"] isEqual:@"copy@-47.0 site@-19.0"];
    [dbg appendFormat:@" light=%@ hovered=%@ dark=%@ darkHovered=%@", idle, hov[@"fill"], didle[@"fill"], dhov[@"fill"]];
    std::printf("SELFTEST-PILLLOOK frame=%d radius=%d fill=%d domainOnly=%d font=%d ink=%d weight=%d siteIcon=%d iconInk=%d "
                "buttons=%d\n", frame, radius, fill, domainOnly, font, ink, weight, siteIcon, iconInk, buttons);
    if (!(frame && radius && fill && domainOnly && font && ink && weight && siteIcon && iconInk && buttons))
      std::printf("SELFTEST-PILLLOOK-DEBUG%s\n", [[dbg componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]
                                                    componentsJoinedByString:@""].UTF8String);
    std::fflush(stdout);
    [w setSidebarWidth:start];
    After(0.3, done);
  });
}

// SELFTEST-BOTTOMBAR: Arc 1.177's bottom row (shots/arc/3/sidebar-scroll-bottom-*, bottom-bar-*, arcvm sec3): 32 pt
// buttons 9 pt above the sidebar's bottom, the Library at x 8 and "+" at x 188 (W - 40) at its 228 pt width; the
// Library icon's ink 15 x 16, the "+" 14 x 14 (each within 1 pt); the tab list ends above the row (48 pt up).
// Fields: lib, plus, libInk, plusInk, list.
static void RunBottomBarCheck(MainWindowController* w, void (^done)(void)) {
  CGFloat start = w.sidebarWidth;
  [w setSidebarWidth:228];
  After(0.3, ^{
    NSDictionary* S = [w bottomBarStateForTest];
    BOOL (^near)(NSString*, double, double) = ^BOOL(NSString* v, double ww, double hh) {
      NSArray* p = [v componentsSeparatedByString:@","];
      return p.count == 2 && fabs([p[0] doubleValue] - ww) <= 1 && fabs([p[1] doubleValue] - hh) <= 1;
    };
    BOOL lib = [S[@"lib"] isEqual:@"8,9,32,32"];
    BOOL plus = [S[@"plus"] isEqual:@"188,9,32,32"];
    BOOL libInk = near(S[@"libInk"], 15, 16);
    BOOL plusInk = near(S[@"plusInk"], 14, 14);
    BOOL list = [S[@"listBottom"] doubleValue] == 48;
    std::printf("SELFTEST-BOTTOMBAR lib=%d plus=%d libInk=%d plusInk=%d list=%d\n", lib, plus, libInk, plusInk, list);
    if (!(lib && plus && libInk && plusInk && list))
      std::printf("SELFTEST-BOTTOMBAR-DEBUG lib=%s plus=%s libInk=%s plusInk=%s list=%s\n", [S[@"lib"] UTF8String],
                  [S[@"plus"] UTF8String], [S[@"libInk"] UTF8String], [S[@"plusInk"] UTF8String],
                  [[S[@"listBottom"] description] UTF8String]);
    std::fflush(stdout);
    [w setSidebarWidth:start];
    After(0.3, done);
  });
}

// SELFTEST-LIBRARYRAIL: Arc 1.177's Library (shots/arc/3/bottom-library-*): the sidebar widens to 416 pt; a rail of
// five 96 x 80 tiles at x 8, 100 pt apart and centred between 40 pt from the top and 50 from the bottom (y 155 in an
// 800 pt window): Media, Downloads, Easels & Notes, Spaces, Archived Tabs, the open one filled (white 5% light, 9%
// dark) with its icon in the Space's colour; beside it a list with a search field at x 121, 11 pt down, 288 x 32
// ("Search Media..."); no address pill, top buttons or bottom row, but an Exit Library button (28 x 28 at x 9, 11 pt
// up, arrow.left). It opens on Media the first time and then on the last tile; a tile switches the list; Exit (or the
// Library button again) goes back to the tabs at the width they had, which stays the saved width. The Window menu's
// sections open their tile.
// Fields: width, tiles, frames, selected, fill, accent, search, chrome, exit, tileSwitch, back, saved, reopen, menu.
static void RunLibraryRailCheck(MainWindowController* w, void (^done)(void)) {
  CGFloat start = w.sidebarWidth;
  [w setSidebarWidth:228];
  CGFloat savedBefore = SettingDouble(@"sidebarWidth");
  ArcSpace* sp = w.currentSpace;
  NSString* scheme = sp.colorScheme;
  [w setColorScheme:@"light" forSpace:sp];
  [w hideLibrary];
  [w resetLibraryTileForTest];
  [w showLibrary:nil];
  NSMutableString* dbg = [NSMutableString string];
  After(0.3, ^{
    NSDictionary* L = [w libraryRailStateForTest];
    CGFloat H = [L[@"windowHeight"] doubleValue];
    CGFloat top = round(40 + ((H - 90) - 480) / 2);
    BOOL width = [L[@"width"] doubleValue] == 416 && [L[@"pageGap"] isEqual:L[@"pageGapClosed"]];
    BOOL tiles = [[L[@"titles"] componentsJoinedByString:@","] isEqual:@"Media,Downloads,Easels & Notes,Spaces,Archived Tabs"];
    NSMutableArray* want = [NSMutableArray array];
    for (int i = 0; i < 5; ++i) [want addObject:[NSString stringWithFormat:@"8,%g,96,80", top + 100 * i]];
    BOOL frames = [L[@"frames"] isEqual:want];
    BOOL selected = [L[@"selected"] isEqual:@"Media"] && [L[@"section"] isEqual:@"media"];
    BOOL fillL = [L[@"fill"] isEqual:@"white 0.05 r10"];
    BOOL accent = [L[@"selectedIconTint"] isEqual:L[@"spaceColor"]] && [L[@"otherIconTint"] length] > 0 &&
                  ![L[@"otherIconTint"] isEqual:L[@"spaceColor"]];
    BOOL search = [L[@"search"] isEqual:@"121,11,288,32"] && [L[@"placeholder"] isEqual:@"Search Media..."];
    BOOL chrome = [L[@"chrome"] isEqual:@""];
    BOOL exit = [L[@"exit"] isEqual:@"9,11,28,28 Exit Library arrow.left"];
    [dbg appendFormat:@" width=%@ gap=%@/%@ titles=%@ frames=%@ want0=%@ sel=%@/%@ fill=%@ tint=%@/%@/%@ search=%@ ph=%@ chrome=%@ exit=%@",
                      L[@"width"], L[@"pageGap"], L[@"pageGapClosed"], [L[@"titles"] componentsJoinedByString:@","],
                      [L[@"frames"] componentsJoinedByString:@" "], want[0], L[@"selected"], L[@"section"], L[@"fill"],
                      L[@"selectedIconTint"], L[@"otherIconTint"], L[@"spaceColor"], L[@"search"], L[@"placeholder"], L[@"chrome"],
                      L[@"exit"]];
    [w setColorScheme:@"dark" forSpace:sp];
    After(0.3, ^{
      NSDictionary* D = [w libraryRailStateForTest];
      BOOL fill = fillL && [D[@"fill"] isEqual:@"white 0.09 r10"];
      [dbg appendFormat:@" darkFill=%@", D[@"fill"]];
      [w libraryClickTileForTest:@"Downloads"];
      NSDictionary* T = [w libraryRailStateForTest];
      BOOL tileSwitch = [T[@"selected"] isEqual:@"Downloads"] && [T[@"section"] isEqual:@"downloads"] &&
                        [T[@"placeholder"] isEqual:@"Search Downloads..."] && w.libraryInSidebar;
      [dbg appendFormat:@" switch=%@/%@/%@", T[@"selected"], T[@"section"], T[@"placeholder"]];
      [w libraryExitForTest];
      After(0.3, ^{
        BOOL back = !w.libraryShown && fabs(w.sidebarWidth - 228) < 0.5 && [[w libraryRailStateForTest][@"exit"] isEqual:@"hidden"];
        BOOL saved = fabs(SettingDouble(@"sidebarWidth") - savedBefore) < 0.5;
        [dbg appendFormat:@" afterExit=%.0f shown=%d saved=%.0f/%.0f", w.sidebarWidth, w.libraryShown, SettingDouble(@"sidebarWidth"),
                          savedBefore];
        [w showLibrary:nil];
        NSDictionary* R = [w libraryRailStateForTest];
        BOOL reopen = [R[@"selected"] isEqual:@"Downloads"];
        [w showLibrary:nil];  // the Library button again closes it
        reopen = reopen && !w.libraryShown && fabs(w.sidebarWidth - 228) < 0.5;
        [w showEaselsAndNotes:nil];
        NSDictionary* M = [w libraryRailStateForTest];
        BOOL menu = [M[@"selected"] isEqual:@"Easels & Notes"] && [M[@"placeholder"] isEqual:@"Search Easels & Notes..."];
        [w showArchive:nil];
        NSDictionary* A = [w libraryRailStateForTest];
        menu = menu && [A[@"selected"] isEqual:@"Archived Tabs"] && [A[@"section"] isEqual:@"archive"];
        [dbg appendFormat:@" reopen=%@ menu=%@/%@", R[@"selected"], M[@"selected"], A[@"selected"]];
        [w hideLibrary];
        [w setColorScheme:scheme forSpace:sp];
        [w setSidebarWidth:start];
        std::printf("SELFTEST-LIBRARYRAIL width=%d tiles=%d frames=%d selected=%d fill=%d accent=%d search=%d chrome=%d exit=%d "
                    "tileSwitch=%d back=%d saved=%d reopen=%d menu=%d\n", width, tiles, frames, selected, fill, accent, search,
                    chrome, exit, tileSwitch, back, saved, reopen, menu);
        if (!(width && tiles && frames && selected && fill && accent && search && chrome && exit && tileSwitch && back && saved &&
              reopen && menu))
          std::printf("SELFTEST-LIBRARYRAIL-DEBUG%s\n", dbg.UTF8String);
        std::fflush(stdout);
        After(0.3, done);
      });
    });
  });
}

// SELFTEST-TODAYHEADER: Arc 1.177's Pinned/Today divider, Clear and "+ New Tab" (shots/arc/3/today-divider-clear-*,
// clear-hover-*, new-tab-row-hover-*, sidebar-whole-*), at a 228 pt sidebar: the header is 60 pt (the line 29.5 pt
// above the New Tab text's middle); the line runs x 18-210, black / white 15%, 52.5 pt above the first Today pill's
// top, and while Clear shows it stops 11 pt before it; Clear is
// 10 pt bold text with no icon, its right end at 210, grey (50%), darker (85% light / 80% dark) under the pointer;
// "+" centred at x 25, "New Tab" 14 pt regular from x 45, both 50%. (Fonts rendered and diffed against Arc's pixels.)
// Over the line (above the row) Clear shows but the New Tab pill stays plain, as in Arc.
// A click on the row opens the command bar for a new tab; on the line, nothing.
// Fields: height, line, lineShort, clearPlace, clearLook, clearInk, clearHover, newTab, hoverArea, click.
static void RunTodayHeaderCheck(MainWindowController* w, void (^done)(void)) {
  CGFloat start = w.sidebarWidth;
  [w setSidebarWidth:228];
  ArcSpace* sp = w.currentSpace;
  NSString* scheme = sp.colorScheme;
  [w setColorScheme:@"light" forSpace:sp];
  BOOL tidy = SettingBool(kSettingMaxTidyTabs);
  SettingSetBool(kSettingMaxTidyTabs, NO);  // Arc's reference has Arc Max off: Clear alone
  BOOL added = NO;
  if (sp.unpinned.children.count == 0) {  // Clear only shows with Today tabs
    [w openInNewTab:@"about:blank" background:YES];
    added = YES;
  }
  After(0.4, ^{
    // Arc: a click on "+ New Tab" opens the command bar for a new tab; a click on the line above it does nothing.
    NSTableCellView* hc = nil;
    {
      NSOutlineView* ov = [w valueForKey:@"_outline"];
      NSInteger hr = [ov rowForItem:sp.unpinned];
      hc = hr >= 0 ? [ov viewAtColumn:0 row:hr makeIfNecessary:YES] : nil;
    }
    CGFloat hh = NSHeight(hc.bounds);
    NSPoint onRow = NSMakePoint(60, hc.flipped ? hh - 20 : 20), onLine = NSMakePoint(60, hc.flipped ? 6 : hh - 6);
    [w clickSidebarItemForTest:sp.unpinned atCellPoint:onLine clicks:1];
    BOOL lineClick = ![w commandBarOpenForNewTabForTest];
    [w hideCommandBar];
    [w clickSidebarItemForTest:sp.unpinned atCellPoint:onRow clicks:1];
    BOOL rowClick = [w commandBarOpenForNewTabForTest];
    [w hideCommandBar];
    NSDictionary* lineHover = [w todayHoverAtLine:YES];
    NSDictionary* rowHover = [w todayHoverAtLine:NO];
    NSDictionary* A = [w todayHeaderStateForTest:NO clearHovered:NO];
    NSDictionary* B = [w todayHeaderStateForTest:YES clearHovered:NO];
    NSDictionary* C = [w todayHeaderStateForTest:YES clearHovered:YES];
    [w setColorScheme:@"dark" forSpace:sp];
    After(0.3, ^{
      NSDictionary* D = [w todayHeaderStateForTest:YES clearHovered:YES];
      [w todayHeaderStateForTest:NO clearHovered:NO];
      BOOL height = [A[@"height"] doubleValue] == 60 && fabs([A[@"dividerToNewTab"] doubleValue] - 29.5) <= 0.5;
      BOOL line = [A[@"divider"] isEqual:@"18,210"] && [A[@"lineInk"] isEqual:@"0.15/0.15"] &&
                  fabs([A[@"lineToPill"] doubleValue] - 52.5) <= 0.5;
      NSArray* cl = [B[@"clear"] componentsSeparatedByString:@","];
      NSArray* dl = [B[@"divider"] componentsSeparatedByString:@","];
      BOOL clearPlace = cl.count == 2 && fabs([cl[1] doubleValue] - 210) <= 0.5;
      BOOL lineShort = cl.count == 2 && dl.count == 2 && [dl[0] doubleValue] == 18 &&
                       fabs([dl[1] doubleValue] - ([cl[0] doubleValue] - 11)) <= 0.5;
      BOOL clearLook = [B[@"clearLook"] isEqual:@"10 bold image=0"];
      BOOL clearInk = fabs([B[@"clearInk"] doubleValue] - 0.5) < 0.01;
      BOOL clearHover = fabs([C[@"clearInk"] doubleValue] - 0.85) < 0.01 && fabs([D[@"clearInk"] doubleValue] - 0.8) < 0.01;
      BOOL newTab = fabs([A[@"newTabTextX"] doubleValue] - 45) <= 0.5 && fabs([A[@"newTabIconMid"] doubleValue] - 25) <= 1 &&
                    fabs([A[@"newTabInk"] doubleValue] - 0.5) < 0.01 && [A[@"newTabFont"] isEqual:@"14 regular"];
      // "+ New Tab" was drawn white on a light sidebar after a switch from dark (test Mac, Dec 17): its ink was fixed
      // when the row was made. It follows the mode as drawn now, in both modes.
      BOOL newTabFollows = [A[@"newTabInkFollows"] boolValue] && [D[@"newTabInkFollows"] boolValue];
      // Over the line: Clear shows and the New Tab pill stays plain; over the row: both.
      BOOL hoverArea = [lineHover[@"clear"] boolValue] && ![lineHover[@"pill"] boolValue] && [rowHover[@"clear"] boolValue] &&
                       [rowHover[@"pill"] boolValue];
      BOOL click = rowClick && lineClick;
      std::printf("SELFTEST-TODAYHEADER height=%d line=%d lineShort=%d clearPlace=%d clearLook=%d clearInk=%d clearHover=%d "
                  "newTab=%d newTabFollows=%d hoverArea=%d click=%d\n", height, line, lineShort, clearPlace, clearLook, clearInk,
                  clearHover, newTab, newTabFollows, hoverArea, click);
      if (!hoverArea)
        std::printf("SELFTEST-TODAYHEADER-DEBUG line=%s row=%s\n",
                    [[lineHover description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String,
                    [[rowHover description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String);
      if (!click) std::printf("SELFTEST-TODAYHEADER-DEBUG rowClick=%d lineClick=%d\n", rowClick, lineClick);
      if (!(height && line && lineShort && clearPlace && clearLook && clearInk && clearHover && newTab && newTabFollows && hoverArea && click))
        std::printf("SELFTEST-TODAYHEADER-DEBUG A=%s B=%s C=%s D=%s\n",
                    [[A description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String,
                    [[B description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String,
                    [[C[@"clearInk"] description] UTF8String], [[D[@"clearInk"] description] UTF8String]);
      std::fflush(stdout);
      if (added && sp.unpinned.children.count) [w closeSidebarTab:sp.unpinned.children.firstObject];
      SettingSetBool(kSettingMaxTidyTabs, tidy);
      [w setColorScheme:scheme forSpace:sp];
      [w setSidebarWidth:start];
      After(0.3, done);
    });
  });
}

// SELFTEST-TABROW: Arc 1.177's tab rows (shots/arc/3/tab-row-hover-*, tab-row-close-hover-*) at a 228 pt sidebar:
// rows 41 pt apart, the pill 212 x 36 at x 8 with radius 8; the favicon 16 x 16 at x 18 (sidebar-whole-*'s real
// icons), centred on the pill; the title 14 pt regular, its text from x 44 (rendered and diffed against Arc's pixels: 14 regular
// differs by 1,081, 13 semibold by 74,570); under the pointer a cross (10 pt) whose 22 x 22 hover square is centred at
// x 201.5 on the pill's middle.
// Pinned rows are drawn as Today's.
// Fields: pitch, pill, favicon, title, close, cross, fade (the long-title ending), fills, pinned.
static void RunTabRowCheck(MainWindowController* w, void (^done)(void)) {
  CGFloat start = w.sidebarWidth;
  [w setSidebarWidth:228];
  ArcSpace* sp = w.currentSpace;
  NSUInteger before = sp.unpinned.children.count;
  [w openInNewTab:@"about:blank" background:YES];
  [w openInNewTab:@"about:blank" background:YES];
  After(0.5, ^{
    ArcItem* longItem = sp.unpinned.children.count > before ? sp.unpinned.children.lastObject : nil;
    longItem.title = @"A long page title that runs well past the end of the row";  // as a user rename
    longItem.renamed = YES;
    [w reloadSidebarItemForTest:longItem];
  });
  // Measured once both new rows are in the list (a fixed 1 s missed them on a loaded CI runner: every field 0, PR #289's
  // run 50027848156); if they never come, it says why.
  NSOutlineView* ov = [w valueForKey:@"_outline"];
  BOOL (^ready)(void) = ^BOOL {
    if (sp.unpinned.children.count < before + 2) return NO;
    for (NSUInteger i = 0; i < 2; i++)
      if ([ov rowForItem:sp.unpinned.children[i]] < 0) return NO;
    return YES;
  };
  After(1.0, ^{
   WaitUntil(ready, 10, ^{
    if (!ready()) {
      ArcItem* f = sp.unpinned.children.count > before ? sp.unpinned.children.firstObject : nil;
      std::printf("SELFTEST-TABROW-DEBUG rows before=%lu now=%lu row=%ld todayRow=%ld expanded=%d sameSpace=%d\n",
                  (unsigned long)before, (unsigned long)sp.unpinned.children.count, (long)(f ? [ov rowForItem:f] : -9),
                  (long)[ov rowForItem:sp.unpinned], [ov isItemExpanded:sp.unpinned], w.currentSpace == sp);
    }
    ArcItem* item = sp.unpinned.children.count > before ? sp.unpinned.children.firstObject : nil;
    NSDictionary* A = item ? [w tabRowStateForTest:item hovered:YES closeHovered:YES] : @{};
    [w tabRowStateForTest:item hovered:NO closeHovered:NO];
    NSArray* pill = [A[@"pill"] componentsSeparatedByString:@","];
    NSArray* fav = [A[@"favicon"] componentsSeparatedByString:@","];
    NSArray* cl = [A[@"close"] componentsSeparatedByString:@","];
    CGFloat pillMid = pill.count == 4 ? [pill[1] doubleValue] + [pill[3] doubleValue] / 2 : -1;
    BOOL pitch = [A[@"pitch"] doubleValue] == 41;
    BOOL pillOK = pill.count == 4 && [pill[0] doubleValue] == 8 && [pill[2] doubleValue] == 212 && [pill[3] doubleValue] == 36 &&
                  [A[@"radius"] doubleValue] == 8;
    BOOL favicon = fav.count == 4 && fabs([fav[0] doubleValue] - 18) <= 0.5 && fabs([fav[2] doubleValue] - 16) <= 0.5 &&
                   fabs([fav[3] doubleValue] - 16) <= 0.5 && fabs([fav[1] doubleValue] + 8 - pillMid) <= 0.5;
    // Arc's text starts at 44: "httpbin" ink from x 45, less "h"'s 1.18 side bearing.
    BOOL title = fabs([A[@"titleX"] doubleValue] - 44) < 0.25 && [A[@"titleFont"] isEqual:@"14 regular"];
    BOOL close = cl.count == 4 && fabs([cl[0] doubleValue] + [cl[2] doubleValue] / 2 - 201.5) < 0.25 && [cl[2] doubleValue] == 22 &&
                 [cl[3] doubleValue] == 22 && fabs([cl[1] doubleValue] + 11 - pillMid) <= 0.5;
    BOOL cross = [A[@"cross"] isEqual:@"13 bold 0.57"];
    // A long title ends in "..." inside the pill (Arc 1.177's sidebar-whole-* "Keepi...", and Omar's Arc 1.169
    // screenshot), and with the cross shown never runs under its square.
    ArcItem* longItem = nil;
    for (ArcItem* t in sp.unpinned.children)
      if (t.renamed && [t.title hasPrefix:@"A long page title"]) longItem = t;
    NSDictionary* L = longItem ? [w tabRowStateForTest:longItem hovered:NO closeHovered:NO] : @{};
    NSDictionary* LH = longItem ? [w tabRowStateForTest:longItem hovered:YES closeHovered:NO] : @{};
    [w tabRowStateForTest:longItem hovered:NO closeHovered:NO];
    NSArray* lc = [LH[@"close"] componentsSeparatedByString:@","];
    BOOL fade = ![L[@"fades"] boolValue] && [L[@"truncates"] boolValue] && [L[@"titleEnd"] doubleValue] <= 220 &&
                lc.count == 4 && [LH[@"titleEnd"] doubleValue] <= [lc[0] doubleValue] + 0.5;
    // Pinned rows are drawn as Today's (Arc: the same rows above the line).
    // Measured once the row has moved (the pin animates it).
    if (item) {
      [w showItem:item];
      [w togglePin:nil];
    }
    After(0.8, ^{
    NSDictionary* P = @{};
    if (item && [sp.pinned.children containsObject:item]) {
      P = [w tabRowStateForTest:item hovered:YES closeHovered:YES];
      [w tabRowStateForTest:item hovered:NO closeHovered:NO];
      [w showItem:item];
      [w togglePin:nil];
    }
    auto noY = ^NSString*(NSString* r) {
      NSArray* c = [r componentsSeparatedByString:@","];
      return c.count == 4 ? [NSString stringWithFormat:@"%@,%@,%@", c[0], c[2], c[3]] : @"";
    };
    BOOL pinned = P.count && [noY(P[@"pill"]) isEqual:noY(A[@"pill"])] && [noY(P[@"favicon"]) isEqual:noY(A[@"favicon"])] &&
                  [noY(P[@"close"]) isEqual:noY(A[@"close"])] && [P[@"titleX"] isEqual:A[@"titleX"]] &&
                  [P[@"titleFont"] isEqual:A[@"titleFont"]] && [P[@"cross"] isEqual:A[@"cross"]] &&
                  [P[@"pitch"] doubleValue] == 41;
    if (!pinned)
      std::printf("SELFTEST-TABROW-DEBUG pinned=%s\n", [[P description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String);
    // Arc 1.177's pills (shots/arc/3/tab-row-hover-*): light selected white ~75%, hovered black ~5%; dark (Arc's colour
    // assets) 20% / 12% of Arc's near-white.
    BOOL fills = [A[@"fills"] isEqual:@"light sel=255,255,255,0.75 hov=0,0,0,0.05 dark sel=250,251,255,0.20 hov=250,251,255,0.12"];
    std::printf("SELFTEST-TABROW pitch=%d pill=%d favicon=%d title=%d close=%d cross=%d fade=%d fills=%d pinned=%d\n", pitch,
                pillOK, favicon, title, close, cross, fade, fills, pinned);
    if (!fade || !fills)
      std::printf("SELFTEST-TABROW-DEBUG fills=%s long=%s/%s/%s hovered=%s/%s close=%s\n", [A[@"fills"] UTF8String],
                  [[L[@"fades"] description] UTF8String], [[L[@"truncates"] description] UTF8String],
                  [[L[@"titleEnd"] description] UTF8String], [[LH[@"fades"] description] UTF8String],
                  [[LH[@"titleEnd"] description] UTF8String], [LH[@"close"] description].UTF8String);
    if (!(pitch && pillOK && favicon && title && close && cross && fade && fills && pinned))
      std::printf("SELFTEST-TABROW-DEBUG %s\n", [[A description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String);
    std::fflush(stdout);
    After(0.5, ^{
      while (sp.unpinned.children.count > before) [w closeSidebarTab:sp.unpinned.children.firstObject];
      [w setSidebarWidth:start];
      After(0.3, done);
    });
    });
   });
  });
}

// SELFTEST-SPACETITLE: Arc 1.177's Space title row (shots/arc/3/space-title-hover-*, sidebar-whole-*; shots/arc/4/
// new-space-created-*), at a 228 pt sidebar: a 212 x 36 row at x 8, 11-12 pt under the Favorites, the first pinned row
// one row (41 pt) under its middle. The name 13 pt semibold at 50%, its cap top 13 pt down; with no icon its text starts
// at x 15.5 ("Work" ink at 16), and under the pointer at x 44.3 ("Space 1" ink at 45, less S's 0.7 side bearing). A
// Space's icon sits centred at x 26 on the row's middle with the name at 44.3 beside it; under the pointer the chevron
// takes the icon's place (centred x 26) and "..." shows centred at x 202, both black / white 57%.
// Fields: row, spacing, name, rest, hover, icon, iconHover.
static void RunSpaceTitleCheck(MainWindowController* w, void (^done)(void)) {
  CGFloat startWidth = w.sidebarWidth;
  ArcSpace* start = w.currentSpace;
  [w setSidebarWidth:228];
  ArcSpace* sp = [w createSpaceNamed:@"Title Space"];
  [w switchToSpace:sp];
  [w openInNewTab:@"about:blank" background:NO];
  ArcItem* pin = sp.unpinned.children.firstObject;
  [w showItem:pin];
  [w togglePin:nil];
  After(1.0, ^{
    NSDictionary* R = [w spaceTitleStateForTest];
    [w setSpaceHeaderHoveredForTest:YES];
    After(0.5, ^{
      NSDictionary* H = [w spaceTitleStateForTest];
      [w setSpaceHeaderHoveredForTest:NO];
      [w setIconSymbol:@"star.fill" forSpace:sp];
      After(0.5, ^{
        NSDictionary* I = [w spaceTitleStateForTest];
        [w setSpaceHeaderHoveredForTest:YES];
        After(0.5, ^{
          NSDictionary* IH = [w spaceTitleStateForTest];
          [w setSpaceHeaderHoveredForTest:NO];
          auto nums = ^NSArray*(NSString* s) {
            return [[s componentsSeparatedByString:@" "].firstObject componentsSeparatedByString:@","];
          };
          auto word = ^double(NSString* s, NSUInteger i) {
            NSArray* p = [s componentsSeparatedByString:@" "];
            return p.count > i ? [p[i] doubleValue] : -1;
          };
          NSArray* row = nums(R[@"row"]);
          CGFloat rowTop = row.count == 4 ? [row[1] doubleValue] : -100, rowMid = rowTop + 18;
          auto at = ^BOOL(NSString* s, CGFloat x) {
            NSArray* p = nums(s);
            return p.count == 2 && fabs([p[0] doubleValue] - x) <= 0.5 && fabs([p[1] doubleValue] - rowMid) <= 0.5;
          };
          BOOL rowOK = row.count == 4 && [row[0] doubleValue] == 8 && [row[2] doubleValue] == 212 && [row[3] doubleValue] == 36;
          CGFloat grid = [R[@"gridBottom"] doubleValue];
          BOOL spacing = fabs(rowTop - grid - 11.5) <= 1 && fabs([R[@"firstPinnedMid"] doubleValue] - rowMid - 41) <= 0.5;
          BOOL name = [R[@"nameFont"] isEqual:@"13 semibold"] && [R[@"nameInk"] isEqual:@"0.50"] &&
                      fabs([R[@"capTop"] doubleValue] - (rowTop + 13)) <= 0.5;
          BOOL rest = [R[@"icon"] isEqual:@"none"] && fabs([R[@"nameX"] doubleValue] - 15.5) <= 0.5 &&
                      word(R[@"chevron"], 1) < 0.05 && word(R[@"more"], 1) < 0.05;
          BOOL hover = fabs([H[@"nameX"] doubleValue] - 44.3) <= 0.5 && at(H[@"chevron"], 26) && word(H[@"chevron"], 1) > 0.95 &&
                       word(H[@"chevron"], 2) == 0.57 && at(H[@"more"], 202) && word(H[@"more"], 1) > 0.95 &&
                       word(H[@"more"], 2) == 0.57;
          BOOL icon = at(I[@"icon"], 26) && word(I[@"icon"], 1) > 0.95 && fabs([I[@"nameX"] doubleValue] - 44.3) <= 0.5 &&
                      word(I[@"chevron"], 1) < 0.05;
          BOOL iconHover = word(IH[@"icon"], 1) < 0.05 && word(IH[@"chevron"], 1) > 0.95 &&
                           fabs([IH[@"nameX"] doubleValue] - 44.3) <= 0.5;
          std::printf("SELFTEST-SPACETITLE row=%d spacing=%d name=%d rest=%d hover=%d icon=%d iconHover=%d\n", rowOK, spacing,
                      name, rest, hover, icon, iconHover);
          if (!(rowOK && spacing && name && rest && hover && icon && iconHover))
            std::printf("SELFTEST-SPACETITLE-DEBUG R=%s H=%s I=%s IH=%s\n",
                        [[R description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String,
                        [[H description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String,
                        [[I description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String,
                        [[IH description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String);
          std::fflush(stdout);
          [w switchToSpace:start];
          [w deleteSpace:sp];
          [w setSidebarWidth:startWidth];
          After(0.5, done);
        });
      });
    });
  });
}

// SELFTEST-PEEKBUTTONS: with the sidebar hidden, the floating sidebar that slides out shows the window's close,
// minimise and zoom buttons in its top row, as Arc's does (shots/arc/2/sidebar-hidden-edge-hover-*). With Chrome-style
// pages the floating sidebar is a window of its own above the page and covered NotArc's real buttons (test Mac, Dec 17).
// Fields: shown (at each button's spot, the top window has a visible button there), acts (that button closes, minimises
// or zooms NotArc's window, not the floating sidebar's), placed (the three sit on the sidebar's top row, left to right,
// inside the floating sidebar), gone (once it hides, NotArc's own buttons are hidden again, no stray copies on screen).
static void RunPeekButtonsPass(MainWindowController* w, void (^done)(BOOL shown, BOOL acts, BOOL placed, BOOL gone, NSString* dbg));
// Two passes: as the window is, then zoomed to fill the screen (its top under the menu bar, its left at the screen's
// edge: the CI screen's windows sit like that, and the floating sidebar's window must not be pushed down there).
static void RunPeekButtonsCheck(MainWindowController* w, void (^done)(void)) {
  NSWindow* win = w.window;
  NSRect was = win.frame;
  RunPeekButtonsPass(w, ^(BOOL s1, BOOL a1, BOOL p1, BOOL g1, NSString* d1) {
    [win setFrame:win.screen.visibleFrame display:NO];
    After(0.4, ^{
      RunPeekButtonsPass(w, ^(BOOL s2, BOOL a2, BOOL p2, BOOL g2, NSString* d2) {
        [win setFrame:was display:NO];
        BOOL shown = s1 && s2, acts = a1 && a2, placed = p1 && p2, gone = g1 && g2;
        std::printf("SELFTEST-PEEKBUTTONS shown=%d acts=%d placed=%d gone=%d\n", shown, acts, placed, gone);
        if (!(shown && acts && placed && gone)) std::printf("SELFTEST-PEEKBUTTONS-DEBUG%s | zoomed:%s\n", d1.UTF8String, d2.UTF8String);
        std::fflush(stdout);
        After(0.3, done);
      });
    });
  });
}
static void RunPeekButtonsPass(MainWindowController* w, void (^done)(BOOL shown, BOOL acts, BOOL placed, BOOL gone, NSString* dbg)) {
  NSWindow* win = w.window;
  BOOL wasHidden = [w sidebarHidden];
  if (!wasHidden) [w toggleSidebar:nil];
  After(0.6, ^{
    [w beginSidebarPeekForTest];
    After(0.6, ^{
      BOOL shown = YES, acts = YES, placed = YES;
      NSMutableString* dbg = [NSMutableString string];
      NSPoint toggle = [w sidebarToggleScreenPoint];  // the top row's sidebar toggle, right of the three buttons
      CGFloat lastX = -1;
      SEL acts3[3] = {@selector(performClose:), @selector(performMiniaturize:), @selector(performZoom:)};
      NSWindowButton kinds[3] = {NSWindowCloseButton, NSWindowMiniaturizeButton, NSWindowZoomButton};
      for (int i = 0; i < 3; ++i) {
        NSButton* real = [win standardWindowButton:kinds[i]];
        NSPoint at = [win convertPointToScreen:[real convertPoint:NSMakePoint(NSMidX(real.bounds), NSMidY(real.bounds)) toView:nil]];
        NSWindow* top = [w topWindowAtScreenPointForTest:at];
        NSView* frameView = top.contentView.superview ?: top.contentView;
        NSView* hit = [frameView hitTest:[top convertPointFromScreen:at]];
        while (hit && ![hit isKindOfClass:NSButton.class]) hit = hit.superview;
        NSButton* b = (NSButton*)hit;
        BOOL visible = b && !b.hidden && b.alphaValue > 0.5 && !real.hidden;
        BOOL right = b && ((b == real && top == win) || (b.action == acts3[i] && b.target == win));
        [dbg appendFormat:@" b%d:top=%@ hit=%@ realHidden=%d action=%@", i, top == win ? @"main" : NSStringFromClass(top.class),
                          b ? NSStringFromClass(b.class) : @"nil", real.hidden, b ? NSStringFromSelector(b.action) : @"-"];
        if (!visible) shown = NO;
        if (!right) acts = NO;
        NSRect panel = w.sidebarToggleWindow.frame;
        if (at.x <= lastX || at.x >= toggle.x || !NSPointInRect(at, panel) || fabs(at.y - toggle.y) > 1) placed = NO;
        if (i == 0) [dbg appendFormat:@" close@%.1f,%.1f toggle@%.1f,%.1f panelX=%.1f", at.x, at.y, toggle.x, toggle.y, NSMinX(panel)];
        // As docked: the close button's centre 19.5 pt in from the sidebar's left edge (Arc: 20).
        if (i == 0 && fabs(at.x - (NSMinX(panel) + [w sidebarPeekInsetForTest] + 19.5)) > 1) placed = NO;
        lastX = at.x;
      }
      [w endSidebarPeekForTest];
      After(0.4, ^{
        BOOL gone = YES;
        for (NSWindow* x in NSApp.windows)
          if (x != win && x.isVisible && x.parentWindow == win && [x isKindOfClass:NSPanel.class]) gone = NO;
        for (NSWindowButton k : {NSWindowCloseButton, NSWindowMiniaturizeButton, NSWindowZoomButton})
          if (![win standardWindowButton:k].hidden && [w sidebarHidden] && ![w toolbarShown]) gone = NO;
        if (!wasHidden) [w toggleSidebar:nil];
        done(shown, acts, placed, gone, dbg);
      });
    });
  });
}

// SELFTEST-FULLSCREENLAYOUT: the page card in macOS full screen, as in Arc 1.177 (test Mac, Dec 17,
// shots/arc/2/fullscreen-*). shownInset: with the sidebar shown it stays docked and the card keeps its 10 pt inset and
// radius. hiddenFills: with the sidebar hidden the card fills the whole screen, edge to edge, square corners.
// edgeReachable: the 6 pt edge strip is the top window at the screen's left edge, above the page.
// peekNoButtons: the floating sidebar there has no window buttons (macOS shows them only with the menu bar).
// exitBack: out of full screen, the hidden sidebar's card has its 10 pt margin and radius again.
static void RunFullScreenLayoutCheck(MainWindowController* w, void (^done)(void)) {
  NSWindow* win = w.window;
  // ways: every way in reaches macOS full screen (Omar, Dec 15): View > Enter Full Screen on Ctrl+Cmd+F (Fn/Globe+F
  // runs that menu item), and the green button, which macOS makes a full-screen button for a resizable window that
  // allows full screen (seen filling the test Mac's 1728x1117 screen all three ways, arcvm/sec2_notarc_full.json).
  NSMenuItem* enter = nil;
  for (NSMenuItem* top in NSApp.mainMenu.itemArray)
    for (NSMenuItem* it in top.submenu.itemArray)
      if (it.action == @selector(toggleFullScreen:)) enter = it;
  NSWindowCollectionBehavior cb = win.collectionBehavior;
  BOOL ways = enter && [enter.keyEquivalent isEqualToString:@"f"] &&
              (enter.keyEquivalentModifierMask & (NSEventModifierFlagCommand | NSEventModifierFlagControl)) ==
                  (NSEventModifierFlagCommand | NSEventModifierFlagControl) &&
              (win.styleMask & NSWindowStyleMaskResizable) && !(cb & NSWindowCollectionBehaviorFullScreenNone) &&
              !(cb & NSWindowCollectionBehaviorFullScreenAuxiliary) && [win standardWindowButton:NSWindowZoomButton] != nil;
  if ([w sidebarHidden]) [w toggleSidebar:nil];
  [w setNativeFullScreenForTest:YES];
  NSRect b = win.contentView.bounds, c = w.pageCardFrame;
  BOOL shownInset = NSMinX(c) == w.sidebarWidth && NSMaxX(b) - NSMaxX(c) == 10 && NSMinY(c) == 10 &&
                    NSMaxY(b) - NSMaxY(c) == 10 && w.pageCardRadius == 8;
  NSString* shownDbg = NSStringFromRect(c);
  [w toggleSidebar:nil];
  After(0.5, ^{
    NSRect c2 = w.pageCardFrame, b2 = win.contentView.bounds;
    BOOL hiddenFills = NSEqualRects(c2, b2) && w.pageCardRadius == 0;
    NSString* hiddenDbg = NSStringFromRect(c2);
    // edgeReachable: the page now reaches the screen's left edge, so the edge strip must stay on top of it (Chrome-style
    // pages are windows above this one) or hovering there could never bring the sidebar back.
    NSRect wf = win.frame;
    NSPoint edge = NSMakePoint(NSMinX(wf) + 2, NSMidY(wf));
    NSWindow* top = [w topWindowAtScreenPointForTest:edge];
    BOOL edgeReachable = top && [w edgeStripWindowForTest] == top;
    [w beginSidebarPeekForTest];
    After(0.5, ^{
      BOOL peekNoButtons = [w.sidebarPeekState hasPrefix:@"peeking=1"];
      NSWindow* panel = w.sidebarToggleWindow;
      for (NSView* v in @[ panel.contentView ?: [NSView new] ])
        for (NSView* sub in v.subviews)
          for (NSView* x in sub.subviews)
            if ([x isKindOfClass:NSButton.class] && ((NSButton*)x).action == @selector(performClose:) && !x.isHiddenOrHasHiddenAncestor)
              peekNoButtons = NO;
      [w endSidebarPeekForTest];
      [w setNativeFullScreenForTest:NO];
      After(0.3, ^{
        NSRect c3 = w.pageCardFrame, b3 = win.contentView.bounds;
        BOOL exitBack = NSMinX(c3) == 10 && NSMaxX(b3) - NSMaxX(c3) == 10 && NSMinY(c3) == 10 &&
                        NSMaxY(b3) - NSMaxY(c3) == 10 && w.pageCardRadius == 8;
        [w toggleSidebar:nil];
        std::printf("SELFTEST-FULLSCREENLAYOUT ways=%d shownInset=%d hiddenFills=%d edgeReachable=%d peekNoButtons=%d exitBack=%d\n",
                    ways, shownInset, hiddenFills, edgeReachable, peekNoButtons, exitBack);
        if (!(ways && shownInset && hiddenFills && edgeReachable && peekNoButtons && exitBack))
          std::printf("SELFTEST-FULLSCREENLAYOUT-DEBUG bounds=%s shown=%s hidden=%s exit=%s\n", NSStringFromRect(b).UTF8String,
                      shownDbg.UTF8String, hiddenDbg.UTF8String, NSStringFromRect(c3).UTF8String);
        std::fflush(stdout);
        done();
      });
    });
  });
}

// SELFTEST-TOOLBARLOOK: View > Show Toolbar (Shift+Cmd+D) as in Arc 1.177 (test Mac, Dec 17,
// shots/arc/2/toolbar-mode-*). inCard: a 32 pt bar is the top of the page card (same left and width, 10 pt under the
// window top), the page right under it. nav: back, forward, reload at its left, centred 21 / 58 / 95 pt into the card
// and on the bar's middle. right: Site Controls then Split View at its right end. domain: the site (host without "www.")
// centred on the card, a link icon left of it, #616161 text. look: #f3f3f3 bar with a #e2e2e2 line under it, in light
// and dark alike. lean: the sidebar drops its address pill and back / forward / reload, keeps its toggle, and what's
// under the pill moves up 46 pt. back: hiding the toolbar brings the sidebar's pill and buttons back.
static void RunToolbarLookCheck(MainWindowController* w, void (^done)(void)) {
  if ([w sidebarHidden]) [w toggleSidebar:nil];
  BOOL wasShown = [w toolbarShown];
  if (wasShown) [w toggleToolbar:nil];
  NSDictionary* before = [w toolbarLookForTest];
  [w toggleToolbar:nil];
  After(0.4, ^{
    NSDictionary* d = [w toolbarLookForTest];
    NSRect bar = [d[@"bar"] rectValue], card = [d[@"page"] rectValue], b = [d[@"bounds"] rectValue];
    BOOL inCard = [w toolbarShown] && NSMinX(bar) == NSMinX(card) && NSWidth(bar) == NSWidth(card) &&
                  NSMaxY(bar) == NSMaxY(b) - 10 && NSHeight(bar) == 32 && NSMaxY(card) == NSMinY(bar);
    NSArray* btns = d[@"buttons"];
    BOOL nav = btns.count >= 3, right = btns.count == 5;
    NSArray* want = @[ @"goBack:", @"goForward:", @"reloadPage:" ];
    CGFloat cx[3] = {21, 58, 95};
    for (NSUInteger i = 0; nav && i < 3; ++i) {
      NSRect f = [btns[i][@"frame"] rectValue];
      if (![btns[i][@"action"] isEqual:want[i]] || fabs(NSMidX(f) - NSMinX(bar) - cx[i]) > 1 || fabs(NSMidY(f) - NSMidY(bar)) > 1)
        nav = NO;
    }
    if (right) {
      NSRect f3 = [btns[3][@"frame"] rectValue], f4 = [btns[4][@"frame"] rectValue];
      right = [btns[3][@"action"] isEqual:@"showSiteSettings:"] && [btns[4][@"action"] isEqual:@"addVerticalSplit:"] &&
              NSMaxX(f3) <= NSMinX(f4) && NSMaxX(bar) - NSMaxX(f4) <= 8 && NSMaxX(bar) - NSMaxX(f4) >= 2;
    }
    NSRect label = [d[@"domainFrame"] rectValue], icon = [d[@"iconFrame"] rectValue];
    NSString* host = [NSURL URLWithString:d[@"url"] ?: @""].host ?: @"";
    if ([host hasPrefix:@"www."]) host = [host substringFromIndex:4];
    BOOL domain = [d[@"domain"] isEqual:host] && fabs(NSMidX(label) - NSMidX(card)) <= 1 && NSMaxX(icon) <= NSMinX(label) &&
                  NSMinX(label) - NSMaxX(icon) <= 12 && fabs(NSMidY(icon) - NSMidY(bar)) <= 1.5 &&
                  [d[@"domainInk"] isEqual:@"616161"];
    BOOL look = [d[@"barColor"] isEqual:@"f3f3f3"] && [d[@"lineColor"] isEqual:@"e2e2e2"];
    BOOL lean = [d[@"pillHidden"] boolValue] && [d[@"navHidden"] boolValue] && ![d[@"toggleHidden"] boolValue] &&
                ![before[@"pillHidden"] boolValue] && [before[@"contentTop"] doubleValue] - [d[@"contentTop"] doubleValue] == 46;
    NSAppearance* oldLook = w.window.appearance;
    w.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    After(0.3, ^{
      NSDictionary* dk = [w toolbarLookForTest];
      BOOL lookDark = [dk[@"barColor"] isEqual:@"f3f3f3"] && [dk[@"lineColor"] isEqual:@"e2e2e2"] &&
                      [dk[@"domainInk"] isEqual:@"616161"];
      w.window.appearance = oldLook;
      [w toggleToolbar:nil];
      After(0.3, ^{
        NSDictionary* a = [w toolbarLookForTest];
        BOOL back = ![w toolbarShown] && ![a[@"pillHidden"] boolValue] && ![a[@"navHidden"] boolValue] &&
                    [a[@"contentTop"] isEqual:before[@"contentTop"]];
        if (wasShown) [w toggleToolbar:nil];
        std::printf("SELFTEST-TOOLBARLOOK inCard=%d nav=%d right=%d domain=%d look=%d lookDark=%d lean=%d back=%d\n", inCard,
                    nav, right, domain, look, lookDark, lean, back);
        if (!(inCard && nav && right && domain && look && lookDark && lean && back))
          std::printf("SELFTEST-TOOLBARLOOK-DEBUG before=%s shown=%s dark=%s\n",
                      [before description].UTF8String, [d description].UTF8String, [dk description].UTF8String);
        std::fflush(stdout);
        done();
      });
    });
  });
}

// SELFTEST-NEWWINDOWLOOK: File > New Window as in Arc 1.177 (test Mac, Dec 17, shots/arc/2/new-window-*, arcvm/sec2d.json).
// cascade: the new window is the same size, 29 pt right of and 29 pt below the one it came from. pill: with no page
// shown its address pill reads "Search or Enter URL..." (Arc's placeholder). restored: saved and opened again (next
// launch), it comes back at that size and place. closed: both extra windows are gone afterwards.
// The window is first made 800x500 and centred on its screen, so there's room below and right of it to cascade (a window
// filling the screen, as on the CI Mac, has none).
static NSRect RoomToCascade(NSWindow* win) {
  NSRect was = win.frame, vf = (win.screen ?: NSScreen.mainScreen).visibleFrame;
  [win setFrame:NSMakeRect(round(NSMidX(vf) - 400), round(NSMidY(vf) - 250), 800, 500) display:NO];
  return was;
}
static void RunNewWindowLookCheck(MainWindowController* w, void (^done)(void)) {
  NSUInteger before = [MainWindowController openWindowCount];
  NSRect was = RoomToCascade(w.window);
  [w newWindow:nil];
  After(0.6, ^{
    MainWindowController* w2 = nil;
    for (MainWindowController* x in [MainWindowController allWindowControllersForTest])
      if (x != w && !x.isMainWindowController) w2 = x;
    NSRect f = w.window.frame, g = w2.window.frame;
    BOOL cascade = w2 && NSEqualSizes(f.size, g.size) && NSMinX(g) - NSMinX(f) == 29 && NSMaxY(f) - NSMaxY(g) == 29;
    BOOL pill = w2 && !w2.shownItem && [w2.sidebarAddressPlaceholder isEqualToString:@"Search or Enter URL..."];
    NSArray<NSDictionary*>* list = [MainWindowController windowStateList];
    [w2.window close];
    After(0.5, ^{
      NSArray<MainWindowController*>* again = [w restoreWindowsFromList:list];
      MainWindowController* w3 = again.firstObject;
      BOOL restored = again.count == 1 && NSEqualRects(w3.window.frame, g);
      NSString* dbg = [NSString stringWithFormat:@"main=%@ new=%@ again=%@ placeholder=%@", NSStringFromRect(f), NSStringFromRect(g),
                                                 NSStringFromRect(w3.window.frame), w2.sidebarAddressPlaceholder];
      [w3.window close];
      After(0.5, ^{
        BOOL closed = [MainWindowController openWindowCount] == before;
        [w.window setFrame:was display:NO];
        std::printf("SELFTEST-NEWWINDOWLOOK cascade=%d pill=%d restored=%d closed=%d\n", cascade, pill, restored, closed);
        if (!(cascade && pill && restored && closed)) std::printf("SELFTEST-NEWWINDOWLOOK-DEBUG %s\n", dbg.UTF8String);
        std::fflush(stdout);
        done();
      });
    });
  });
}

// SELFTEST-INCOGNITOLOOK: File > New Incognito Window as in Arc 1.177 (test Mac, Dec 17, shots/arc/2/incognito-window-*,
// arcvm/sec2d.json). window: a full browser window (not a Little window), same size, cascaded +29, +29. frame: an
// opaque #0d0f13 frame and an empty #1e2023 page card, dark in light mode too. sidebar: "Incognito Tabs" heading, no
// Favorites, no Pinned section, the pill reads "Search or Enter URL...". apart: its Space is its own (not added to the
// other windows' Spaces, not saved with the windows). memory: its tab runs in the in-memory incognito profile.
// wiped: closing it closes the window and forgets that profile.
static void RunIncognitoLookCheck(MainWindowController* w, void (^done)(void)) {
  NSUInteger before = [MainWindowController openWindowCount], spacesBefore = w.spaces.count;
  NSRect was = RoomToCascade(w.window);
  [w newIncognitoWindow:nil];
  After(1.0, ^{
    MainWindowController* iw = nil;
    for (MainWindowController* x in [MainWindowController allWindowControllersForTest])
      if (x.isIncognito) iw = x;
    NSRect f = w.window.frame, g = iw.window.frame;
    BOOL window = iw && NSEqualSizes(f.size, g.size) && NSMinX(g) - NSMinX(f) == 29 && NSMaxY(f) - NSMaxY(g) == 29;
    NSDictionary* d = [iw incognitoLookForTest];
    BOOL frame = [d[@"frameColor"] isEqual:@"0d0f13"] && [d[@"frameCover"] doubleValue] == 1 && [d[@"cardFill"] isEqual:@"1e2023"] &&
                 [d[@"appearance"] isEqual:NSAppearanceNameDarkAqua];
    BOOL sidebar = [d[@"title"] isEqual:@"Incognito Tabs"] && ![d[@"favorites"] boolValue] && ![d[@"pinned"] boolValue] &&
                   [iw.sidebarAddressPlaceholder isEqualToString:@"Search or Enter URL..."];
    BOOL apart = iw && w.spaces.count == spacesBefore && ![w.spaces containsObject:iw.currentSpace];
    for (NSDictionary* s in [MainWindowController windowStateList])
      if ([s[@"space"] isEqual:iw.currentSpace.spaceID]) apart = NO;
    [iw openInNewTab:@"about:blank"];
    After(1.5, ^{
      BOOL memory = [iw shownTabUsesIncognitoContextForTest] && ![w incognitoContextIsOnDisk];
      NSString* dbg = [NSString stringWithFormat:@"main=%@ incog=%@ look=%@ shown=%@ tabs=%lu", NSStringFromRect(f), NSStringFromRect(g), d,
                                                 iw.shownItem.url, (unsigned long)iw.currentSpace.allTabs.count];
      [iw.window close];
      After(0.5, ^{
        BOOL wiped = [MainWindowController openWindowCount] == before && [w incognitoWindowCount] == 0 && ![w incognitoContextAliveForTest];
        [w.window setFrame:was display:NO];
        std::printf("SELFTEST-INCOGNITOLOOK window=%d frame=%d sidebar=%d apart=%d memory=%d wiped=%d\n", window, frame, sidebar,
                    apart, memory, wiped);
        if (!(window && frame && sidebar && apart && memory && wiped))
          std::printf("SELFTEST-INCOGNITOLOOK-DEBUG %s\n", [dbg stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String);
        std::fflush(stdout);
        done();
      });
    });
  });
}

// Arc 1.177 (shots/arc/3/favorites-empty-*): no Favorites shows a dashed 212 x 95 box at the grid's place
// (8 pt in, 90 pt down the sidebar), "Drag to add Favorites" with a star badge; its x closes it for good, in every window.
static void RunFavoritesHintCheck(MainWindowController* w, void (^done)(void)) {
  CGFloat startWidth = w.sidebarWidth;
  [w setSidebarWidth:228];
  SettingSetBool(kSettingFavoritesHintDismissed, NO);
  // Favorites belong to the profile, not the Space: set the test profile's aside while the box is checked.
  NSMutableArray<ArcItem*>* favs = w.currentSpace.favorites.children;
  NSArray<ArcItem*>* kept = [favs copy];
  [favs removeAllObjects];
  [w updateFavoritesGrid];
  After(0.6, ^{
    BOOL shown = w.favoritesHintShownForTest;
    NSRect f = w.favoritesHintFrameForTest;
    BOOL box = NSMinX(f) == 8 && NSWidth(f) == 212 && NSHeight(f) == 95 && NSMinY(f) == 90;
    [w clickFavoritesHintCloseForTest];
    After(0.3, ^{
      BOOL closed = !w.favoritesHintShownForTest && SettingBool(kSettingFavoritesHintDismissed) &&
                    NSHeight(w.favoritesHintFrameForTest) == 0;
      std::printf("SELFTEST-FAVHINT shown=%d box=%d closes=%d\n", shown, box, closed);
      if (!shown || !box || !closed) std::printf("SELFTEST-FAVHINT-DEBUG frame=%s\n", NSStringFromRect(f).UTF8String);
      std::fflush(stdout);
      SettingSetBool(kSettingFavoritesHintDismissed, YES);
      [favs addObjectsFromArray:kept];
      [w updateFavoritesGrid];
      [w setSidebarWidth:startWidth];
      After(0.3, done);
    });
  });
}

// Arc 1.177 (shots/arc/3/sidebar-scroll-{top,bottom}-*): a long list scrolls on its own under the fixed pill, Favorites
// and Space title, above the fixed bottom bar, with an overlay scroller and no fade at either edge.
static void RunSidebarScrollCheck(MainWindowController* w, void (^done)(void)) {
  NSUInteger before = w.currentSpace.unpinned.children.count;
  for (int i = 0; i < 24; ++i) [w openInNewTab:[NSString stringWithFormat:@"about:blank#scroll-%d", i] background:YES];
  After(1.0, ^{
    NSDictionary* d = [w sidebarScrollToEndForTest];
    BOOL overlay = w.sidebarScrollerIsOverlay;
    std::printf("SELFTEST-SIDEBARSCROLL overflows=%d scrolls=%d fixedTopBottom=%d noFades=%d overlay=%d\n", [d[@"overflows"] boolValue],
                [d[@"scrolled"] boolValue], [d[@"fixed"] boolValue], ![d[@"fades"] boolValue], overlay);
    std::fflush(stdout);
    NSMutableArray* extra = [NSMutableArray array];
    for (ArcItem* t in w.currentSpace.unpinned.children)
      if ([t.url hasPrefix:@"about:blank#scroll-"]) [extra addObject:t];
    [w archiveItems:extra];
    (void)before;
    After(0.5, done);
  });
}

// SELFTEST-HOVERPRESS (section 20, Arc 1.177 shots/arc/20/row-*, button-*): rowPress: a pressed tab row already shows
// the selected look (light: the white pill with its shadow; dark: the selected white 20%), not a faint tint;
// navHover: a top button (toggle, back, forward, reload) shows its rounded square on hover, black 7% in light, white 8%
// in dark; navPress: held down it gets darker, black 9% / white 10%; tips: "Hide sidebar ⌘S", "Go back ⌘[",
// "Go forward ⌘]", "Reload this page ⌘R".
static void RunHoverPressCheck(MainWindowController* w, void (^done)(void));

// SELFTEST-DEFAULTTHEME (section 21, Arc 1.177 over a plain grey desktop, shots/arc/21/nocolour-grey-desk-*): a Space
// with no colour of its own still has Arc's tint. light: a lavender gradient (#C9C5F2 to #DCCFE8 at 39%, so it renders
// near Arc's #D1CFE7 / #DBD4E3 and SEETHROUGH's 60% still shows) and tab titles in navy #090C4F; dark: the indigo
// #120C39 to #140D40 and lavender #DAD9FE titles; themed: a Space's own colour turns it off.
static void RunDefaultThemeCheck(MainWindowController* w, void (^done)(void)) {
  ArcSpace* sp = w.currentSpace;
  NSString* scheme = sp.colorScheme;
  NSArray* colors = sp.themeColors;
  double intensity = sp.themeIntensity;
  [w setTheme:nil intensity:0 forSpace:sp];
  [w openInNewTab:@"about:blank#dt"];
  After(0.4, ^{
    ArcItem* t = w.shownItem;
    [w setColorScheme:@"light" forSpace:sp];
    NSDictionary* L = [w defaultThemeForTest:t];
    [w setColorScheme:@"dark" forSpace:sp];
    NSDictionary* D = [w defaultThemeForTest:t];
    [w setColorScheme:@"light" forSpace:sp];
    [w setTheme:@[ @"#FF8800" ] intensity:0.5 forSpace:sp];
    NSDictionary* T = [w defaultThemeForTest:t];
    [w setTheme:colors intensity:intensity forSpace:sp];
    [w setColorScheme:scheme forSpace:sp];
    [w closeCurrentTab];
    BOOL light = [L[@"shown"] boolValue] && [L[@"top"] isEqual:@"C9C5F2"] && [L[@"bottom"] isEqual:@"DCCFE8"] &&
                 fabs([L[@"cover"] doubleValue] - 0.39) < 0.005 &&
                 [L[@"text"] isEqual:@"090C4F"];
    BOOL dark = [D[@"shown"] boolValue] && [D[@"top"] isEqual:@"120C39"] && [D[@"bottom"] isEqual:@"140D40"] &&
                [D[@"text"] isEqual:@"DAD9FE"];
    BOOL themed = ![T[@"default"] boolValue] && ![T[@"text"] isEqual:@"090C4F"];
    std::printf("SELFTEST-DEFAULTTHEME light=%d dark=%d themed=%d\n", light, dark, themed);
    if (!(light && dark && themed))
      std::printf("SELFTEST-DEFAULTTHEME-DEBUG L=%s D=%s T=%s\n", L.description.UTF8String, D.description.UTF8String,
                  T.description.UTF8String);
    std::fflush(stdout);
    done();
  });
}

// Arc 1.177 (shots/arc/3/space-dots-*): hovering a Space's dot shows a 32 pt rounded square (radius 6) behind it, black
// 10% in light, white 8% in dark, gone when the pointer leaves; its tip is "<Space> ⌃<n>".
static void RunSpaceDotHoverCheck(MainWindowController* w, void (^done)(void)) {
  ArcSpace* sp = w.currentSpace;
  NSString* scheme = sp.colorScheme;
  BOOL square = YES;
  NSMutableString* dbg = [NSMutableString string];
  for (NSString* mode in @[ @"light", @"dark" ]) {
    [w setColorScheme:mode forSpace:sp];
    NSDictionary* d = [w spaceDotHoverForTest:0 hovered:YES];
    BOOL dark = [mode isEqual:@"dark"];
    if (![d[@"shown"] boolValue] || [d[@"size"] doubleValue] != 32 || [d[@"radius"] doubleValue] != 6 ||
        fabs([d[@"alpha"] doubleValue] - (dark ? 0.08 : 0.10)) > 0.005 || fabs([d[@"white"] doubleValue] - (dark ? 1 : 0)) > 0.01)
      square = NO;
    [dbg appendFormat:@" %@=%@", mode, d];
  }
  NSDictionary* off = [w spaceDotHoverForTest:0 hovered:NO];
  BOOL goes = off.count && ![off[@"shown"] boolValue];
  BOOL tip = [off[@"tip"] hasSuffix:@" \u23031"] && [off[@"switcherShown"] boolValue];
  [w setColorScheme:scheme forSpace:sp];
  std::printf("SELFTEST-SPACEDOTHOVER square=%d goes=%d tip=%d\n", square, goes, tip);
  if (!square || !goes || !tip) std::printf("SELFTEST-SPACEDOTHOVER-DEBUG%s tip=%s\n", [dbg stringByReplacingOccurrencesOfString:@"\n" withString:@""].UTF8String,
                                            [off[@"tip"] UTF8String]);
  std::fflush(stdout);
  After(0.3, ^{ RunHoverPressCheck(w, done); });
}

// SELFTEST-NOICON (section 21, Arc 1.177 shots/arc/21/sidebar-rows-*): a tab whose site has no icon shows a 14 pt
// rounded square (radius 3), no globe and no letter: the Space's accent at 29% in light, white 26% in dark. A split's
// panes with no icon show a grey one (black 14% in light). A tab with an icon keeps it.
static void RunNoIconCheck(MainWindowController* w, void (^done)(void)) {
  ArcSpace* sp = w.currentSpace;
  NSString* scheme = sp.colorScheme;
  BrowserClient::SetTestResponse("https://noicon.example/", "<html><head><title>No icon</title></head><body>x</body></html>");
  [w openInNewTab:@"https://noicon.example/a"];
  After(0.8, ^{
    ArcItem* t = w.shownItem;
    BOOL light = NO, dark = NO;
    NSMutableString* dbg = [NSMutableString string];
    for (NSString* mode in @[ @"light", @"dark" ]) {
      [w setColorScheme:mode forSpace:sp];
      NSDictionary* d = [w sidebarRowIconForTest:t];
      [dbg appendFormat:@" %@=%@", mode, d];
      BOOL shape = [d[@"noIcon"] boolValue] && [d[@"size"] isEqual:@"14x14"] && [d[@"radius"] doubleValue] == 3;
      if ([mode isEqual:@"light"]) {
        NSColor* accent = [w noIconAccentForTest];
        light = shape && fabs([d[@"alpha"] doubleValue] - 0.29) < 0.01 && [d[@"rgb"] isEqual:[w hexForTest:accent]];
      } else {
        dark = shape && fabs([d[@"alpha"] doubleValue] - 0.26) < 0.01 && [d[@"rgb"] isEqual:@"FFFFFF"];
      }
    }
    [w setColorScheme:scheme forSpace:sp];
    [w closeCurrentTab];
    BrowserClient::SetTestResponse("https://noicon.example/", "");
    NSDictionary* pane = [w splitPaneNoIconForTest:NO];
    BOOL split = [pane[@"rgb"] isEqual:@"000000"] && fabs([pane[@"alpha"] doubleValue] - 0.14) < 0.01;
    std::printf("SELFTEST-NOICON light=%d dark=%d split=%d\n", light, dark, split);
    if (!(light && dark && split)) std::printf("SELFTEST-NOICON-DEBUG%s\n", [dbg stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String);
    std::fflush(stdout);
    done();
  });
}

static void RunHoverPressCheck(MainWindowController* w, void (^done)(void)) {
  ArcSpace* sp = w.currentSpace;
  NSString* scheme = sp.colorScheme;
  [w openInNewTab:@"about:blank#hp1"];
  [w openInNewTab:@"about:blank#hp2"];
  After(0.4, ^{
    ArcItem* shown = w.shownItem;
    ArcItem* other = nil;
    for (ArcItem* t in sp.unpinned.children)
      if (t != shown) other = t;
    BOOL rowPress = shown && other, navHover = YES, navPress = YES, tips = YES;
    NSMutableString* dbg = [NSMutableString string];
    auto field = ^NSString*(NSString* style, NSString* key) {
      for (NSString* kv in [style componentsSeparatedByString:@" "])
        if ([kv hasPrefix:[key stringByAppendingString:@"="]]) return [kv substringFromIndex:key.length + 1];
      return @"";
    };
    for (NSString* mode in @[ @"light", @"dark" ]) {
      BOOL dark = [mode isEqual:@"dark"];
      [w setColorScheme:mode forSpace:sp];
      NSString* sel = [w sidebarRowStyleForItem:shown];
      [w pressSidebarItem:other down:YES];
      NSString* pr = [w sidebarRowStyleForItem:other];
      BOOL lifted = [w sidebarRowLiftedForItem:other];
      [w pressSidebarItem:other down:NO];
      if (![field(pr, @"lum") isEqual:field(sel, @"lum")] || ![field(pr, @"alpha") isEqual:field(sel, @"alpha")] ||
          lifted != !dark)
        rowPress = NO;
      [dbg appendFormat:@" %@: sel=[%@] pressed=[%@]", mode, sel, pr];
      for (NSString* action in @[ @"toggleSidebar:", @"goBack:", @"goForward:", @"reloadPage:" ]) {
        NSDictionary* h = [w navButtonSquareForTest:action hovered:YES pressed:NO];
        NSDictionary* p = [w navButtonSquareForTest:action hovered:YES pressed:YES];
        NSDictionary* off = [w navButtonSquareForTest:action hovered:NO pressed:NO];
        BOOL always = [action isEqual:@"toggleSidebar:"] || [action isEqual:@"reloadPage:"];
        if (always && ![h[@"enabled"] boolValue]) navHover = navPress = NO;
        if (![h[@"enabled"] boolValue]) continue;  // a disabled button shows nothing, as in Arc
        double wantH = dark ? 0.08 : 0.07, wantP = dark ? 0.10 : 0.09, white = dark ? 1 : 0;
        if (![h[@"shown"] boolValue] || fabs([h[@"alpha"] doubleValue] - wantH) > 0.005 ||
            fabs([h[@"white"] doubleValue] - white) > 0.01 || [h[@"radius"] doubleValue] != 6 || [off[@"shown"] boolValue])
          navHover = NO;
        if (![p[@"shown"] boolValue] || fabs([p[@"alpha"] doubleValue] - wantP) > 0.005 ||
            fabs([p[@"white"] doubleValue] - white) > 0.01)
          navPress = NO;
        if (!navHover || !navPress) [dbg appendFormat:@" %@ %@ hover=%@ press=%@", mode, action, h, p];
      }
    }
    NSDictionary* want = @{ @"toggleSidebar:" : @"Hide sidebar  \u2318S", @"goBack:" : @"Go back  \u2318[",
                            @"goForward:" : @"Go forward  \u2318]", @"reloadPage:" : @"Reload this page  \u2318R" };
    for (NSString* action in want)
      if (![[w navButtonSquareForTest:action hovered:NO pressed:NO][@"tip"] isEqual:want[action]]) tips = NO;
    [w setColorScheme:scheme forSpace:sp];
    std::printf("SELFTEST-HOVERPRESS rowPress=%d navHover=%d navPress=%d tips=%d\n", rowPress, navHover, navPress, tips);
    if (!(rowPress && navHover && navPress && tips))
      std::printf("SELFTEST-HOVERPRESS-DEBUG%s\n", [dbg stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String);
    std::fflush(stdout);
    RunNoIconCheck(w, ^{ RunDefaultThemeCheck(w, done); });
  });
}

void RunWindowSidebarChecks(MainWindowController* window, void (^then)(void)) {
  RunStatusBubbleCheck(window, ^{ RunReduceMotionCheck(window, ^{ RunToastLookCheck(window, ^{ RunSidebarDoubleClickCheck(window, ^{ RunWindowMinSizeCheck(window, ^{ RunWindowDragCheck(window, ^{ RunLoadingBarCheck(window, ^{ RunSidebarWidthCheck(window, ^{ RunNavButtonsCheck(window, ^{ RunPillLookCheck(window, ^{ RunBottomBarCheck(window, ^{ RunLibraryRailCheck(window, ^{ RunTodayHeaderCheck(window, ^{ RunTabRowCheck(window, ^{ RunSpaceTitleCheck(window, ^{ RunPeekButtonsCheck(window, ^{ RunFullScreenLayoutCheck(window, ^{ RunToolbarLookCheck(window, ^{ RunNewWindowLookCheck(window, ^{ RunIncognitoLookCheck(window, ^{ RunFavoritesHintCheck(window, ^{ RunSidebarScrollCheck(window, ^{ RunSpaceDotHoverCheck(window, ^{ RunArcMotionCheck(window, then); }); }); }); }); }); }); }); }); }); }); }); }); }); }); }); }); }); }); }); }); }); }); });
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
  if ([only isEqualToString:@"spacetitle"]) {
    After(3, ^{ RunSpaceTitleCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"tabrow"]) {
    After(3, ^{ RunTabRowCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"spacedothover"]) {
    After(3, ^{ RunSpaceDotHoverCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"sidebarscroll"]) {
    After(3, ^{ RunSidebarScrollCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"defaulttheme"]) {
    After(3, ^{ RunDefaultThemeCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"noicon"]) {
    After(3, ^{ RunNoIconCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"hoverpress"]) {
    After(3, ^{ RunHoverPressCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"favhint"]) {
    After(3, ^{ RunFavoritesHintCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"arcmotion"]) {
    After(3, ^{ RunArcMotionCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"incognitolook"]) {
    After(3, ^{ RunIncognitoLookCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"newwindowlook"]) {
    After(3, ^{ RunNewWindowLookCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"toolbarlook"]) {
    After(3, ^{ RunToolbarLookCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"fullscreenlayout"]) {
    After(3, ^{ RunFullScreenLayoutCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"peekbuttons"]) {
    After(3, ^{ RunPeekButtonsCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"todayheader"]) {
    After(3, ^{ RunTodayHeaderCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"libraryrail"]) {
    After(3, ^{ RunLibraryRailCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"bottombar"]) {
    After(3, ^{ RunBottomBarCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"pilllook"]) {
    After(3, ^{ RunPillLookCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"navbuttons"]) {
    BrowserClient::SetTestResponse("https://nav.example/", "<html><title>Nav</title><body>n</body></html>");
    [window openInNewTab:@"https://nav.example/"];
    After(4, ^{ RunNavButtonsCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"sidebarwidth"]) {
    After(3, ^{ RunSidebarWidthCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"loadingbar"]) {
    [window openInNewTab:@"https://example.com/"];
    After(4, ^{ RunLoadingBarCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"windowdragareas"]) {
    After(3, ^{ RunWindowDragCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"windowminsize"]) {
    After(3, ^{ RunWindowMinSizeCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"sidebardoubleclick"]) {
    After(3, ^{ RunSidebarDoubleClickCheck(window, done); });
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
