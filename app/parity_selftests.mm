#import "app/parity_selftests.h"

#include <cstdio>

#import "app/arc_import.h"
#import "app/browser_client.h"
#import "app/chrome_page.h"
#import "app/main_window.h"

// SELFTEST-HISTORYPAGE: History (Cmd+Y, File > Show History) is a page in a new Today tab, as in Arc ("Opens your
// History in a new Today tab."; Arc's arc://history is Chromium's own history page). Arc turns Chromium's history
// clusters off (its disableHistoryClusters flag is 1), so the page has no "By date / By group" tabs.
// Fields: chromePages (the run has Chrome-style pages on), tab (the shown tab is chrome://history), today (it's the
// new first row of Today), noWindow (no separate History window), page (Chromium's history app loaded), noGroupTabs,
// visit (a page visited just before is listed on it).
static void RunHistoryPageCheck(MainWindowController* w, void (^done)(void)) {
  ArcSpace* space = [w currentSpace];
  BrowserClient::SetTestResponse("https://history-a.example/",
                                 "<html><head><title>History Parity A</title></head><body>A</body></html>");
  [w openInNewTab:@"https://history-a.example/visit"];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    NSUInteger before = space.unpinned.children.count;
    [w showHistory:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      ArcItem* t = [w shownItem];
      BOOL tab = [t.url hasPrefix:@"chrome://history"];
      BOOL today = space.unpinned.children.count == before + 1 && space.unpinned.children.firstObject == t;
      BOOL noWindow = YES;
      for (NSWindow* win in NSApp.windows)
        if (win.isVisible && [win.title hasPrefix:@"History"]) noWindow = NO;
      if (tab)
        [w runJS:@"(() => {"
                 @" const all = (root, sel, out = []) => { root.querySelectorAll('*').forEach(e => {"
                 @"   if (e.matches(sel)) out.push(e); if (e.shadowRoot) all(e.shadowRoot, sel, out); }); return out; };"
                 @" const a = document.querySelector('history-app');"
                 @" const rows = all(document, 'history-item').filter(i => (i.item && i.item.title) === 'History Parity A');"
                 @" document.title = 'hp:' + (a ? 1 : 0) + ':' + (a && a.showTabs_ ? 1 : 0) + ':' + rows.length; })()"
            inItem:t];
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        NSString* title = t.liveTitle ?: @"-";
        NSArray* f = [title componentsSeparatedByString:@":"];
        BOOL page = f.count == 4 && [f[1] isEqual:@"1"];
        BOOL noGroupTabs = page && [f[2] isEqual:@"0"];
        BOOL visit = page && [f[3] intValue] >= 1;
        std::printf("SELFTEST-HISTORYPAGE chromePages=%d tab=%d today=%d noWindow=%d page=%d noGroupTabs=%d visit=%d\n",
                    ChromePagesEnabled(), tab, today, noWindow, page, noGroupTabs, visit);
        if (!tab || !page || !noGroupTabs || !visit)
          std::printf("SELFTEST-HISTORYPAGE-DEBUG url=%s title=%s\n", t.url.UTF8String ?: "-", title.UTF8String);
        std::fflush(stdout);
        BrowserClient::SetTestResponse("https://history-a.example/", "");
        done();
      });
    });
  });
}

BOOL RunParitySelfTest(MainWindowController* window, NSString* only, void (^done)(void)) {
  if ([only isEqualToString:@"historypage"]) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      RunHistoryPageCheck(window, done);
    });
    return YES;
  }
  return NO;
}
