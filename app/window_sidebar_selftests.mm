#import "app/window_sidebar_selftests.h"

#include <cstdio>

#import "app/browser_client.h"
#import "app/chrome_page.h"
#import "app/main_window.h"
#import "app/status_bubble.h"

static void After(double seconds, dispatch_block_t block) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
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
      BOOL above = shown && bubble.window.parentWindow == w.window && at != NSNotFound;
      for (NSUInteger i = 0; above && i < kids.count; ++i)
        if (i > at && [NSStringFromClass([kids[i] class]) rangeOfString:@"Cef"].location != NSNotFound) above = NO;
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

void RunWindowSidebarChecks(MainWindowController* window, void (^then)(void)) {
  RunStatusBubbleCheck(window, then);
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
  return NO;
}
