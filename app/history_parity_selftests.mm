#import "app/history_parity_selftests.h"

#include <cstdio>

#import "app/browser_client.h"
#import "app/chrome_page.h"
#import "app/main_window.h"

// Arc's History is Chromium's own history page (arc://history, the same history-app in Arc 1.177's resources.pak),
// so these checks drive that page in NotArc the way a person would and compare it with what Arc does.

// Deep query through shadow roots, for test JS.
static NSString* const kDeepAll =
    @"const all = (r, s, o = []) => { r.querySelectorAll('*').forEach(e => { if (e.matches(s)) o.push(e);"
    @" if (e.shadowRoot) all(e.shadowRoot, s, o); }); return o; };"
    @" const rows = () => all(document, 'history-item').filter(i => i.item && !i.hidden).map(i => i.item.title);";

static void HistPollTitle(ArcItem* t, NSString* prefix, int tries, void (^got)(NSString*)) {
  NSString* title = t.liveTitle ?: @"";
  if ([title hasPrefix:prefix] || tries <= 0) return got(title);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    HistPollTitle(t, prefix, tries - 1, got);
  });
}

static void After(double secs, dispatch_block_t b) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
}

// A Today tab whose address starts with `prefix`, other than the ones in `old`.
static ArcItem* TodayTabWithURLPrefix(MainWindowController* w, NSString* prefix, NSArray* old) {
  for (ArcItem* i in [w currentSpace].unpinned.children)
    if (![old containsObject:i] && [i.url hasPrefix:prefix]) return i;
  return nil;
}

// SELFTEST-HISTORYARC: the History page reads and behaves as Arc's does.
// label: the page's own menu names the app ("$AppName$ history" in Arc's strings: "Arc history", so "NotArc
// history"; stock Chromium says "Chromium history"). listed: two pages just visited are on it. search: the page's
// search address (arc://history/?q=, chrome://history/?q= here) lists only the matches. cmdClick: Cmd-click on a row
// opens it in a new Today tab behind the History tab, which stays shown; middle: a middle click does the same. click:
// a plain click opens the page in the History tab itself. remove: a row's menu > Remove from history takes it off.
// arcScheme: typing Arc's own address, arc://history, opens the History page.
static void RunHistoryArcCheck(MainWindowController* w, void (^done)(void)) {
  BrowserClient::SetTestResponse("https://hist-a.example/",
                                 "<html><head><title>Parity Hist Alpha</title></head><body>alpha</body></html>");
  BrowserClient::SetTestResponse("https://hist-b.example/",
                                 "<html><head><title>Parity Hist Bravo</title></head><body>bravo</body></html>");
  [w openInNewTab:@"https://hist-a.example/a"];
  After(1.5, ^{
    [w openInNewTab:@"https://hist-b.example/b"];
    After(2, ^{
      [w showHistory:nil];
      ArcItem* h = [w shownItem];
      After(3, ^{
        [w runJS:[NSString stringWithFormat:@"(() => { %@"
                     @" all(document, 'cr-lazy-render-lit#drawer').forEach(d => d.get && d.get());"
                     @" setTimeout(() => { const a = all(document, 'a#history');"
                     @"  document.title = 'hl|' + (a.length ? a[0].textContent.trim() : '-') + '|' + rows().join(','); }, 400);"
                     @"})()", kDeepAll]
            inItem:h];
        HistPollTitle(h, @"hl|", 10, ^(NSString* t1) {
          NSArray* f1 = [t1 componentsSeparatedByString:@"|"];
          BOOL label = f1.count == 3 && [f1[1] isEqualToString:@"NotArc history"];
          BOOL listed = f1.count == 3 && [f1[2] containsString:@"Parity Hist Alpha"] && [f1[2] containsString:@"Parity Hist Bravo"];
          [w loadURL:@"chrome://history/?q=Bravo" inItem:h];
          After(2.5, ^{
            [w runJS:[NSString stringWithFormat:@"(() => { %@ document.title = 'hs|' + rows().join(','); })()", kDeepAll] inItem:h];
            HistPollTitle(h, @"hs|", 10, ^(NSString* t2) {
              BOOL search = [t2 containsString:@"Parity Hist Bravo"] && ![t2 containsString:@"Parity Hist Alpha"];
              [w loadURL:@"chrome://history/" inItem:h];
              After(2.5, ^{
                [w runJS:[NSString stringWithFormat:@"(() => { %@"
                             @" const at = n => { const i = all(document, 'history-item').find(x => x.item && x.item.title === n);"
                             @"  const a = i && i.shadowRoot.querySelector('#link'); if (!a) return '-|-';"
                             @"  a.scrollIntoViewIfNeeded(); const r = a.getBoundingClientRect();"
                             @"  return Math.round(r.left + Math.min(40, r.width / 2)) + '|' + Math.round(r.top + r.height / 2); };"
                             @" document.title = 'hr|' + at('Parity Hist Alpha') + '|' + at('Parity Hist Bravo'); })()", kDeepAll]
                    inItem:h];
                HistPollTitle(h, @"hr|", 10, ^(NSString* t3) {
                  NSArray* r = [t3 componentsSeparatedByString:@"|"];
                  int ax = r.count == 5 ? [r[1] intValue] : 0, ay = r.count == 5 ? [r[2] intValue] : 0;
                  int bx = r.count == 5 ? [r[3] intValue] : 0, by = r.count == 5 ? [r[4] intValue] : 0;
                  NSUInteger before = [w currentSpace].unpinned.children.count;
                  NSArray* old = [[w currentSpace].unpinned.children copy];
                  [w clickPageForTest:h x:ax y:ay middle:NO command:YES];
                  After(2, ^{
                    ArcItem* na = TodayTabWithURLPrefix(w, @"https://hist-a.example/", old);
                    BOOL cmdClick = ax > 0 && na && [w shownItem] == h &&
                                    [w currentSpace].unpinned.children.count == before + 1;
                    [w clickPageForTest:h x:bx y:by middle:YES command:NO];
                    After(2, ^{
                      ArcItem* nb = TodayTabWithURLPrefix(w, @"https://hist-b.example/", old);
                      BOOL middle = bx > 0 && nb && [w shownItem] == h &&
                                    [w currentSpace].unpinned.children.count == before + 2;
                      NSUInteger beforeClick = [w currentSpace].unpinned.children.count;
                      [w clickPageForTest:h x:ax y:ay];
                      After(2, ^{
                        BOOL click = ax > 0 && [w shownItem] == h && [[w currentURL] hasPrefix:@"https://hist-a.example/"] &&
                                     [w currentSpace].unpinned.children.count == beforeClick;
                        std::printf("SELFTEST-HISTORYARC-DEBUG rects=%s afterClick=%s tabs=%lu->%lu\n", t3.UTF8String,
                                    [w currentURL].UTF8String ?: "-", (unsigned long)before,
                                    (unsigned long)[w currentSpace].unpinned.children.count);
                        [w loadURL:@"chrome://history/" inItem:h];
                        After(2.5, ^{
                          [w runJS:[NSString stringWithFormat:@"(() => { %@"
                                       @" const i = all(document, 'history-item').find(x => x.item && x.item.title === 'Parity Hist Bravo');"
                                       @" if (!i) { document.title = 'hd|none'; return; }"
                                       @" i.shadowRoot.querySelector('#menuButton').click();"
                                       @" setTimeout(() => { const o = all(document, '#menuRemoveButton'); if (o[0]) o[0].click();"
                                       @"  setTimeout(() => { document.title = 'hd|' + rows().join(','); }, 900); }, 400); })()", kDeepAll]
                              inItem:h];
                          HistPollTitle(h, @"hd|", 12, ^(NSString* t4) {
                            BOOL remove = ![t4 containsString:@"Parity Hist Bravo"] && [t4 containsString:@"Parity Hist Alpha"];
                            [w openInNewTab:@"arc://history"];
                            ArcItem* x = [w shownItem];
                            After(2.5, ^{
                              BOOL arcScheme = x != h && [[w currentURL] hasPrefix:@"chrome://history"];
                              std::printf("SELFTEST-HISTORYARC chromePages=%d label=%d listed=%d search=%d cmdClick=%d middle=%d "
                                          "click=%d remove=%d arcScheme=%d\n",
                                          ChromePagesEnabled(), label, listed, search, cmdClick, middle, click, remove, arcScheme);
                              if (!label || !listed || !search || !remove || !arcScheme)
                                std::printf("SELFTEST-HISTORYARC-DEBUG label=%s search=%s remove=%s arc=%s\n", t1.UTF8String,
                                            t2.UTF8String, t4.UTF8String, [w currentURL].UTF8String ?: "-");
                              std::fflush(stdout);
                              BrowserClient::SetTestResponse("https://hist-a.example/", "");
                              BrowserClient::SetTestResponse("https://hist-b.example/", "");
                              done();
                            });
                          });
                        });
                      });
                    });
                  });
                });
              });
            });
          });
        });
      });
    });
  });
}

void RunHistoryParityChecks(MainWindowController* w, void (^done)(void)) { RunHistoryArcCheck(w, done); }

BOOL RunHistoryParitySelfTest(MainWindowController* window, NSString* only, void (^done)(void)) {
  if ([only isEqualToString:@"historyarc"]) {
    After(3, ^{ RunHistoryArcCheck(window, done); });
    return YES;
  }
  return NO;
}
