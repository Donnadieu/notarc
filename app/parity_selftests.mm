#import "app/parity_selftests.h"

#include <cstdio>

#import "app/arc_import.h"
#import "app/arc_menu_bar.h"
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

// SELFTEST-MENUBAR: the menu bar against Arc's (Arc 1.177's menus as its live menu bar shows them, with "Arc" read as
// "NotArc" and Arc's account and company items left out). Separators and NotArc's own extra commands don't count.
// Fields: arc (Arc's commands), built (how many NotArc has), keys (every built one has Arc's keys), order (they come in
// Arc's order), leftOver (no NotArc command fell out of the menus). SELFTEST-MENUBAR-DEBUG lines name each difference.
// NOTARC_SELFTEST_ONLY=menubar also prints the whole menu bar, one SELFTEST-MENU line per visible item.
static const char* const kArcMenuBar[] = {
  "NotArc/About NotArc | ",
  "NotArc/Settings… | ⌘,",
  "NotArc/Set as Default Browser | ",
  "NotArc/Import from Another Browser… | ",
  "NotArc/Check for Updates… | ",
  "NotArc/Services | ",
  "NotArc/Hide NotArc | ⌘H",
  "NotArc/Hide Other Windows | ⌥⌘H",
  "NotArc/Show All | ",
  "NotArc/Quit NotArc | ⌘Q",
  "File/New Tab… | ⌘T",
  "File/New Window | ⌘N",
  "File/Blank Window | ⌃⌘N",
  "File/New Incognito Window | ⇧⌘N",
  "File/New Little Window | ⌥⌘N",
  "File/Restore Last Closed Tab | ⇧⌘T",
  "File/Open Command Bar | ⌘L",
  "File/New Profile | ",
  "File/New Note | ⌃⇧N",
  "File/New Easel | ⌃⇧E",
  "File/Close Window | ⇧⌘W",
  "File/Archive Tab | ⌘W",
  "File/Share… | ",
  "File/Capture… | ⇧⌘2",
  "File/Capture Full Page | ",
  "File/Capture in Portrait Mode | ",
  "File/Save Page As | ⇧⌘S",
  "File/Print | ⌘P",
  "Edit/Undo | ⌘Z",
  "Edit/Redo | ⇧⌘Z",
  "Edit/Cut | ⌘X",
  "Edit/Copy | ⌘C",
  "Edit/Copy URL | ⇧⌘C",
  "Edit/Copy URL as Markdown | ⌥⇧⌘C",
  "Edit/Copy URL as Quote | ⌃⇧⌘C",
  "Edit/Paste | ⌘V",
  "Edit/Paste and Match Style | ⇧⌘V",
  "Edit/Delete | ",
  "Edit/Select All | ⌘A",
  "Edit/Find | ",
  "Edit/Find/Find… | ⌘F",
  "Edit/Find/Find and Replace | ⌥⌘F",
  "Edit/Find/Find Next | ⌘G",
  "Edit/Find/Find Previous | ⇧⌘G",
  "Edit/Find/Use Selection to Find | ",
  "Edit/Find/Jump to Selection | ⌘J",
  "Edit/Spelling and Grammar | ",
  "Edit/Substitutions | ",
  "Edit/Transformations | ",
  "Edit/Speech | ",
  "Edit/Format | ",
  "Edit/Format/Font | ",
  "Edit/Format/Font/Bold | ⌘B",
  "Edit/Format/Font/Italic | ⌘I",
  "Edit/Format/Font/Underline | ⌘U",
  "View/Appearance | ",
  "View/Appearance/Websites, Easels, and Notes will use: | ",
  "View/Appearance/Automatic | ",
  "View/Appearance/Light | ",
  "View/Appearance/Dark | ",
  "View/Show/Hide Sidebar | ⌘S",
  "View/Stop Loading | ⌘.",
  "View/Refresh the Page | ⌘R",
  "View/Clear Cookies and Refresh | ",
  "View/Clear Cache and Refresh | ",
  "View/Add Split View | ⌃⇧=",
  "View/Close this Split Pane | ⌃⇧-",
  "View/Separate Page from Split View | ",
  "View/Expand Current Split | ",
  "View/Zoom to Actual Size | ⌘0",
  "View/Zoom In | ⌘+",
  "View/Zoom Out | ⌘-",
  "View/Cast | ",
  "View/Developer | ",
  "View/Developer/View Source | ⌥⌘U",
  "View/Developer/Developer Tools | ⌥⌘I",
  "View/Developer/Inspect Elements | ⌥⌘C",
  "View/Developer/JavaScript Console | ⌥⌘J",
  "View/Developer/Network Inspector | ",
  "View/Developer/Allow JavaScript from Apple Events | ",
  "View/Developer/Toggle Developer Mode | ⌃D",
  "View/Enter/Exit Full Screen | ⌃⌘F",
  "View/Exit | ⎋",
  "Spaces/New Space… | ",
  "Spaces/Edit Theme… | ",
  "Spaces/Rename Space | ",
  "Spaces/Change Profile | ",
  "Spaces/Next Space | ⌥⌘→",
  "Spaces/Previous Space | ⌥⌘←",
  "Spaces/Manage Spaces… | ",
  "Tabs/New Tab… | ⌘T",
  "Tabs/Pin/Unpin Tab | ⌘D",
  "Tabs/Open Little Window or Peek in… | ⌘O",
  "Tabs/New Folder… | ",
  "Tabs/Next Tab | ⌥⌘↓",
  "Tabs/Previous Tab | ⌥⌘↑",
  "Tabs/Reveal Tab in Sidebar | ",
  "Tabs/Clear Unpinned Tabs | ⇧⌘K",
  "Tabs/Reset all tabs in this Space | ",
  "Archive/Go Back | ⌘[",
  "Archive/Go Forward | ⌘]",
  "Archive/View History | ⌘Y",
  "Archive/View Archive | ",
  "Archive/Clear Archive | ",
  "Extensions/Add Extension… | ",
  "Extensions/Manage Extensions… | ",
  "Window/Minimize Window | ⌘M",
  "Window/Zoom | ",
  "Window/View Library | ⇧⌘L",
  "Window/View Downloads | ⇧⌘J",
  "Window/View Easels & Notes | ",
  "Window/View Media | ",
  "Window/View Boosts | ",
  "Window/Bring All to Front | ",
  "Help/Getting Started | ",
  "Help/Essential Keyboard Shortcuts | ",
  "Help/Release Notes | ",
  "Help/Restore Data | ",
  "Help/Export Notes | ",
  "Help/Troubleshooting | ",
  "Help/Troubleshooting/Open Task Manager | ",
  "Help/Troubleshooting/Reveal NotArc Data | ",
  "Help/Troubleshooting/Copy NotArc Info | ",
};

static NSString* MenuKeys(NSMenuItem* it) {
  NSString* k = it.keyEquivalent;
  if (!k.length) return @"";
  NSEventModifierFlags m = it.keyEquivalentModifierMask;
  if (k.length == 1 && ![k isEqualToString:k.lowercaseString]) m |= NSEventModifierFlagShift;
  NSMutableString* s = [NSMutableString string];
  if (m & NSEventModifierFlagControl) [s appendString:@"⌃"];
  if (m & NSEventModifierFlagOption) [s appendString:@"⌥"];
  if (m & NSEventModifierFlagShift) [s appendString:@"⇧"];
  if (m & NSEventModifierFlagCommand) [s appendString:@"⌘"];
  unichar c = [k characterAtIndex:0];
  NSDictionary* names = @{ @(NSUpArrowFunctionKey) : @"↑", @(NSDownArrowFunctionKey) : @"↓",
                           @(NSLeftArrowFunctionKey) : @"←", @(NSRightArrowFunctionKey) : @"→", @(0x1B) : @"⎋",
                           @(0x08) : @"⌫", @(0x7F) : @"⌫", @(0x09) : @"⇥", @(0x0D) : @"↩" };
  NSString* name = names[@(c)];
  if (!name && c >= NSF1FunctionKey && c <= NSF12FunctionKey) name = [NSString stringWithFormat:@"F%d", c - NSF1FunctionKey + 1];
  [s appendString:name ?: k.uppercaseString];
  return s;
}

static void FlattenMenu(NSMenu* menu, NSString* path, NSMutableArray<NSArray*>* out) {
  [menu update];  // validation can retitle items (AppKit does for full screen); read what a person would see
  for (NSMenuItem* it in menu.itemArray) {
    if (it.isHidden || it.isAlternate) continue;
    NSString* p = [path stringByAppendingFormat:@"/%@", it.isSeparatorItem ? @"---" : it.title];
    [out addObject:@[ p, MenuKeys(it) ]];
    if (it.submenu && ![it.title isEqualToString:@"Services"]) FlattenMenu(it.submenu, p, out);
  }
}

static NSArray<NSArray*>* MenuBarNow(void) {
  NSMutableArray* out = [NSMutableArray array];
  for (NSMenuItem* top in NSApp.mainMenu.itemArray) {
    NSString* title = top.submenu.title.length ? top.submenu.title : @"NotArc";
    [out addObject:@[ title, @"" ]];
    FlattenMenu(top.submenu, title, out);
  }
  return out;
}

static void RunMenuBarCheck(BOOL dump) {
  NSArray<NSArray*>* now = MenuBarNow();
  if (dump)
    for (NSArray* r in now)
      std::printf("SELFTEST-MENU %s%s%s\n", [r[0] UTF8String], [r[0] containsString:@"/"] ? " | " : "",
                  [r[1] UTF8String]);
  NSMutableDictionary<NSString*, NSNumber*>* index = [NSMutableDictionary dictionary];
  for (NSUInteger i = 0; i < now.count; ++i)
    if (!index[now[i][0]]) index[now[i][0]] = @(i);
  size_t arc = sizeof(kArcMenuBar) / sizeof(kArcMenuBar[0]);
  int built = 0, keysOff = 0, orderOff = 0;
  long last = -1;
  NSMutableArray* missing = [NSMutableArray array];
  for (size_t i = 0; i < arc; ++i) {
    NSArray* f = [@(kArcMenuBar[i]) componentsSeparatedByString:@" | "];
    NSNumber* at = index[f[0]];
    if (!at) { [missing addObject:f[0]]; continue; }
    ++built;
    NSString* keys = now[at.unsignedIntegerValue][1];
    // macOS (14+) moves Enter Full Screen to fn-F in every app's menu, Arc's too; it prints as "F".
    BOOL fullScreen = [f[0] hasSuffix:@"Full Screen"] && [keys isEqualToString:@"F"];
    if (![keys isEqualToString:f[1]] && !fullScreen) {
      ++keysOff;
      std::printf("SELFTEST-MENUBAR-DEBUG keys %s: %s, Arc %s\n", [f[0] UTF8String], keys.UTF8String, [f[1] UTF8String]);
    }
    if (at.longValue < last) {
      ++orderOff;
      std::printf("SELFTEST-MENUBAR-DEBUG order %s comes before an Arc command that's above it in Arc\n", [f[0] UTF8String]);
    }
    last = MAX(last, at.longValue);
  }
  for (NSString* m in missing) std::printf("SELFTEST-MENUBAR-DEBUG missing %s\n", m.UTF8String);
  for (NSString* l in MenuItemsLeftOver()) std::printf("SELFTEST-MENUBAR-DEBUG leftOver %s\n", l.UTF8String);
  std::printf("SELFTEST-MENUBAR arc=%zu built=%d keys=%d order=%d leftOver=%lu\n", arc, built, keysOff == 0,
              orderOff == 0, (unsigned long)MenuItemsLeftOver().count);
  std::fflush(stdout);
}


// SELFTEST-MENUCMDS: the Arc menu commands NotArc gained with the Arc menu bar do what Arc's do.
// downloads/media/easels/boosts: Window > View … opens that Library section in the sidebar, and again closes it.
// archive: Archive > Clear Archive empties it. stop: View > Stop Loading leaves the page not loading. source: View >
// Developer > View Source opens view-source: of the page in a new tab. reveal: Tabs > Reveal Tab in Sidebar shows the
// hidden sidebar with the tab's row selected and on screen. notes: Help > Release Notes opens NotArc's changelog.
// info: Copy NotArc Info's text names the version, macOS and Chromium (the check doesn't touch the clipboard).
// wired: Set as Default Browser, Paste and Match Style and Reveal NotArc Data reach a handler (not run: they'd
// change the default browser, the clipboard or open Finder).
static void RunMenuCommandsCheck(MainWindowController* w, void (^done)(void)) {
  BOOL (^section)(SEL, NSString*) = ^BOOL(SEL sel, NSString* sid) {
    [NSApp sendAction:sel to:w from:nil];
    BOOL open = [w.librarySectionForTest isEqual:sid] && w.libraryInSidebar && w.libraryShown;
    [NSApp sendAction:sel to:w from:nil];
    return open && !w.libraryShown;
  };
  BOOL downloads = section(@selector(showDownloads:), @"downloads");
  BOOL media = section(@selector(showMediaLibrary:), @"media");
  BOOL easels = section(@selector(showEaselsAndNotes:), @"easels");
  BOOL boosts = section(@selector(showBoostsLibrary:), @"boosts");
  ArcSpace* space = [w currentSpace];
  ArcItem* gone = [ArcItem new];
  gone.url = @"https://menu-archived.example/";
  gone.title = @"Archived for the check";
  [w archiveItem:gone space:space reason:@"selftest"];
  BOOL had = w.archivedTabs.count > 0;
  [NSApp sendAction:@selector(clearArchive:) to:w from:nil];
  BOOL archive = had && w.archivedTabs.count == 0;
  BrowserClient::SetTestResponse("https://menu-cmds.example/",
                                 "<html><head><title>Menu Commands</title></head><body><p>menu</p></body></html>");
  BrowserClient::SetTestResponse("https://github.com/Donnadieu/notarc/blob/main/CHANGELOG.md",
                                 "<html><head><title>Changelog</title></head><body>notes</body></html>");
  [w openInNewTab:@"https://menu-cmds.example/page"];
  [NSApp sendAction:@selector(stopLoadingPage:) to:w from:nil];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    BOOL stop = ![w isLoading];
    [w reloadPage:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      ArcItem* page = [w shownItem];
      [NSApp sendAction:@selector(viewPageSource:) to:w from:nil];
      BOOL source = [[w shownItem].url isEqualToString:@"view-source:https://menu-cmds.example/page"];
      [w showItem:page];
      if (![w sidebarHidden]) [w toggleSidebar:nil];
      BOOL hidden = [w sidebarHidden];
      [NSApp sendAction:@selector(revealCurrentTabInSidebar:) to:w from:nil];
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        BOOL reveal = hidden && [w shownTabRevealedForTest];
        [NSApp sendAction:@selector(showReleaseNotes:) to:nil from:nil];
        BOOL notes = [[w shownItem].url isEqualToString:@"https://github.com/Donnadieu/notarc/blob/main/CHANGELOG.md"];
        NSString* text = [(id)NSApp.delegate performSelector:@selector(appInfoText)];
        BOOL info = [text hasPrefix:@"NotArc "] && [text containsString:@"\nmacOS "] && [text containsString:@"\nChromium "];
        BOOL wired = [NSApp targetForAction:@selector(setAsDefaultBrowser:)] != nil &&
                     [NSApp targetForAction:@selector(revealAppData:)] != nil &&
                     [w respondsToSelector:@selector(pasteAsPlainText:)];
        std::printf("SELFTEST-MENUCMDS downloads=%d media=%d easels=%d boosts=%d archive=%d stop=%d source=%d reveal=%d "
                    "notes=%d info=%d wired=%d\n",
                    downloads, media, easels, boosts, archive, stop, source, reveal, notes, info, wired);
        if (!source || !notes) std::printf("SELFTEST-MENUCMDS-DEBUG shown=%s\n", [w shownItem].url.UTF8String ?: "-");
        std::fflush(stdout);
        BrowserClient::SetTestResponse("https://menu-cmds.example/", "");
        BrowserClient::SetTestResponse("https://github.com/Donnadieu/notarc/blob/main/CHANGELOG.md", "");
        done();
      });
    });
  });
}

BOOL RunParitySelfTest(MainWindowController* window, NSString* only, void (^done)(void)) {
  // The parity part of the suite (scripts/selftest.sh runs it beside the other parts, Chrome-style pages on).
  if ([only isEqualToString:@"parity"]) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      RunMenuBarCheck(NO);
      RunMenuCommandsCheck(window, ^{ RunHistoryPageCheck(window, done); });
    });
    return YES;
  }
  if ([only isEqualToString:@"menucmds"]) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      RunMenuCommandsCheck(window, done);
    });
    return YES;
  }
  if ([only isEqualToString:@"menubar"]) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      RunMenuBarCheck(YES);
      done();
    });
    return YES;
  }
  if ([only isEqualToString:@"historypage"]) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      RunHistoryPageCheck(window, done);
    });
    return YES;
  }
  return NO;
}
