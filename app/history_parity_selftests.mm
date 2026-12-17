#import "app/history_parity_selftests.h"

#include <cstdio>
#include <cstdlib>
#include <vector>

#import "app/browser_client.h"
#import "app/chrome_page.h"
#import "app/main_window.h"

// Declared here, not in main_window.h, so the test doesn't make every file that includes that header rebuild.
@interface MainWindowController (HistoryParity)
- (NSImage*)iconImageForItem:(ArcItem*)item;  // a tab's icon in the sidebar
@end

// Arc's History is Chromium's own history page (arc://history, the same history-app in Arc 1.177's resources.pak),
// so these checks drive that page in NotArc the way a person would and compare it with what Arc does. One pass sets up
// four visited pages and prints three lines: SELFTEST-HISTORYARC, SELFTEST-HISTORYSELECT, SELFTEST-HISTORYLOGO.
// Everything waits on what it needs (polls), never a fixed sleep, so the parity part stays inside its time limit.

// Test JS prelude: a deep query through shadow roots, the visible rows' titles ("|" in a title becomes "/", so the
// results can be split on "|"), until(f, ms, k) to wait in the page, and done(v) to report through document.title.
static NSString* JSPrelude(NSString* prefix) {
  return [NSString stringWithFormat:
      @"const all = (r, s, o = []) => { r.querySelectorAll('*').forEach(e => { if (e.matches(s)) o.push(e);"
      @" if (e.shadowRoot) all(e.shadowRoot, s, o); }); return o; };"
      @" const rows = () => all(document, 'history-item').filter(i => i.item && !i.hidden)"
      @"  .map(i => String(i.item.title).replace(/\\|/g, '/'));"
      @" const row = n => all(document, 'history-item').find(i => i.item && !i.hidden && i.item.title === n);"
      @" const until = (f, ms, k, every = 100) => { const t0 = Date.now(); const tick = () => { const v = f();"
      @"  if (v || Date.now() - t0 > ms) k(v); else setTimeout(tick, every); }; tick(); };"
      @" const done = v => { document.title = '%@|' + v; };",
      prefix];
}

static void After(double secs, dispatch_block_t b) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
}

// Calls `then` once `cond` holds or `secs` pass, checking every 0.1 s.
static void Poll(double secs, BOOL (^cond)(void), void (^then)(BOOL ok)) {
  if (cond()) return then(YES);
  if (secs <= 0) return then(NO);
  After(0.1, ^{ Poll(secs - 0.1, cond, then); });
}

// Runs `body` (which ends by calling done(v)) in `item`'s page; `got` gets v, or "" after two tries of 8 s (the second
// covers a script that landed in a page that was just being replaced).
static void RunPageJS(MainWindowController* w, ArcItem* item, NSString* prefix, NSString* body, void (^got)(NSString*)) {
  NSString* tag = [prefix stringByAppendingString:@"|"];
  NSString* js = [NSString stringWithFormat:@"(() => { %@ %@ })()", JSPrelude(prefix), body];
  [w runJS:js inItem:item];
  Poll(8, ^BOOL { return [item.liveTitle hasPrefix:tag]; }, ^(BOOL ok) {
    if (ok) return got([item.liveTitle substringFromIndex:tag.length]);
    [w runJS:js inItem:item];
    Poll(8, ^BOOL { return [item.liveTitle hasPrefix:tag]; }, ^(BOOL again) {
      got(again ? [item.liveTitle substringFromIndex:tag.length] : @"");
    });
  });
}

// Moves the mouse to page point x,y until the page has seen a move (the check's script set window.__moved on its
// first mousemove), up to 12 tries: a page that just loaded can drop its first input on a busy CI Mac (Dec 16, main's
// parity run for #268: the first click, a Cmd-click, opened nothing; the next one did). `then` gets whether it did.
static void MoveUntilSeen(MainWindowController* w, ArcItem* item, int x, int y, int tries, void (^then)(BOOL seen)) {
  [w movePageMouseForTest:item x:x y:y];
  RunPageJS(w, item, [NSString stringWithFormat:@"hm%d", tries],
      @"until(() => window.__moved, 250, v => done(v ? '1' : '0'));", ^(NSString* v) {
    if ([v isEqualToString:@"1"] || tries <= 1) return then([v isEqualToString:@"1"]);
    MoveUntilSeen(w, item, x + (tries % 2 ? 1 : -1), y, tries - 1, then);
  });
}

// Loads `url` in `item` and calls `then` once the new page is up: it's the shown address, done loading, and its title
// changed and isn't a test result. (A title change alone can come from the page being left, before the new one
// commits, and a script run then is lost with the old page: CI's slow Macs hit that.)
static void LoadAndWait(MainWindowController* w, ArcItem* item, NSString* url, dispatch_block_t then) {
  NSString* old = item.liveTitle ?: @"";
  NSString* oldURL = item.url ?: @"";
  NSString* want = [url componentsSeparatedByString:@"?"].firstObject;
  [w loadURL:url inItem:item];
  Poll(10, ^BOOL {
    return !item.loading && [item.url hasPrefix:want] && item.liveTitle.length &&
           (![item.liveTitle isEqualToString:old] || ![item.url isEqualToString:oldURL]) &&
           ![item.liveTitle containsString:@"|"];
  }, ^(BOOL) { then(); });
}

// A Today tab whose address starts with `prefix`, other than the ones in `old`.
static ArcItem* NewTabWithURLPrefix(MainWindowController* w, NSString* prefix, NSArray* old) {
  for (ArcItem* i in [w currentSpace].unpinned.children)
    if (![old containsObject:i] && [i.url hasPrefix:prefix]) return i;
  return nil;
}

// Visible windows with no parent: NotArc's own, plus any bare Chromium window (Chrome-style pages are child windows).
static NSUInteger TopLevelWindows() {
  NSUInteger n = 0;
  for (NSWindow* win in NSApp.windows)
    if (win.isVisible && !win.parentWindow) n++;
  return n;
}

static int Field(NSArray* f, NSUInteger i) { return f.count > i ? [f[i] intValue] : 0; }

// The page point of a row's link: "x|y", or "0|0".
static NSString* const kRowLinkJS =
    @" const at = n => { const i = row(n); const a = i && i.shadowRoot.querySelector('#link'); if (!a) return '0|0';"
    @"  a.scrollIntoViewIfNeeded(); const r = a.getBoundingClientRect();"
    @"  return Math.round(r.left + Math.min(40, r.width / 2)) + '|' + Math.round(r.top + r.height / 2); };";

// The logo check's page JS: the image the page shows, its size, inked pixels and how many aren't NotArc's indigo.
static NSString* const kLogoJS =
    @" until(() => { const i = document.querySelector('img'); return i && i.complete && i.naturalWidth ? i : null; }, 3000, i => {"
    @"  if (!i) return done('err'); const c = document.createElement('canvas'); c.width = i.naturalWidth;"
    @"  c.height = i.naturalHeight; const g = c.getContext('2d'); g.drawImage(i, 0, 0);"
    @"  const d = g.getImageData(0, 0, c.width, c.height).data; let ink = 0, off = 0;"
    @"  for (let p = 0; p < d.length; p += 4) { if (d[p + 3] < 200) continue; ink++;"
    @"   if (Math.abs(d[p] - 0x12) > 24 || Math.abs(d[p + 1] - 0x0C) > 24 || Math.abs(d[p + 2] - 0x39) > 24) off++; }"
    @"  done(c.width + 'x' + c.height + ':' + ink + ':' + off); });";

// Share of an icon's inked pixels that are Chromium's history blue (#1a73e8, Arc's sidebar row for History), 0-100.
static int BluePercent(NSImage* icon) {
  CGImageRef cg = [icon CGImageForProposedRect:nil context:nil hints:nil];
  if (!cg) return 0;
  size_t W = CGImageGetWidth(cg), H = CGImageGetHeight(cg);
  std::vector<uint8_t> px(W * H * 4);
  CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef g = CGBitmapContextCreate(px.data(), W, H, 8, W * 4, rgb, kCGImageAlphaPremultipliedLast);
  CGColorSpaceRelease(rgb);
  if (!g) return 0;
  CGContextDrawImage(g, CGRectMake(0, 0, W, H), cg);
  CGContextRelease(g);
  int ink = 0, blue = 0;
  for (size_t i = 0; i < px.size(); i += 4) {
    if (px[i + 3] < 200) continue;
    ++ink;
    if (abs(px[i] - 0x1a) < 30 && abs(px[i + 1] - 0x73) < 30 && abs(px[i + 2] - 0xe8) < 30) ++blue;
  }
  return ink > 20 ? blue * 100 / ink : 0;
}

static BOOL IsMark(NSString* v, NSString* size) {
  NSArray* p = [v componentsSeparatedByString:@":"];
  return p.count == 3 && [p[0] isEqualToString:size] && [p[1] intValue] > 20 && [p[2] intValue] == 0;
}

// Opens a logo page in `item` and reads its pixels; on a slow CI Mac the read can run before the image page is up
// (it came back empty), so it loads and reads again, `tries` times in all.
static void ReadLogo(MainWindowController* w, ArcItem* item, NSString* url, NSString* prefix, int tries,
                     void (^got)(NSString*)) {
  LoadAndWait(w, item, url, ^{
    RunPageJS(w, item, prefix, kLogoJS, ^(NSString* v) {
      if (v.length && ![v isEqualToString:@"err"]) return got(v);
      if (tries <= 1) return got(v);
      [w loadURL:@"about:blank" inItem:item];
      After(0.3, ^{ ReadLogo(w, item, url, prefix, tries - 1, got); });
    });
  });
}

// SELFTEST-HISTORYARC: the History page reads and behaves as Arc's does.
//   label: the page's own menu names the app ("$AppName$ history" in Arc's strings, "Arc history"; here "NotArc
//   history"; stock Chromium said "Chromium history"). listed: pages just visited are on it. search: the page's search
//   address (arc://history/?q=, chrome://history/?q= here) lists only the matches. cmdClick / middle: Cmd-click and
//   middle click on a row open it in a new Today tab, History stays shown. click: a plain click opens the page in the
//   History tab itself. remove: a row's menu > Remove from history takes it off. arcScheme: typing Arc's own address,
//   arc://history, opens the History page.
// SELFTEST-HISTORYSELECT: selectDelete: a row's checkbox, the toolbar's Delete and the dialog's Remove take only that
//   row off. clearData: a click on Delete browsing data opens chrome://settings/clearBrowserData in a new NotArc tab,
//   shown; noChromiumWindow: no bare Chromium window opens (CEF made one).
// SELFTEST-HISTORYLOOK: Arc's frame around the page (shots/arc/8): pill: the sidebar's address pill reads
//   "arc://history/", Arc's own address (it read "history"); clock: the History tab's sidebar icon is Chromium's blue
//   history favicon (#1a73e8), as in Arc (it was NotArc's grey globe).
// SELFTEST-HISTORYLOGO: the logo Chromium's pages show beside a title in light mode (chrome://theme/
//   current-channel-logo, e.g. in the History menu) is NotArc's mark, as Arc shows its own there (Chromium's is its
//   blue circle). mark / mark2x: the 32 and 64 px logos, every inked pixel the mark's indigo (#120C39). darkMark: the
//   header's logo in dark mode (resources/images/chrome_logo_dark.svg) is NotArc's marigold mark (assets/brand), as
//   Arc shows its own mark there (Chromium's white logo before).
static void RunHistoryChecks(MainWindowController* w, void (^done)(void)) {
  NSArray* names = @[ @"Alpha", @"Bravo", @"Charlie", @"Delta" ];
  for (NSString* n in names) {
    NSString* host = [NSString stringWithFormat:@"https://hist-%@.example/", n.lowercaseString];
    NSString* page = [NSString stringWithFormat:@"<html><head><title>Parity Hist %@</title></head><body>%@</body></html>", n, n];
    BrowserClient::SetTestResponse(host.UTF8String, page.UTF8String);
    [w openInNewTab:[host stringByAppendingString:@"p"]];
  }
  [w showHistory:nil];
  ArcItem* h = [w shownItem];
  NSMutableDictionary* r = [NSMutableDictionary dictionary];  // results by name
  NSMutableArray* notes = [NSMutableArray array];             // debug lines for what failed
  void (^debug)(NSString*) = ^(NSString* s) { [notes addObject:s]; };
  void (^finish)(void) = ^{
    std::printf("SELFTEST-HISTORYARC chromePages=%d label=%d listed=%d search=%d cmdClick=%d middle=%d click=%d remove=%d "
                "arcScheme=%d\n",
                ChromePagesEnabled(), [r[@"label"] boolValue], [r[@"listed"] boolValue], [r[@"search"] boolValue],
                [r[@"cmdClick"] boolValue], [r[@"middle"] boolValue], [r[@"click"] boolValue], [r[@"remove"] boolValue],
                [r[@"arcScheme"] boolValue]);
    std::printf("SELFTEST-HISTORYSELECT selectDelete=%d clearData=%d noChromiumWindow=%d\n", [r[@"selectDelete"] boolValue],
                [r[@"clearData"] boolValue], [r[@"noChromiumWindow"] boolValue]);
    std::printf("SELFTEST-HISTORYLOGO mark=%d mark2x=%d darkMark=%d\n", [r[@"mark"] boolValue], [r[@"mark2x"] boolValue],
                [r[@"darkMark"] boolValue]);
    std::printf("SELFTEST-HISTORYLOOK pill=%d clock=%d\n", [r[@"pill"] boolValue], [r[@"clock"] boolValue]);
    for (NSString* k in notes) std::printf("SELFTEST-HISTORY-DEBUG %s\n", k.UTF8String);
    std::fflush(stdout);
    for (NSString* n in names)
      BrowserClient::SetTestResponse([NSString stringWithFormat:@"https://hist-%@.example/", n.lowercaseString].UTF8String, "");
    done();
  };

  // 1. The menu's label and the visited pages.
  RunPageJS(w, h, @"hl",
      @"until(() => ['Alpha', 'Bravo', 'Charlie', 'Delta'].every(n => row('Parity Hist ' + n)), 6000, () => {"
      @" all(document, 'cr-lazy-render-lit#drawer').forEach(d => d.get && d.get());"
      @" setTimeout(() => { const a = all(document, 'a#history'); done((a.length ? a[0].textContent.trim() : '-') + '|' + rows().join(',')); }, 150); });",
      ^(NSString* t1) {
    NSArray* f1 = [t1 componentsSeparatedByString:@"|"];
    r[@"label"] = @(f1.count == 2 && [f1[0] isEqualToString:@"NotArc history"]);
    r[@"listed"] = @(f1.count == 2 && [f1[1] containsString:@"Parity Hist Alpha"] && [f1[1] containsString:@"Parity Hist Delta"]);
    if (![r[@"label"] boolValue] || ![r[@"listed"] boolValue]) debug([@"label/listed " stringByAppendingString:t1]);
    // 1b. Arc's frame around it: the pill reads arc://history/, the sidebar row has History's blue clock.
    [w showItem:h];
    r[@"pill"] = @([[w sidebarAddressText] isEqualToString:@"arc://history/"]);
    int blue = BluePercent([w iconImageForItem:h]);
    r[@"clock"] = @(blue > 80);
    if (![r[@"pill"] boolValue] || ![r[@"clock"] boolValue])
      debug([NSString stringWithFormat:@"look pill=%@ blue=%d%%", [w sidebarAddressText], blue]);
    // 2. The search address.
    LoadAndWait(w, h, @"chrome://history/?q=Bravo", ^{
      RunPageJS(w, h, @"hs",
          @"until(() => row('Parity Hist Bravo') && !row('Parity Hist Alpha'), 4000, () => done(rows().join(',')));",
          ^(NSString* t2) {
        r[@"search"] = @([t2 containsString:@"Parity Hist Bravo"] && ![t2 containsString:@"Parity Hist Alpha"]);
        if (![r[@"search"] boolValue]) debug([@"search " stringByAppendingString:t2]);
        // 3. Cmd-click and middle click.
        LoadAndWait(w, h, @"chrome://history/", ^{
          RunPageJS(w, h, @"hr",
              [kRowLinkJS stringByAppendingString:
                  // Both rows there and laid out: the same points twice, 200 ms apart (on CI the list still moved).
                  @" window.__moved = 0; document.addEventListener('mousemove', () => { window.__moved = 1; });"
                  @" let last = ''; until(() => { if (!row('Parity Hist Alpha') || !row('Parity Hist Bravo')) return false;"
                  @" const v = at('Parity Hist Alpha') + '|' + at('Parity Hist Bravo'); const same = v === last; last = v;"
                  @" return same && !v.includes('0|0'); }, 5000, () => done(last), 200);"],
              ^(NSString* t3) {
            NSArray* f3 = [t3 componentsSeparatedByString:@"|"];
            NSArray* old = [[w currentSpace].unpinned.children copy];
            MoveUntilSeen(w, h, Field(f3, 0), Field(f3, 1), 12, ^(BOOL moved) {
            if (!moved) debug(@"clicks the page never saw a mouse move");
            [w clickPageForTest:h x:Field(f3, 0) y:Field(f3, 1) middle:NO command:YES];
            Poll(4, ^BOOL { return NewTabWithURLPrefix(w, @"https://hist-alpha.example/", old) != nil; }, ^(BOOL a) {
              r[@"cmdClick"] = @(a && Field(f3, 0) > 0 && [w shownItem] == h);
              [w clickPageForTest:h x:Field(f3, 2) y:Field(f3, 3) middle:YES command:NO];
              Poll(4, ^BOOL { return NewTabWithURLPrefix(w, @"https://hist-bravo.example/", old) != nil; }, ^(BOOL b) {
                r[@"middle"] = @(b && Field(f3, 2) > 0 && [w shownItem] == h);
                if (![r[@"cmdClick"] boolValue] || ![r[@"middle"] boolValue])
                  debug([NSString stringWithFormat:@"clicks rects=%@ shown=%@ tabs=%lu->%lu", t3, [w currentURL],
                                                   (unsigned long)old.count, (unsigned long)[w currentSpace].unpinned.children.count]);
                // 4. Select and delete Charlie; Remove from history on Delta.
                RunPageJS(w, h, @"hx",
                    @"const c = row('Parity Hist Charlie'); if (!c) return done('none');"
                    @" c.shadowRoot.querySelector('#checkbox').click();"
                    @" until(() => all(document, 'cr-toolbar-selection-overlay cr-button').filter(b => b.getBoundingClientRect().width > 0)[1], 2000, b => {"
                    @"  if (b) b.click();"
                    @"  until(() => all(document, 'cr-dialog .action-button').find(x => x.getBoundingClientRect().width > 0), 2000, a => {"
                    @"   if (a) a.click();"
                    @"   until(() => !row('Parity Hist Charlie'), 3000, () => {"
                    @"    const d = row('Parity Hist Delta'); if (!d) return done(rows().join(','));"
                    @"    d.shadowRoot.querySelector('#menuButton').click();"
                    @"    until(() => all(document, '#menuRemoveButton').find(x => x.getBoundingClientRect().width > 0), 2000, m => {"
                    @"     if (m) m.click(); until(() => !row('Parity Hist Delta'), 3000, () => done(rows().join(',')));"
                    @"    }); }); }); });",
                    ^(NSString* t4) {
                  BOOL ran = t4.length && ![t4 isEqualToString:@"none"];
                  r[@"selectDelete"] = @(ran && ![t4 containsString:@"Parity Hist Charlie"] && [t4 containsString:@"Parity Hist Bravo"]);
                  r[@"remove"] = @(ran && ![t4 containsString:@"Parity Hist Delta"] && [t4 containsString:@"Parity Hist Alpha"]);
                  if (![r[@"selectDelete"] boolValue] || ![r[@"remove"] boolValue]) debug([@"delete " stringByAppendingString:t4]);
                  // 5. Delete browsing data (side menu, or the drawer when the page is narrow): a real click.
                  RunPageJS(w, h, @"hc",
                      @"all(document, 'cr-lazy-render-lit#drawer').forEach(d => d.get && d.get());"
                      @" const vis = () => all(document, 'a#clear-browsing-data').find(a => a.getBoundingClientRect().width > 0);"
                      @" setTimeout(() => { if (!vis()) all(document, 'cr-drawer').forEach(d => d.openDrawer && d.openDrawer());"
                      // The drawer slides in: wait until the link is on the page and still across two checks 0.1 s apart (CI's slow
                      // Macs measured it mid-slide, at x -122).
                      @"  let last = '';"
                      @"  const settled = () => { const a = vis(); if (!a) return null; const r = a.getBoundingClientRect();"
                      @"   const k = Math.round(r.left) + ',' + Math.round(r.top); const ok = r.left >= 0 && k === last; last = k; return ok ? a : null; };"
                      @"  until(settled, 4000, a => { if (!a) return done('0|0'); const r = a.getBoundingClientRect();"
                      @"   done(Math.round(r.left + 30) + '|' + Math.round(r.top + r.height / 2)); }); }, 100);",
                      ^(NSString* t5) {
                    NSArray* f5 = [t5 componentsSeparatedByString:@"|"];
                    NSUInteger top = TopLevelWindows();
                    [w clickPageForTest:h x:Field(f5, 0) y:Field(f5, 1)];
                    Poll(4, ^BOOL { return [[w currentURL] hasPrefix:@"chrome://settings/clearBrowserData"]; }, ^(BOOL c) {
                      r[@"clearData"] = @(c && [w shownItem] != h);
                      r[@"noChromiumWindow"] = @(TopLevelWindows() == top);
                      if (![r[@"clearData"] boolValue] || ![r[@"noChromiumWindow"] boolValue])
                        debug([NSString stringWithFormat:@"clearData link=%@ shown=%@ top=%lu->%lu", t5, [w currentURL],
                                                         (unsigned long)top, (unsigned long)TopLevelWindows()]);
                      // 6. arc://history, then a plain click on a row there opens it in that tab.
                      [w openInNewTab:@"arc://history"];
                      ArcItem* x = [w shownItem];
                      Poll(4, ^BOOL { return x != h && [[w currentURL] hasPrefix:@"chrome://history"]; }, ^(BOOL s) {
                        r[@"arcScheme"] = @(s);
                        if (!s) debug([@"arcScheme " stringByAppendingString:[w currentURL] ?: @"-"]);
                        RunPageJS(w, x, @"hp",
                            [kRowLinkJS stringByAppendingString:
                                // As for the Cmd-click: this freshly opened History page can drop its first input on a
                                // busy CI Mac (#249's parity run, Dec 17: click=0, the tab stayed on chrome://history/),
                                // so the click waits until the page has seen a mouse move.
                                @" window.__moved = 0; document.addEventListener('mousemove', () => { window.__moved = 1; });"
                                @"until(() => row('Parity Hist Alpha'), 4000, () => done(at('Parity Hist Alpha')));"],
                            ^(NSString* t6) {
                          NSArray* f6 = [t6 componentsSeparatedByString:@"|"];
                          NSUInteger tabs = [w currentSpace].unpinned.children.count;
                          MoveUntilSeen(w, x, Field(f6, 0), Field(f6, 1), 12, ^(BOOL moved6) {
                          if (!moved6) debug(@"click: the page never saw a mouse move");
                          [w clickPageForTest:x x:Field(f6, 0) y:Field(f6, 1)];
                          Poll(4, ^BOOL { return [[w currentURL] hasPrefix:@"https://hist-alpha.example/"]; }, ^(BOOL k) {
                            r[@"click"] = @(k && Field(f6, 0) > 0 && [w shownItem] == x &&
                                            [w currentSpace].unpinned.children.count == tabs);
                            if (![r[@"click"] boolValue]) debug([NSString stringWithFormat:@"click at=%@ shown=%@", t6, [w currentURL]]);
                            // 7. The logo, each size opened as its own page so the page can read its pixels.
                            ReadLogo(w, x, @"chrome://theme/current-channel-logo@1x", @"g1", 2, ^(NSString* g1) {
                              ReadLogo(w, x, @"chrome://theme/current-channel-logo@2x", @"g2", 2, ^(NSString* g2) {
                                    r[@"mark"] = @(IsMark(g1, @"32x32"));
                                    r[@"mark2x"] = @(IsMark(g2, @"64x64"));
                                    if (![r[@"mark"] boolValue] || ![r[@"mark2x"] boolValue])
                                      debug([NSString stringWithFormat:@"logo 1x=%@ 2x=%@", g1, g2]);
                                    // The dark logo (the header in dark mode): NotArc's marigold mark, as Arc shows its own.
                                    // Read as the page does: the header's own <source> for dark mode, fetched in History.
                                    LoadAndWait(w, x, @"chrome://history/", ^{
                                      RunPageJS(w, x, @"gd",
                                          @"until(() => all(document, 'cr-toolbar').length, 4000, () => {"
                                          @" const tb = all(document, 'cr-toolbar')[0];"
                                          @" const src = tb && tb.shadowRoot.querySelector('picture source');"
                                          @" if (!src) return done('nosource:-');"
                                          @" const u = new URL(src.getAttribute('srcset'), location.href).href;"
                                          @" const img = new Image(); img.crossOrigin = 'anonymous';"
                                          @" img.onerror = () => done('loadfail:' + u);"
                                          @" img.onload = () => { const c = document.createElement('canvas'); c.width = c.height = 48;"
                                          @"  const g = c.getContext('2d'); g.drawImage(img, 0, 0, 48, 48); let d;"
                                          @"  try { d = g.getImageData(0, 0, 48, 48).data; } catch (e) { return done('tainted:' + u); }"
                                          @"  let ink = 0, gold = 0;"
                                          @"  for (let i = 0; i < d.length; i += 4) { if (d[i + 3] < 200) continue; ink++;"
                                          @"   if (Math.abs(d[i] - 0xFF) < 30 && Math.abs(d[i + 1] - 0xC2) < 30 && Math.abs(d[i + 2] - 0x4B) < 40) gold++; }"
                                          @"  done((ink > 20 && gold * 10 > ink * 9 ? 'mark:marigold' : 'other:' + gold + '/' + ink) + ':' + u); };"
                                          @" img.src = u; });",
                                          ^(NSString* gd) {
                                        r[@"darkMark"] = @([gd hasPrefix:@"mark:marigold:"]);
                                        if (![r[@"darkMark"] boolValue]) debug([@"darkLogo " stringByAppendingString:gd]);
                                        finish();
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
          });
        });
      });
    });
  });
}

void RunHistoryParityChecks(MainWindowController* w, void (^done)(void)) { RunHistoryChecks(w, done); }

BOOL RunHistoryParitySelfTest(MainWindowController* window, NSString* only, void (^done)(void)) {
  if (![@[ @"history8", @"historyarc", @"historyselect", @"historylogo" ] containsObject:only ?: @""]) return NO;
  After(3, ^{ RunHistoryChecks(window, done); });
  return YES;
}
