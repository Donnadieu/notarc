#import "app/parity_selftests.h"

#include <objc/message.h>

#include <cstdio>

#import "app/arc_import.h"
#import "app/arc_menu_bar.h"
#import "app/browser_client.h"
#import "app/chrome_page.h"
#import "app/cmdbar_parity_selftests.h"
#import "app/downloads_parity_selftests.h"
#import "app/history_parity_selftests.h"
#import "app/sidebar_drag_selftests.h"
#import "app/split_parity_selftests.h"
#import "app/main_window.h"
#import "app/settings.h"
#import "app/shortcuts.h"
#import "app/welcome.h"
#import "app/note_editor.h"
#import "app/parity_menus_selftests.h"
#import "app/tabs_parity_selftests.h"
#import "app/window_sidebar_selftests.h"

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
    // AppKit retitles the full-screen item Enter or Exit Full Screen once it has been shown or validated (Arc's
    // too); the list names it as Arc's menu file does.
    NSString* t = it.action == @selector(toggleFullScreen:) ? @"Enter/Exit Full Screen" : it.title;
    NSString* p = [path stringByAppendingFormat:@"/%@", it.isSeparatorItem ? @"---" : t];
    [out addObject:@[ p, MenuKeys(it) ]];
    if (it.submenu && ![it.title isEqualToString:@"Services"]) FlattenMenu(it.submenu, p, out);
  }
}

// Every item that can take a key press, in the order AppKit tries them (depth first, top to bottom; hidden items only
// when their keys still work), with its path.
static void KeyItems(NSMenu* menu, NSString* path, NSMutableArray<NSArray*>* out) {
  for (NSMenuItem* it in menu.itemArray) {
    if (it.isSeparatorItem) continue;
    NSString* p = [path stringByAppendingFormat:@"/%@", it.title];
    BOOL live = !it.isHidden;
    if (@available(macOS 12.0, *)) live = live || it.allowsKeyEquivalentWhenHidden;
    if (live && it.keyEquivalent.length) [out addObject:@[ p, MenuKeys(it), it ]];
    if (it.submenu && ![it.title isEqualToString:@"Services"]) KeyItems(it.submenu, p, out);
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
  // reach: pressing each of Arc's shortcuts gets to that command: no other item earlier in AppKit's order has the same
  // keys and takes the press first.
  NSMutableArray<NSArray*>* keyItems = [NSMutableArray array];
  for (NSMenuItem* top in NSApp.mainMenu.itemArray)
    KeyItems(top.submenu, top.submenu.title.length ? top.submenu.title : @"NotArc", keyItems);
  int shadowed = 0, reached = 0;
  for (size_t i = 0; i < arc; ++i) {
    NSArray* f = [@(kArcMenuBar[i]) componentsSeparatedByString:@" | "];
    if (f.count < 2 || ![f[1] length] || [f[0] hasSuffix:@"Full Screen"]) continue;
    NSArray* first = nil;
    for (NSArray* k in keyItems)
      if ([k[1] isEqualToString:f[1]]) { first = k; break; }
    if (!first) continue;  // not built yet (MENUBAR's missing list)
    NSMenuItem* want = nil;
    for (NSArray* k in keyItems)
      if ([k[0] isEqualToString:f[0]]) want = k[2];
    NSMenuItem* got = first[2];
    // The same command in two menus (Arc has New Tab… in File and Tabs) is the same press.
    if ([first[0] isEqualToString:f[0]] || (want && got.action == want.action && got.tag == want.tag)) { ++reached; continue; }
    ++shadowed;
    std::printf("SELFTEST-MENUBAR-DEBUG reach %s (%s) is taken first by %s\n", [f[0] UTF8String], [f[1] UTF8String],
                [first[0] UTF8String]);
  }
  for (NSString* m in missing) std::printf("SELFTEST-MENUBAR-DEBUG missing %s\n", m.UTF8String);
  for (NSString* l in MenuItemsLeftOver()) std::printf("SELFTEST-MENUBAR-DEBUG leftOver %s\n", l.UTF8String);
  std::printf("SELFTEST-MENUBAR arc=%zu built=%d keys=%d order=%d leftOver=%lu reach=%d reached=%d\n", arc, built,
              keysOff == 0, orderOff == 0, (unsigned long)MenuItemsLeftOver().count, shadowed == 0, reached);
  std::fflush(stdout);
}


// SELFTEST-MENUCMDS: the Arc menu commands NotArc gained with the Arc menu bar do what Arc's do.
// downloads/media/easels/boosts: Window > View … opens that Library section in the sidebar, and again closes it.
// archive: Archive > Clear Archive empties it. stop: View > Stop Loading leaves the page not loading. source: View >
// Developer > View Source opens view-source: of the page in a new tab. reveal: Tabs > Reveal Tab in Sidebar shows the
// hidden sidebar with the tab's row selected and on screen. notes: Help > Release Notes opens NotArc's changelog.
// info: Copy NotArc Info's text names the version, macOS and Chromium (the check doesn't touch the clipboard).
// wired: Set as Default Browser, Paste and Match Style and Reveal NotArc Data reach a handler (not run: they'd
// change the default browser, the clipboard or open Finder). chromeCmds: Save Page As, Task Manager, Inspect Elements
// and JavaScript Console can run on a web page (Chrome-style pages), not run here.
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
      // Chromium's own commands are there for a web page with Chrome-style pages (not run: they open dialogs and
      // windows); the developer ones always have a target.
      BOOL chromeCmds = !ChromePagesEnabled() ||
                    ([w canRunChromeCommand:"IDC_SAVE_PAGE"] && [w canRunChromeCommand:"IDC_TASK_MANAGER"] &&
                     [w canRunChromeCommand:"IDC_DEV_TOOLS_INSPECT"] && [w canRunChromeCommand:"IDC_DEV_TOOLS_CONSOLE"]);
      chromeCmds = chromeCmds && [NSApp targetForAction:@selector(inspectElements:) to:w from:nil] &&
                 [NSApp targetForAction:@selector(showJavaScriptConsole:) to:w from:nil];
      if (!chromeCmds)
        std::printf("SELFTEST-MENUCMDS-DEBUG save=%d task=%d inspect=%d console=%d url=%s\n",
                  [w canRunChromeCommand:"IDC_SAVE_PAGE"], [w canRunChromeCommand:"IDC_TASK_MANAGER"],
                  [w canRunChromeCommand:"IDC_DEV_TOOLS_INSPECT"], [w canRunChromeCommand:"IDC_DEV_TOOLS_CONSOLE"],
                  w.currentURL.UTF8String ?: "-");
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
                    "notes=%d info=%d wired=%d chromeCmds=%d\n",
                    downloads, media, easels, boosts, archive, stop, source, reveal, notes, info, wired, chromeCmds);
        if (!source || !notes) std::printf("SELFTEST-MENUCMDS-DEBUG shown=%s\n", [w shownItem].url.UTF8String ?: "-");
        std::fflush(stdout);
        BrowserClient::SetTestResponse("https://menu-cmds.example/", "");
        BrowserClient::SetTestResponse("https://github.com/Donnadieu/notarc/blob/main/CHANGELOG.md", "");
        done();
      });
    });
  });
}

// Waits (up to `tries` half-seconds) for the tab's title to start with `prefix`, then hands it over.
static void PollTitle(ArcItem* t, NSString* prefix, int tries, void (^got)(NSString*)) {
  NSString* title = t.liveTitle ?: @"";
  if ([title hasPrefix:prefix] || tries <= 0) return got(title);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    PollTitle(t, prefix, tries - 1, got);
  });
}

// SELFTEST-EMOJI: emoji show in pages as in Chrome/Arc (Omar, Dec 15: Google Meet's reactions, chat and captions
// showed no emoji). A page served as meet.google.com, so NotArc's blockers see Meet's real requests. glyph: emoji text
// has real glyphs (not the missing-glyph box); color: an emoji drawn on a canvas is in colour (Apple Color Emoji);
// anim: a CSS-animated reaction bubble moves over 400 ms of the page's own time (its animation clock); not 400 ms of
// wall time: on CI, just after start (tabs restoring), a page can draw no frame for that long (once in 60 runs: anim=0,
// everything else 1), and its clock and animations stand still until it draws again; webp: Meet's animated emoji image (fonts.gstatic.com notoemoji WebP)
// loads; lottie: Meet's animated emoji data (lottie.json) loads; webgl: WebGL 2 is there; ua: the user agent is a
// normal Chrome one; brand: the page's client hints list Chromium's own brands, with no "Google Chrome", as Arc's do
// (recorded in Arc 1.177: Sec-CH-UA "Chromium";v="159", "Not/A)Brand";v="8"). webp and lottie need the network.
static void RunEmojiCheck(MainWindowController* w, void (^done)(void)) {
  BrowserClient::SetTestResponse("https://meet.google.com/", "<html><head><title>emoji</title><style>body{font:64px -apple-system;margin:0}\n"
"@keyframes rise{from{transform:translateY(0)}to{transform:translateY(-200px)}}\n"
"#bubble{position:absolute;left:10px;top:300px;animation:rise 2s linear infinite;font-size:48px}</style></head>\n"
"<body><span id=e>&#x1F600;&#x1F496;&#x1F44D;&#x1F389;</span><br><span id=t>&#x10FFFD;&#x10FFFD;&#x10FFFD;&#x10FFFD;</span>\n"
"<div id=bubble>&#x1F496;</div><canvas id=c width=80 height=80></canvas>\n"
"<img id=w crossorigin=anonymous src=\"https://fonts.gstatic.com/s/e/notoemoji/latest/1f496/512.webp\" width=64></body></html>\n");
  [w openInNewTab:@"https://meet.google.com/emoji-check"];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    ArcItem* t = [w shownItem];
    [w runJS:@"(async () => {\n"
@" const r = {};\n"
@" const e = document.getElementById('e').getBoundingClientRect().width, t = document.getElementById('t').getBoundingClientRect().width;\n"
@" r.glyph = e > 0 && Math.abs(e - t) > 4 ? 1 : 0;\n"
@" const c = document.getElementById('c').getContext('2d'); c.font = '64px sans-serif'; c.textBaseline = 'top'; c.fillText('\\u{1F496}', 4, 4);\n"
@" const d = c.getImageData(0, 0, 80, 80).data; let col = 0;\n"
@" for (let i = 0; i < d.length; i += 4) if (d[i+3] > 128 && (Math.abs(d[i]-d[i+1]) > 40 || Math.abs(d[i+1]-d[i+2]) > 40)) col++;\n"
@" r.color = col > 200 ? 1 : 0;\n"
@" const b = document.getElementById('bubble'); const y0 = b.getBoundingClientRect().top, t0 = document.timeline.currentTime;\n"
@" for (let i = 0; i < 30 && document.timeline.currentTime - t0 < 400; i++) await new Promise(f => setTimeout(f, 100));\n"
@" r.anim = Math.abs(b.getBoundingClientRect().top - y0) > 5 ? 1 : 0;\n"
// With three parity runs side by side on a 3-core CI Mac a page can stall for seconds and come back with the bubble
// where it began (Dec 16 2026, twice): look again a few frames later before calling it still.
@" for (let i = 0; i < 20 && !r.anim; i++) { await new Promise(f => requestAnimationFrame(() => setTimeout(f, 50))); r.anim = Math.abs(b.getBoundingClientRect().top - y0) > 5 ? 1 : 0; }\n"
@" if (!r.anim) r.err = 'anim: page time ' + Math.round(document.timeline.currentTime - t0) + ' ms';\n"
@" const w = document.getElementById('w'); for (let i = 0; i < 40 && !w.complete; i++) await new Promise(f => setTimeout(f, 100));\n"
@" r.webp = w.naturalWidth === 512 ? 1 : 0;\n"
@" try { const j = await (await fetch('https://fonts.gstatic.com/s/e/notoemoji/latest/1f496/lottie.json')).json(); r.lottie = j && j.layers ? 1 : 0; } catch (x) { r.lottie = 0; }\n"
@" try { const blob = await (await fetch('https://fonts.gstatic.com/s/e/notoemoji/latest/1f496/512.webp')).arrayBuffer();\n"
@"   const dec = new ImageDecoder({data: blob, type: 'image/webp'}); await dec.tracks.ready;\n"
@"   const f = await dec.decode({frameIndex: 1}); r.decoder = dec.tracks.selectedTrack.frameCount > 1 && f.image.displayWidth === 512 ? 1 : 0; } catch (x) { r.decoder = 0; r.err = String(x); }\n"
@" try { const wk = new Worker(URL.createObjectURL(new Blob([\"onmessage=e=>{const c=new OffscreenCanvas(8,8);const g=c.getContext('2d');g.fillRect(0,0,8,8);postMessage(g.getImageData(0,0,1,1).data[3])}\"])));\n"
@"   r.offscreen = await new Promise(f => { wk.onmessage = e => f(e.data === 255 ? 1 : 0); wk.onerror = () => f(0); wk.postMessage(0); setTimeout(() => f(0), 3000); }); } catch (x) { r.offscreen = 0; }\n"
@" try { const l = document.createElement('link'); l.rel = 'stylesheet'; l.href = 'https://fonts.googleapis.com/css2?family=Noto+Color+Emoji&text=%F0%9F%92%96'; document.head.appendChild(l);\n"
@"   await new Promise(f => { l.onload = f; l.onerror = f; setTimeout(f, 4000); }); await document.fonts.load('64px \"Noto Color Emoji\"', '\u{1F496}');\n"
@"   const n = document.createElement('canvas'); n.width = n.height = 80; const k = n.getContext('2d'); k.font = '64px \"Noto Color Emoji\"'; k.textBaseline = 'top'; k.fillText('\u{1F496}', 4, 4);\n"
@"   const q = k.getImageData(0, 0, 80, 80).data; let nc = 0; for (let i = 0; i < q.length; i += 4) if (q[i+3] > 128 && (Math.abs(q[i]-q[i+1]) > 40 || Math.abs(q[i+1]-q[i+2]) > 40)) nc++;\n"
@"   r.noto = document.fonts.check('64px \"Noto Color Emoji\"', '\u{1F496}') && nc > 200 ? 1 : 0; } catch (x) { r.noto = 0; r.err = String(x); }\n"
@" const g = document.createElement('canvas').getContext('webgl2'); r.webgl = g ? 1 : 0;\n"
@" let ren = '-'; if (g) { const x = g.getExtension('WEBGL_debug_renderer_info'); ren = x ? g.getParameter(x.UNMASKED_RENDERER_WEBGL) : g.getParameter(g.RENDERER); }\n"
@" r.ua = /Chrome\\/\\d+/.test(navigator.userAgent) && !/HeadlessChrome/.test(navigator.userAgent) ? 1 : 0;\n"
@" const br = navigator.userAgentData ? navigator.userAgentData.brands.map(b => b.brand + ' ' + b.version).join(', ') : '-';\n"
@" r.brand = navigator.userAgentData && navigator.userAgentData.brands.some(b => b.brand === 'Chromium') && !navigator.userAgentData.brands.some(b => b.brand === 'Google Chrome') ? 1 : 0;\n"
@" document.title = 'em|' + [r.glyph, r.color, r.anim, r.webp, r.lottie, r.webgl, r.ua, r.decoder, r.offscreen, r.noto, r.brand].join('|') + '|' + ren.replace(/\\|/g, '/') + '|' + navigator.userAgent + '|' + (r.err || '-') + '|' + br.replace(/\\|/g, '/');\n"
@"})()\n" inItem:t];
    PollTitle(t, @"em|", 20, ^(NSString* title) {
      NSArray* f = [title componentsSeparatedByString:@"|"];
      int v[11] = {0};
      for (int i = 0; i < 11 && (NSUInteger)i + 1 < f.count; ++i) v[i] = [f[i + 1] intValue];
      std::printf("SELFTEST-EMOJI chromePages=%d glyph=%d color=%d anim=%d webp=%d lottie=%d webgl=%d ua=%d decoder=%d "
                  "offscreen=%d noto=%d brand=%d\n", ChromePagesEnabled(), v[0], v[1], v[2], v[3], v[4], v[5], v[6], v[7], v[8],
                  v[9], v[10]);
      std::printf("SELFTEST-EMOJI-DEBUG renderer=%s ua=%s err=%s brands=%s\n", f.count > 12 ? [f[12] UTF8String] : "-",
                  f.count > 13 ? [f[13] UTF8String] : "-", f.count > 14 ? [f[14] UTF8String] : "-",
                  f.count > 15 ? [f[15] UTF8String] : "-");
      std::fflush(stdout);
      BrowserClient::SetTestResponse("https://meet.google.com/", "");
      done();
    });
  });
}

// SELFTEST-PAGEFULLSCREEN: a page's own full screen (a video's full-screen button) takes the window into full screen
// with the page filling it, as Arc does (Omar, Dec 15: "full screen does not work full screen"). A real click on a
// button that calls requestFullscreen(). entered: NotArc heard the page go full screen; native: it asked macOS for
// full screen once (a hidden test window only counts the ask); fills: the page card is the whole window with square
// corners; chromeGone: sidebar, toolbar and window buttons are hidden and the left edge doesn't peek the sidebar;
// pageSize: the page's full-screen element is as big as the card; left: document.exitFullscreen() brings everything
// back (sidebar shown again, rounded card, a second ask to leave full screen); saved: the person's sidebar choice
// wasn't touched.
static void RunPageFullscreenCheck(MainWindowController* w, void (^done)(void)) {
  BrowserClient::SetTestResponse("https://fullscreen.example/",
      "<html><head><title>fs</title><style>html,body{margin:0;height:100%}#b{position:fixed;left:0;top:0;width:200px;"
      "height:200px}#v{background:#123;width:320px;height:180px;margin-top:220px}</style></head><body>"
      "<button id=b onclick=\"document.getElementById('v').requestFullscreen()\">full</button><div id=v></div>"
      "<script>document.addEventListener('fullscreenchange',()=>{const v=document.getElementById('v');"
      "document.title='fs|'+(document.fullscreenElement?1:0)+'|'+v.clientWidth+'|'+v.clientHeight;});</script>"
      "</body></html>");
  if ([w sidebarHidden]) [w toggleSidebar:nil];
  BOOL savedBefore = SettingBool(@"sidebarHidden");
  [w openInNewTab:@"https://fullscreen.example/page"];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    ArcItem* t = [w shownItem];
    NSUInteger asks = w.nativeFullScreenTogglesForTest;
    NSRect cardBefore = w.pageCardFrame;
    __block BOOL pageWindowStays = NO;
    [w clickPageForTest:t x:60 y:60];
    PollTitle(t, @"fs|1", 12, ^(NSString* title) {
      NSRect wb = w.window.contentView.bounds, card = w.pageCardFrame;
      BOOL entered = w.pageFullscreen;
      BOOL native = w.nativeFullScreenTogglesForTest == asks + 1;
      BOOL fills = NSEqualRects(card, wb) && w.pageCardRadius == 0;
      BOOL chromeGone = [w sidebarHidden] && !w.toolbarShown &&
                        [w.window standardWindowButton:NSWindowCloseButton].hidden;
      NSArray* f = [title componentsSeparatedByString:@"|"];
      BOOL pageSize = f.count == 4 && fabs([f[2] doubleValue] - card.size.width) < 2 &&
                      fabs([f[3] doubleValue] - card.size.height) < 2;
      // The page's own window (a Chrome-style page is a child window) must not take a screen of its own: only
      // NotArc's window goes into full screen (Chromium starts its own full screen on the page window otherwise).
      int otherFull = 0;
      for (NSWindow* x in NSApp.windows)
        if (x != w.window && (x.styleMask & NSWindowStyleMaskFullScreen)) ++otherFull;
      pageWindowStays = otherFull == 0;
      if (!pageWindowStays) std::printf("SELFTEST-PAGEFULLSCREEN-DEBUG otherFullScreenWindows=%d\n", otherFull);
      [w runJS:@"document.exitFullscreen()" inItem:t];
      PollTitle(t, @"fs|0", 12, ^(NSString* title2) {
        BOOL left = !w.pageFullscreen && ![w sidebarHidden] && w.pageCardRadius > 0 &&
                    NSEqualRects(w.pageCardFrame, cardBefore) && w.nativeFullScreenTogglesForTest == asks + 2;
        BOOL saved = SettingBool(@"sidebarHidden") == savedBefore;
        // again: a second time in and out works the same (Chromium's own full-screen state came back out).
        [w clickPageForTest:t x:60 y:60];
        PollTitle(t, @"fs|1", 12, ^(NSString*) {
          BOOL in2 = w.pageFullscreen;
          [w runJS:@"document.exitFullscreen()" inItem:t];
          PollTitle(t, @"fs|0", 12, ^(NSString*) {
            BOOL again = in2 && !w.pageFullscreen && ![w sidebarHidden];
            std::printf("SELFTEST-PAGEFULLSCREEN entered=%d native=%d fills=%d chromeGone=%d pageSize=%d left=%d saved=%d "
                        "pageWindowStays=%d again=%d\n", entered, native, fills, chromeGone, pageSize, left, saved,
                        pageWindowStays, again);
            if (!pageSize || !left)
              std::printf("SELFTEST-PAGEFULLSCREEN-DEBUG title=%s after=%s card=%s window=%s\n", title.UTF8String,
                          title2.UTF8String, NSStringFromRect(card).UTF8String, NSStringFromRect(wb).UTF8String);
            std::fflush(stdout);
            BrowserClient::SetTestResponse("https://fullscreen.example/", "");
            done();
          });
        });
      });
    });
  });
}

// SELFTEST-WINDOWDRAG: which presses move the window, as in Arc (Omar, Dec 15: "In Arc, if I click either on the web
// view or the browser window, everything moves together"). A press is sent to the window like a real one (a mouse
// down at a point); window drags are counted, not run (a real drag loop follows the real pointer). As recorded in Arc
// 1.177 (notarc-parity/arcvm/sec2drag.json, Dec 15 2026), moves the window: sidebarTop, sidebarEmpty (below the last
// tab), cardTop (the strip above the page card) and, with the sidebar hidden, hiddenTop. Doesn't: cardRight and
// cardBottom (the margin beside and below the card), hiddenLeft/hiddenRight/hiddenBottom, cardLeft (the sidebar's right
// edge resizes the sidebar), button (reload), pill (the address pill), page and pageTop (inside the card).
// stayed: the page is still on the card afterwards (PR #242), window: the window didn't really move.
static void RunWindowDragCheck(MainWindowController* w, void (^done)(void)) {
  NSWindow* win = w.window;
  BrowserClient::SetTestResponse("https://windowdrag.example/",
      "<!doctype html><title>wd</title><body style='margin:0;font:20px sans-serif'><p>Some text to select</p>"
      "<a href='https://example.com/'>a link</a></body>");
  [w openInNewTab:@"https://windowdrag.example/"];
  ArcItem* t = w.shownItem;
  NSRect start = win.frame;
  [w setCountsWindowDragsForTest:YES];
  NSMutableArray<NSString*>* debug = [NSMutableArray array];
  // Presses at every named point; returns name -> 1 when the press started a window drag.
  NSDictionary* (^pressAll)(NSString*) = ^NSDictionary*(NSString* prefix) {
    NSMutableDictionary* got = [NSMutableDictionary dictionary];
    NSDictionary<NSString*, NSValue*>* pts = [w windowDragPointsForTest];
    for (NSString* name in [pts.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
      NSPoint p = pts[name].pointValue;
      NSView* hit = [win.contentView.superview hitTest:p];
      auto ev = ^(NSEventType type) {
        return [NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                              windowNumber:win.windowNumber context:nil eventNumber:0 clickCount:1
                                  pressure:type == NSEventTypeLeftMouseUp ? 0 : 1];
      };
      NSInteger before = [w windowDragsForTest];
      [NSApp postEvent:ev(NSEventTypeLeftMouseUp) atStart:NO];  // ends any tracking loop the press starts
      [win sendEvent:ev(NSEventTypeLeftMouseDown)];
      while (NSEvent* left = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseUp untilDate:nil inMode:NSDefaultRunLoopMode
                                                  dequeue:YES])
        (void)left;
      NSString* key = prefix.length ? [prefix stringByAppendingString:[[name substringToIndex:1].uppercaseString
                                                                          stringByAppendingString:[name substringFromIndex:1]]]
                                    : name;
      key = [key stringByReplacingOccurrencesOfString:@"hiddenCard" withString:@"hidden"];
      got[key] = @([w windowDragsForTest] > before ? 1 : 0);
      [debug addObject:[NSString stringWithFormat:@"%@=%@@%@", key, got[key], NSStringFromClass(hit.class)]];
    }
    return got;
  };
  PollTitle(t, @"wd", 30, ^(NSString*) {
    NSMutableDictionary* got = [pressAll(@"") mutableCopy];
    BOOL wasHidden = [w sidebarHidden];
    if (!wasHidden) [w toggleSidebar:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1200 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      NSDictionary* hidden = pressAll(@"hidden");
      for (NSString* k in @[ @"hiddenTop", @"hiddenLeft", @"hiddenRight", @"hiddenBottom", @"hiddenPage" ])
        got[k] = hidden[k] ?: @(-1);
      if (!wasHidden) [w toggleSidebar:nil];
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1200 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        ChromePageHost* host = [w chromePageOfShownForTest];
        NSWindow* page = host.pageWindow;
        BOOL stayed = !ChromePagesEnabled() || (page && page.parentWindow == win);
        BOOL window = NSEqualPoints(win.frame.origin, start.origin);
        [w setCountsWindowDragsForTest:NO];
        auto yes = ^int(NSString* k) { return [got[k] intValue] == 1; };
        auto no = ^int(NSString* k) { return [got[k] intValue] == 0; };
        std::printf("SELFTEST-WINDOWDRAG sidebarTop=%d sidebarEmpty=%d cardTop=%d cardRight=%d cardBottom=%d cardLeft=%d "
                    "button=%d pill=%d page=%d pageTop=%d hiddenTop=%d hiddenLeft=%d hiddenRight=%d hiddenBottom=%d "
                    "hiddenPage=%d stayed=%d window=%d\n",
                    yes(@"sidebarTop"), yes(@"sidebarEmpty"), yes(@"cardTop"), no(@"cardRight"), no(@"cardBottom"),
                    no(@"cardLeft"), no(@"button"), no(@"pill"), no(@"page"), no(@"pageTop"), yes(@"hiddenTop"),
                    no(@"hiddenLeft"), no(@"hiddenRight"), no(@"hiddenBottom"), no(@"hiddenPage"), stayed, window);
        std::printf("SELFTEST-WINDOWDRAG-DEBUG %s\n", [debug componentsJoinedByString:@" "].UTF8String);
        std::fflush(stdout);
        if (t && w.shownItem == t) [w closeCurrentTab];
        BrowserClient::SetTestResponse("https://windowdrag.example/", "");
        done();
      });
    });
  });
}

// SELFTEST-NETWORKINSPECTOR: View > Developer > Network Inspector, as in Arc (networkInspector:): Developer Tools
// open on the Network panel. item: the item is there under Developer and the window takes it; panel: choosing it
// sets Developer Tools' own saved panel to Network (the test run doesn't open the Developer Tools window itself).
static void RunNetworkInspectorCheck(MainWindowController* w, void (^done)(void)) {
  NSMenuItem* it = MenuItemAtPath(NSApp.mainMenu, @"View/Developer/Network Inspector");
  BOOL item = it && it.action && [w respondsToSelector:it.action];
  if (item) [NSApp sendAction:it.action to:w from:it];
  NSString* panel = w.devToolsSelectedPanelForTest;
  std::printf("SELFTEST-NETWORKINSPECTOR item=%d panel=%d\n", item, [panel isEqualToString:@"\"network\""]);
  if (![panel isEqualToString:@"\"network\""]) std::printf("NETWORKINSPECTOR-DEBUG panel=%s\n", panel.UTF8String ?: "-");
  std::fflush(stdout);
  done();
}

// SELFTEST-FINDREPLACE: Edit > Find > Find and Replace (Opt+Cmd+F), as in Arc (arc_performFindPanelAction:), in a
// note: the find bar opens with its replace field. item: the item is there with Arc's keys and asks for the replace
// interface; enabled: a note's page takes it; bar: choosing it shows the find bar over the note.
static void RunFindReplaceCheck(MainWindowController* w, void (^done)(void)) {
  NSMenuItem* it = MenuItemAtPath(NSApp.mainMenu, @"Edit/Find/Find and Replace");
  BOOL keys = [it.keyEquivalent isEqualToString:@"f"] &&
              (it.keyEquivalentModifierMask & NSEventModifierFlagDeviceIndependentFlagsMask) ==
                  (NSEventModifierFlagOption | NSEventModifierFlagCommand);
  BOOL item = it && keys && it.action == @selector(performFindPanelAction:) &&
              it.tag == NSTextFinderActionShowReplaceInterface;
  NSWindow* scratch = [[NSWindow alloc] initWithContentRect:NSMakeRect(-3000, -3000, 600, 400)
                                                  styleMask:NSWindowStyleMaskBorderless
                                                    backing:NSBackingStoreBuffered
                                                      defer:NO];
  scratch.releasedWhenClosed = NO;
  scratch.alphaValue = 0.01;
  NoteEditorView* ed = [[NoteEditorView alloc] initWithFrame:scratch.contentView.bounds];
  ed.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [scratch.contentView addSubview:ed];
  [scratch orderBack:nil];
  NoteTextView* tv = ed.textView;
  [tv.textStorage setAttributedString:[[NSAttributedString alloc] initWithString:@"Groceries\ncat food, cat toy, cat bed"]];
  [scratch makeFirstResponder:tv];
  BOOL enabled = item && [tv validateUserInterfaceItem:it];
  if (item) [tv performFindPanelAction:it];
  NSScrollView* sv = tv.enclosingScrollView;
  BOOL bar = sv.isFindBarVisible;
  [scratch orderOut:nil];
  [ed removeFromSuperview];
  [scratch close];
  std::printf("SELFTEST-FINDREPLACE item=%d enabled=%d bar=%d\n", item, enabled, bar);
  std::fflush(stdout);
  done();
}

// SELFTEST-BLANKWINDOW: File > Blank Window (Ctrl+Cmd+N) as Arc 1.177 does it (shots/arc/19/blank-window-*; the old
// "no Command Bar" guess was wrong: Arc shows it). item: the item is there with Arc's keys and can be chosen; opened:
// it opens one more window; bar: the Command Bar is up over it; sidebar: "This Window" heading, no Favorites, no
// Pinned, no tabs; apart: its Space is its own (not added to the other windows', not saved with the windows) and on
// the same profile as the window it came from; tabs: a tab opened there stays in that window only, and an about:blank
// tab reads "about:blank" in its row and in the address pill (Arc: no new tab page; shots/arc/19/blank-tab-*); closed:
// closing it
// leaves the windows as they were, and its tabs go with it.
static void RunBlankWindowCheck(MainWindowController* w, void (^done)(void)) {
  NSMenuItem* it = MenuItemAtPath(NSApp.mainMenu, @"File/Blank Window");
  BOOL keys = [it.keyEquivalent isEqualToString:@"n"] &&
              (it.keyEquivalentModifierMask & NSEventModifierFlagDeviceIndependentFlagsMask) ==
                  (NSEventModifierFlagControl | NSEventModifierFlagCommand);
  // The window's own command (a test window is never key, so it's sent to the window as the key one would be).
  BOOL item = it && keys && it.action && [w respondsToSelector:it.action];
  NSUInteger before = [MainWindowController openWindowCount];
  NSWindow* front = nil;
  if (item) {
    NSSet* had = [NSSet setWithArray:NSApp.windows];
    [NSApp sendAction:it.action to:w from:it];
    for (NSWindow* x in NSApp.windows)
      if (![had containsObject:x] && [x.delegate isKindOfClass:MainWindowController.class]) front = x;
  }
  MainWindowController* nw = (MainWindowController*)front.delegate;
  BOOL opened = [MainWindowController openWindowCount] == before + 1 && nw;
  NSUInteger spacesBefore = w.spaces.count, tabsBefore = 0;
  for (ArcSpace* s in w.spaces) tabsBefore += s.allTabs.count;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 700 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    BOOL bar = opened && nw.commandBarWindow.isVisible;
    NSDictionary* d = [nw incognitoLookForTest];
    BOOL sidebar = opened && nw.isBlankWindow && [d[@"title"] isEqual:@"This Window"] && ![d[@"favorites"] boolValue] &&
                   ![d[@"pinned"] boolValue] && nw.currentSpace.allTabs.count == 0;
    BOOL apart = opened && w.spaces.count == spacesBefore && ![w.spaces containsObject:nw.currentSpace] && !nw.isIncognito &&
                 [nw.currentSpace.profileDirectory ?: @"" isEqual:w.currentSpace.profileDirectory ?: @""];
    for (NSDictionary* s in [MainWindowController windowStateList])
      if ([s[@"space"] isEqual:nw.currentSpace.spaceID]) apart = NO;
    [nw hideCommandBar];
    [nw openInNewTab:@"about:blank"];
    NSUInteger tabsAfter = 0;
    for (ArcSpace* s in w.spaces) tabsAfter += s.allTabs.count;
    BOOL tabs = nw.currentSpace.allTabs.count == 1 && tabsAfter == tabsBefore;
    NSString* dbg = [NSString stringWithFormat:@"blank=%d look=%@ spaces=%lu/%lu tabs=%lu main=%lu/%lu", nw.isBlankWindow, d,
                                               (unsigned long)w.spaces.count, (unsigned long)spacesBefore,
                                               (unsigned long)nw.currentSpace.allTabs.count, (unsigned long)tabsAfter,
                                               (unsigned long)tabsBefore];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      NSString* pill = ((NSTextField*)[nw valueForKey:@"_addressPillText"]).stringValue;
      ArcItem* t = nw.currentSpace.unpinned.children.firstObject;
      BOOL blankLook = [pill isEqualToString:@"about:blank"] && [t.url isEqualToString:@"about:blank"] &&
                       (!t.title.length || [t.title isEqualToString:@"about:blank"]);
      if (!blankLook) std::printf("SELFTEST-BLANKWINDOW-TAB pill=%s url=%s title=%s\n", pill.UTF8String, t.url.UTF8String, t.title.UTF8String);
      [front close];
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        NSUInteger tabsLeft = 0;
        for (ArcSpace* s in w.spaces) tabsLeft += s.allTabs.count;
        BOOL closed = [MainWindowController openWindowCount] == before && tabsLeft == tabsBefore;
        BOOL tabsOk = tabs && blankLook;
        std::printf("SELFTEST-BLANKWINDOW item=%d opened=%d bar=%d sidebar=%d apart=%d tabs=%d closed=%d\n", item, opened,
                    bar, sidebar, apart, tabsOk, closed);
        if (!(item && opened && bar && sidebar && apart && tabsOk && closed))
          std::printf("SELFTEST-BLANKWINDOW-DEBUG %s\n", [dbg stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String);
        std::fflush(stdout);
        done();
      });
    });
  });
}

// SELFTEST-GETTINGSTARTED: Help > Getting Started shows the welcome again, as Arc's does (its action is
// showWelcomeToArc:). item: the menu item is there and can be chosen; shown: choosing it puts the welcome over the
// window; closes: going through the welcome takes it away again; kept: the window's tabs are still there.
static void RunGettingStartedCheck(MainWindowController* w, void (^done)(void)) {
  NSMenuItem* it = MenuItemAtPath(NSApp.mainMenu, @"Help/Getting Started");
  NSUInteger tabs = w.currentSpace.unpinned.children.count;
  BOOL item = it && it.action && [NSApp targetForAction:it.action to:it.target from:it] != nil;
  if (item) [it.menu performActionForItemAtIndex:[it.menu indexOfItem:it]];
  WelcomeView* wv = w.welcomeViewForTest;
  BOOL shown = wv && wv.superview == w.window.contentView;
  for (int i = 0; i < 12 && w.welcomeViewForTest; ++i) {
    if ([wv.page isEqual:@"import"]) [wv skipImport];
    else [wv next];
  }
  BOOL closes = shown && w.welcomeViewForTest == nil;
  BOOL kept = w.currentSpace.unpinned.children.count == tabs;
  std::printf("SELFTEST-GETTINGSTARTED item=%d shown=%d closes=%d kept=%d\n", item, shown, closes, kept);
  std::fflush(stdout);
  done();
}

// Calls `then` with YES once `cond` holds (checked every 0.1 s), or with NO after `timeout` seconds.
static void PollFor(BOOL (^cond)(void), double timeout, void (^then)(BOOL)) {
  if (cond()) return then(YES);
  if (timeout <= 0) return then(NO);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(),
                 ^{ PollFor(cond, timeout - 0.1, then); });
}

// SELFTEST-PAGEKEYMENU: with Chrome-style pages, a click into the page makes the page's own window (a child window of
// NotArc's) the key window. The test Mac (Dec 17, 0.30.18) showed View > Show/Hide Sidebar greyed out and Cmd-S doing
// nothing after that click, as the page window's responder chain never reaches the browser window. In Arc, the menu
// keeps working whatever was clicked. Fields: menuTargets (the commands of the window - Show/Hide Sidebar, New Tab,
// Reload, Back - find the window as their target with the page window key), menuItem (Show/Hide Sidebar is enabled
// then), pageKeeps (Copy and Select All still go to the page itself, not the window), windowCmds (Close, Minimize, Zoom
// and Full Screen act on NotArc's window, not the page's), mainKey (Show/Hide Sidebar is enabled with NotArc's own window
// key), otherWindow (a window that isn't
// NotArc's, e.g. Settings, gets nothing from this window).
static void RunPageKeyMenuCheck(MainWindowController* w, void (^done)(void)) {
  NSWindow* win = w.window;
  if (!ChromePagesEnabled()) {
    std::printf("SELFTEST-PAGEKEYMENU skipped=1 chromePages=0\n");
    std::fflush(stdout);
    return done();
  }
  [w openInNewTab:@"about:blank"];
  PollFor(^BOOL { return [w chromePageOfShownForTest].pageWindow.parentWindow == win; }, 10, ^(BOOL attached) {
    NSWindow* page = [w chromePageOfShownForTest].pageWindow;
    SEL fallback = NSSelectorFromString(@"targetForAction:keyWindow:");
    BOOL has = [NSApp respondsToSelector:fallback];
    id (*call)(id, SEL, SEL, NSWindow*) = (id (*)(id, SEL, SEL, NSWindow*))objc_msgSend;
    auto target = ^id(SEL a, NSWindow* key) { return has ? call(NSApp, fallback, a, key) : nil; };
    BOOL menuTargets = attached && page;
    NSMutableString* dbg = [NSMutableString string];
    for (NSString* name in @[ @"toggleSidebar:", @"newTab:", @"reloadPage:", @"goBack:" ]) {
      id t = target(NSSelectorFromString(name), page);
      [dbg appendFormat:@" %@->%@", name, t ? NSStringFromClass([t class]) : @"nil"];
      if (t != w) menuTargets = NO;
    }
    NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:@"Show/Hide Sidebar" action:@selector(toggleSidebar:) keyEquivalent:@""];
    id it = target(@selector(toggleSidebar:), page);
    BOOL menuItem = it == w && (![it respondsToSelector:@selector(validateMenuItem:)] || [it validateMenuItem:item]);
    BOOL pageKeeps = page != nil;
    for (NSString* name in @[ @"copy:", @"selectAll:" ]) {
      id t = target(NSSelectorFromString(name), page);
      [dbg appendFormat:@" %@->%@", name, t ? NSStringFromClass([t class]) : @"nil"];
      if (!t || t == w) pageKeeps = NO;
    }
    // Window commands go to NotArc's window (or its controller), never to the page's own window: closing or zooming
    // that would pull the page off its card.
    BOOL windowCmds = page != nil;
    for (NSString* name in @[ @"performClose:", @"performMiniaturize:", @"performZoom:", @"toggleFullScreen:" ]) {
      id t = target(NSSelectorFromString(name), page);
      [dbg appendFormat:@" %@->%@", name, t ? NSStringFromClass([t class]) : @"nil"];
      if (t != w && t != win) windowCmds = NO;
    }
    // The same with NotArc's own window key (a click in the sidebar): the test Mac showed Show/Hide Sidebar grey there
    // too, as AppKit's NSWindow answers -toggleSidebar: itself before the responder chain reaches the window's controller.
    id mt = target(@selector(toggleSidebar:), win);
    [dbg appendFormat:@" mainKey:toggleSidebar:->%@", mt ? NSStringFromClass([mt class]) : @"nil"];
    BOOL mainKey = has && (mt == w || mt == win) &&
                   (![mt respondsToSelector:@selector(validateMenuItem:)] || [mt validateMenuItem:item]);
    NSWindow* other = [[NSWindow alloc] initWithContentRect:NSMakeRect(-20000, -20000, 50, 50) styleMask:NSWindowStyleMaskTitled
                                                    backing:NSBackingStoreBuffered defer:YES];
    other.releasedWhenClosed = NO;
    BOOL otherWindow = has && target(@selector(toggleSidebar:), other) != w;
    std::printf("SELFTEST-PAGEKEYMENU menuTargets=%d menuItem=%d pageKeeps=%d windowCmds=%d mainKey=%d otherWindow=%d\n",
                menuTargets, menuItem, pageKeeps, windowCmds, mainKey, otherWindow);
    if (!(menuTargets && menuItem && pageKeeps && windowCmds && mainKey && otherWindow))
      std::printf("SELFTEST-PAGEKEYMENU-DEBUG has=%d attached=%d%s\n", has, attached, dbg.UTF8String);
    std::fflush(stdout);
    [w closeCurrentTab];
    done();
  });
}

// SELFTEST-SIDEBARFOCUS: the sidebar keeps its brightness while the page has focus, as in Arc, and dims only when
// the window really isn't the active one (Omar, Dec 15: clicking into a page made the sidebar lighter). pageMain:
// with the window's own page window (a Chrome-style page, a child window) main and key, the window looks active;
// pageKey: the same with only the page key; otherWindow: another window in front dims it; otherApp: another app in
// front dims it; realPage: with Chrome-style pages, the shown tab's page really is a child window of this window
// (so the rule covers it).
static void RunSidebarFocusCheck(MainWindowController* w, void (^done)(void)) {
  NSWindow* win = w.window;
  NSWindow* page = [[NSWindow alloc] initWithContentRect:NSMakeRect(-20000, -20000, 50, 50) styleMask:NSWindowStyleMaskBorderless
                                                 backing:NSBackingStoreBuffered defer:YES];
  page.releasedWhenClosed = NO;
  [win addChildWindow:page ordered:NSWindowAbove];
  NSWindow* other = [[NSWindow alloc] initWithContentRect:NSMakeRect(-20000, -20000, 50, 50) styleMask:NSWindowStyleMaskTitled
                                                  backing:NSBackingStoreBuffered defer:YES];
  other.releasedWhenClosed = NO;
  // Through the sidebar itself: applies the state, reads the sidebar's brightness, puts it back.
  BOOL pageMain = ![w sidebarDimmedForMain:page key:page appActive:YES];
  BOOL pageKey = ![w sidebarDimmedForMain:win key:page appActive:YES] && ![w sidebarDimmedForMain:nil key:page appActive:YES];
  BOOL otherWindow = [w sidebarDimmedForMain:other key:other appActive:YES];
  BOOL otherApp = [w sidebarDimmedForMain:page key:page appActive:NO] && [w sidebarDimmedForMain:win key:win appActive:NO];
  [win removeChildWindow:page];
  BOOL realPage = !ChromePagesEnabled();
  if (!realPage)
    for (NSWindow* c in win.childWindows)
      if (c.isVisible || c.frame.size.width > 1) realPage = YES;
  std::printf("SELFTEST-SIDEBARFOCUS pageMain=%d pageKey=%d otherWindow=%d otherApp=%d realPage=%d\n", pageMain, pageKey,
              otherWindow, otherApp, realPage);
  std::fflush(stdout);
  RunPageKeyMenuCheck(w, done);
}

// SELFTEST-JUMPSELECTION: Edit > Find > Jump to Selection (Cmd-J) scrolls the page back to its selected text, as
// in Arc. selected: text far down the page is selected while the page is at the top; jumped: after the command
// the page has scrolled so that text is on screen.
static void RunJumpSelectionCheck(MainWindowController* w, void (^done)(void)) {
  BrowserClient::SetTestResponse("https://jump.example/",
      "<html><head><title>jump</title></head><body style='margin:0'><div style='height:5000px'></div>"
      "<p id=x>far down</p><div style='height:2000px'></div></body></html>");
  [w openInNewTab:@"https://jump.example/page"];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    ArcItem* t = [w shownItem];
    [w runJS:@"(()=>{const r=document.createRange();r.selectNodeContents(document.getElementById('x'));"
             @"getSelection().removeAllRanges();getSelection().addRange(r);scrollTo(0,0);"
             @"document.title='js|'+getSelection().toString()+'|'+scrollY;})()"
        inItem:t];
    PollTitle(t, @"js|", 10, ^(NSString* before) {
      BOOL selected = [before isEqualToString:@"js|far down|0"];
      [NSApp sendAction:@selector(jumpToSelection:) to:w from:nil];
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [w runJS:@"(()=>{const b=document.getElementById('x').getBoundingClientRect();"
                 @"document.title='jd|'+(b.top>=0&&b.bottom<=innerHeight?1:0)+'|'+scrollY;})()"
            inItem:t];
        PollTitle(t, @"jd|", 10, ^(NSString* after) {
          BOOL jumped = [after hasPrefix:@"jd|1|"];
          std::printf("SELFTEST-JUMPSELECTION selected=%d jumped=%d\n", selected, jumped);
          if (!selected || !jumped) std::printf("SELFTEST-JUMPSELECTION-DEBUG %s %s\n", before.UTF8String, after.UTF8String);
          std::fflush(stdout);
          BrowserClient::SetTestResponse("https://jump.example/", "");
          done();
        });
      });
    });
  });
}

// Calls `then` once `cond` holds, or after `tries` half-second checks.
static void ParityWaitUntil(BOOL (^cond)(void), int tries, void (^then)(void)) {
  if (cond() || tries <= 0) return then();
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    ParityWaitUntil(cond, tries - 1, then);
  });
}

// Front-to-back place of a window among the windows on screen (CGWindowList order), or -1.
static long ScreenOrderOf(NSWindow* win) {
  if (!win) return -1;
  CFArrayRef list = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID);
  long at = -1;
  for (CFIndex i = 0; list && i < CFArrayGetCount(list); ++i) {
    NSDictionary* d = (__bridge NSDictionary*)CFArrayGetValueAtIndex(list, i);
    if ([d[(id)kCGWindowNumber] longValue] == win.windowNumber) { at = i; break; }
  }
  if (list) CFRelease(list);
  return at;
}

// SELFTEST-FLOATABOVE: the floating video (Arc's mini video over the sidebar's bottom-left, when you leave a tab that
// plays one) is in front of the page, never under it (Omar, Dec 15 2026: in 0.30.15 the white page covered the
// video's right side). The page is the shown tab's own window with Chrome-style pages, else the NotArc window.
// floated: leaving the playing tab floats its video; overlaps: the video reaches over the page (so the order shows);
// above: the video is in front of the page; afterSwitch / afterResize: still in front after showing another tab and
// after the window changes size (both re-place the page); attached: the page stays on its card (PR #242).
static void RunFloatAboveCheck(MainWindowController* w, void (^done)(void)) {
  NSString* dir = [NSHomeDirectory() stringByAppendingPathComponent:@"NotArcMediaTest"];
  NSData* html = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"media-test.html"]];
  NSData* webm = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"media-test.webm"]];
  if (!html || !webm) {
    std::printf("SELFTEST-FLOATABOVE chromePages=%d floated=0 overlaps=0 above=0 afterSwitch=0 afterResize=0 attached=0 "
                "fixture=0\n", ChromePagesEnabled());
    std::fflush(stdout);
    return done();
  }
  auto serve = [](NSString* url, NSData* d) {
    BrowserClient::SetTestResponse(url.UTF8String, d ? std::string((const char*)d.bytes, d.length) : std::string());
  };
  serve(@"https://floatabove.example/watch", html);
  serve(@"https://floatabove.example/media-test.webm", webm);
  // A narrow sidebar, as in Omar's screenshot: the video (222 pt, 20 pt in) then reaches over the page card.
  CGFloat sidebarWas = w.sidebarWidth;
  [w setSidebarWidth:200];
  [w openInNewTab:@"https://floatabove.example/watch"];
  ArcItem* t = w.shownItem;
  BOOL (^floating)(void) = ^BOOL { return w.floatingVideoWindow != nil && w.floatingVideoItem == t; };
  NSWindow* (^page)(void) = ^NSWindow* {
    ChromePageHost* h = w.chromePageOfShownForTest;
    return h ? h.pageWindow : w.window;
  };
  BOOL (^above)(void) = ^BOOL {
    long v = ScreenOrderOf(w.floatingVideoWindow), p = ScreenOrderOf(page());
    return v >= 0 && p >= 0 && v < p;
  };
  ParityWaitUntil(^{ [w pollMediaNow]; return t.mediaPlaying; }, 30, ^{
    [w openInNewTab:@"https://example.com/float-above-1"];
    ParityWaitUntil(floating, 16, ^{
      // Let the new tab's page settle on its card (it's attached as the window's child once it has a frame).
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        BOOL floated = floating();
        NSRect vf = w.floatingVideoWindow.frame, pf = page().frame;
        BOOL overlaps = NSIntersectsRect(vf, pf);
        BOOL above1 = above();
        std::printf("FLOATABOVE-DEBUG video=%s page=%s orderVideo=%ld orderPage=%ld main=%ld children=%lu\n",
                    NSStringFromRect(vf).UTF8String, NSStringFromRect(pf).UTF8String, ScreenOrderOf(w.floatingVideoWindow),
                    ScreenOrderOf(page()), ScreenOrderOf(w.window), (unsigned long)w.window.childWindows.count);
        [w openInNewTab:@"https://example.com/float-above-2"];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
          BOOL afterSwitch = floating() && above();
          NSRect was = w.window.frame;
          [w.window setFrame:NSInsetRect(was, 10, 10) display:YES];
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1000 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            BOOL afterResize = floating() && above();
            ChromePageHost* h = w.chromePageOfShownForTest;
            NSRect card = h ? [h.placeholder.window convertRectToScreen:[h.placeholder convertRect:h.placeholder.bounds toView:nil]]
                            : NSZeroRect;
            BOOL attached = !h || (h.pageWindow.parentWindow == w.window && NSEqualRects(NSIntegralRect(h.pageWindow.frame),
                                                                                         NSIntegralRect(card)));
            std::printf("SELFTEST-FLOATABOVE chromePages=%d floated=%d overlaps=%d above=%d afterSwitch=%d afterResize=%d "
                        "attached=%d fixture=1\n", ChromePagesEnabled(), floated, overlaps, above1, afterSwitch, afterResize,
                        attached);
            std::fflush(stdout);
            [w.window setFrame:was display:YES];
            [w setSidebarWidth:sidebarWas];
            [w pressFloatingControl:@"close"];
            [w runJS:@"document.querySelectorAll('video,audio').forEach(m=>m.pause())" inItem:t];
            serve(@"https://floatabove.example/watch", nil);
            serve(@"https://floatabove.example/media-test.webm", nil);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), done);
          });
        });
      });
    });
  });
}

// SELFTEST-MENUCMDS2: four more of Arc's menu commands. quote: Copy URL as Quote with "brown fox" selected copies
// the page's address plus a text-fragment link to it (#:~:text=brown%20fox), on the test pasteboard; quoteEscape: the
// fragment's own syntax characters are escaped; findSeed: Use Selection to Find takes the selection and Find opens
// with it; separate: Separate Page from Split View leaves the page open as its own tab, shown, and the split gone;
// share: Share… has the page's address to share (the menu itself isn't shown in a test run).
static void RunMenuCmds2Check(MainWindowController* w, void (^done)(void)) {
  BrowserClient::SetTestResponse("https://quote.example/",
      "<html><head><title>quote</title></head><body><p id=x>The quick brown fox jumps</p></body></html>");
  [w openInNewTab:@"https://quote.example/page#top"];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    ArcItem* t = [w shownItem];
    [w runJS:@"(()=>{const n=document.getElementById('x').firstChild;const r=document.createRange();"
             @"r.setStart(n,10);r.setEnd(n,19);getSelection().removeAllRanges();getSelection().addRange(r);"
             @"document.title='sel|'+getSelection();})()"
        inItem:t];
    PollTitle(t, @"sel|", 10, ^(NSString*) {
      [[w copyPasteboard] clearContents];
      [NSApp sendAction:@selector(copyCurrentURLAsQuote:) to:w from:nil];
      [NSApp sendAction:@selector(useSelectionToFind:) to:w from:nil];
      // Both read the selection through DevTools, so wait for both answers (slow with four parts side by side).
      ParityWaitUntil(^{ return (BOOL)([[w copyPasteboard] stringForType:NSPasteboardTypeString].length && [w findSeedForTest].length); },
                      20, ^{
        NSString* copied = [[w copyPasteboard] stringForType:NSPasteboardTypeString];
        BOOL quote = [copied isEqualToString:@"https://quote.example/page#:~:text=brown%20fox"];
        BOOL quoteEscape = [QuoteLinkFor(@"https://a.example/", @"a-b, c&d") isEqualToString:@"https://a.example/#:~:text=a%2Db%2C%20c%26d"] &&
                           [QuoteLinkFor(@"https://a.example/x", @"  ") isEqualToString:@"https://a.example/x"];
        BOOL seeded = [[w findSeedForTest] isEqualToString:@"brown fox"];
        BOOL share = [[w shareItems].firstObject isEqual:[NSURL URLWithString:@"https://quote.example/page#top"]];
        // Separate: split the page with a second one, then separate the shown pane.
        BrowserClient::SetTestResponse("https://quote2.example/", "<html><head><title>two</title></head><body>2</body></html>");
        [w openInNewTab:@"https://quote2.example/page"];
        ArcItem* two = [w shownItem];
        [w showItem:t];
        BOOL split = [w splitShownWithItem:two side:0];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
          [w showItem:two];
          BOOL wasSplit = [w splitGroupOfShown] != nil;
          [NSApp sendAction:@selector(separatePageFromSplit:) to:w from:nil];
          BOOL separate = split && wasSplit && [w shownItem] == two && [w splitGroupOfShown] == nil;
          // Spaces > Change Profile shows the Space's profiles, its own ticked, then New Profile… and Rename Profile….
          [NSApp sendAction:@selector(changeProfileForCurrentSpace:) to:w from:nil];
          NSMenu* pm = [w lastPoppedMenuForTest];
          NSInteger ticked = 0;
          for (NSMenuItem* i in pm.itemArray) if (i.state == NSControlStateValueOn) ++ticked;
          BOOL changeProfile = pm.itemArray.count >= 3 && ticked == 1 &&  // profiles | New Profile… (Arc)
                               
                               [[pm.itemArray valueForKey:@"title"] containsObject:@"New Profile..."];
          // File > New Profile is on NotArc's command (the name prompt is modal, so it isn't run here).
          NSMenuItem* np = nil;
          for (NSMenuItem* top in NSApp.mainMenu.itemArray)
            if ([top.title isEqualToString:@"File"])
              for (NSMenuItem* i in top.submenu.itemArray) if ([i.title isEqualToString:@"New Profile"]) np = i;
          BOOL newProfile = np.action == @selector(newProfileForSpace:) &&
                            [w respondsToSelector:np.action];
          // Help > Export Notes: every saved note as Markdown, named by its first line, in a new folder.
          ArcItem* note = [w createNoteWithID:nil];
          [w typeInNote:@"Parity export note\nsecond line"];
          NSString* outDir = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
          NSString* made = [w exportAllNotesInto:outDir];
          NSString* md = [NSString stringWithContentsOfFile:[made stringByAppendingPathComponent:@"Parity export note.md"]
                                                   encoding:NSUTF8StringEncoding error:nil];
          BOOL exportNotes = note && [made.lastPathComponent hasPrefix:@"NotArc-Notes-Export-"] && [md containsString:@"second line"];
          if (!exportNotes) std::printf("SELFTEST-MENUCMDS2-DEBUG made=%s files=%s\n", made.UTF8String ?: "-",
              [[NSFileManager.defaultManager contentsOfDirectoryAtPath:made error:nil] componentsJoinedByString:@","].UTF8String ?: "-");
          [NSFileManager.defaultManager removeItemAtPath:outDir error:nil];
          std::printf("SELFTEST-MENUCMDS2 quote=%d quoteEscape=%d findSeed=%d separate=%d share=%d changeProfile=%d "
                      "newProfile=%d exportNotes=%d\n", quote, quoteEscape, seeded, separate, share, changeProfile, newProfile,
                      exportNotes);
          if (!quote || !seeded || !separate)
            std::printf("SELFTEST-MENUCMDS2-DEBUG copied=%s seed=%s split=%d wasSplit=%d\n", copied.UTF8String ?: "-",
                        [w findSeedForTest].UTF8String ?: "-", split, wasSplit);
          std::fflush(stdout);
          BrowserClient::SetTestResponse("https://quote.example/", "");
          BrowserClient::SetTestResponse("https://quote2.example/", "");
          done();
        });
      });
    });
  });
}

// SELFTEST-VIEWAPPEARANCE: View > Appearance, as in Arc. menu: the submenu has Arc's label and Automatic, Light and Dark;
// dark/light: picking one, pages see it (prefers-color-scheme) without a reload; checked: the picked item is ticked;
// automatic: back to following macOS; kept: the choice is saved.
static NSMenuItem* FindMenuItem(NSMenu* m, NSString* title, NSMenu* parentTitled) {
  for (NSMenuItem* i in m.itemArray) {
    if ([i.title isEqualToString:title] && (!parentTitled || i.menu == parentTitled)) return i;
    if (i.submenu) {
      NSMenuItem* f = FindMenuItem(i.submenu, title, parentTitled);
      if (f) return f;
    }
  }
  return nil;
}
static void RunAppearanceCheck(MainWindowController* w, void (^done)(void)) {
  BrowserClient::SetTestResponse("https://scheme.example/",
      "<html><head><title>s</title><script>const q=matchMedia('(prefers-color-scheme: dark)');"
      "const t=()=>document.title='scheme|'+(q.matches?'dark':'light');q.onchange=t;onload=t;</script></head>"
      "<body>s</body></html>");
  NSMenuItem* app = FindMenuItem(NSApp.mainMenu, @"Appearance", nil);
  NSMenu* sub = app.submenu;
  NSArray* titles = [sub.itemArray valueForKey:@"title"];
  BOOL menu = [titles isEqualToArray:@[ @"Websites, Easels, and Notes will use:", @"Automatic", @"Light", @"Dark" ]] &&
              [app.menu.title isEqualToString:@"View"];
  if (!menu) { std::printf("SELFTEST-VIEWAPPEARANCE menu=0 dark=0 light=0 checked=0 automatic=0 kept=0\n"); std::fflush(stdout); done(); return; }
  NSMenuItem *autoItem = sub.itemArray[1], *light = sub.itemArray[2], *dark = sub.itemArray[3];
  [w openInNewTab:@"https://scheme.example/a"];
  ArcItem* t = [w shownItem];
  PollTitle(t, @"scheme|", 10, ^(NSString*) {
    [NSApp sendAction:dark.action to:dark.target from:dark];
    PollTitle(t, @"scheme|dark", 6, ^(NSString* d) {
      BOOL isDark = [d isEqualToString:@"scheme|dark"];
      [NSApp.mainMenu update];
      [sub update];
      BOOL checked = dark.state == NSControlStateValueOn && light.state == NSControlStateValueOff;
      BOOL kept = [SettingObject(@"webAppearance") integerValue] == 2;
      [NSApp sendAction:light.action to:light.target from:light];
      PollTitle(t, @"scheme|light", 6, ^(NSString* l) {
        BOOL isLight = [l isEqualToString:@"scheme|light"];
        [NSApp sendAction:autoItem.action to:autoItem.target from:autoItem];
        BOOL sysDark = [[NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]]
            isEqualToString:NSAppearanceNameDarkAqua];
        NSString* want = sysDark ? @"scheme|dark" : @"scheme|light";
        PollTitle(t, want, 6, ^(NSString* a) {
        BOOL automatic = WebAppearanceMode() == 0 && [a isEqualToString:want];
        std::printf("SELFTEST-VIEWAPPEARANCE menu=%d dark=%d light=%d checked=%d automatic=%d kept=%d\n", menu, isDark, isLight,
                    checked, automatic, kept);
        if (!isLight || !isDark) std::printf("SELFTEST-VIEWAPPEARANCE-DEBUG dark=%s light=%s system=%s\n", d.UTF8String, l.UTF8String,
                                             [NSApp.effectiveAppearance.name UTF8String]);
        std::fflush(stdout);
        BrowserClient::SetTestResponse("https://scheme.example/", "");
        done();
        });
      });
    });
  });
}

BOOL RunParitySelfTest(MainWindowController* window, NSString* only, void (^done)(void)) {
  if (RunMenusParitySelfTest(window, only, done)) return YES;  // sections 14-19 (app/parity_menus_selftests.mm)
  if (RunWindowSidebarSelfTest(window, only, done)) return YES;  // sections 2, 3, 20, 21 (window_sidebar_selftests.mm)
  if (RunHistoryParitySelfTest(window, only, done)) return YES;  // History (section 8): app/history_parity_selftests.mm
  if (RunCommandBarParitySelfTest(window, only, done)) return YES;  // Command bar (section 7): app/cmdbar_parity_selftests.mm
  if (RunSplitParitySelfTest(window, only, done)) return YES;  // Split view (section 10): app/split_parity_selftests.mm
  if (RunDownloadsParitySelfTest(window, only, done)) return YES;  // Downloads (section 9): app/downloads_parity_selftests.mm
  if (RunSidebarDragSelfTest(window, only, done))
    return YES;  // the end of a tab list drag: app/sidebar_drag_selftests.mm
  // The parity part of the suite, Chrome-style pages on. scripts/selftest.sh runs it as four runs, parity1 to parity4,
  // two side by side on each of two CI Macs. Each run stops at 120 s on CI. As three runs side by side on one Mac they
  // took 55 to 74 s on a quick CI Mac and 108 to over 120 s on a slow one (main's run 49877573551, attempt 2: parity1
  // was stopped with three checks left), so with every new check one of them went over. "parity" runs all four one
  // after the other, locally.
  BOOL all = [only isEqualToString:@"parity"], first = all || [only isEqualToString:@"parity1"],
       second = all || [only isEqualToString:@"parity2"], third = all || [only isEqualToString:@"parity3"],
       fourth = all || [only isEqualToString:@"parity4"];
  if (first || second || third || fourth) {
    // First: the older page and menu checks, and Downloads (about 53 s on a quick CI Mac).
    void (^runFirst)(void (^)(void)) = ^(void (^then)(void)) {
      RunMenuBarCheck(NO);
      RunWindowDragCheck(window, ^{ RunGettingStartedCheck(window, ^{ RunBlankWindowCheck(window, ^{ RunFindReplaceCheck(window, ^{ RunNetworkInspectorCheck(window, ^{ RunMenuCommandsCheck(window, ^{ RunHistoryPageCheck(window, ^{ RunJumpSelectionCheck(window, ^{ RunMenuCmds2Check(window, ^{ RunAppearanceCheck(window, ^{ RunFloatAboveCheck(window, ^{ RunDownloadsParityChecks(window, then); }); }); }); }); }); }); }); }); }); }); });
    };
    // Second: three slow page checks, then History and the command bar (about 45 s).
    void (^runSecond)(void (^)(void)) = ^(void (^then)(void)) {
      RunEmojiCheck(window, ^{ RunPageFullscreenCheck(window, ^{ RunSidebarFocusCheck(window, ^{
        RunHistoryParityChecks(window, ^{ RunCommandBarParityChecks(window, then); }); }); }); });
    };
    // Third: menus, keys and right-click menus (app/parity_menus_selftests.mm), then split view (about 54 s).
    void (^runThird)(void (^)(void)) = ^(void (^then)(void)) {
      RunMenusParityChecks(window, ^{ RunSplitParityChecks(window, then); });
    };
    // Fourth: the tab and Space checks (app/tabs_parity_selftests.mm, about 50 s), then the end of a tab list drag.
    void (^runFourth)(void (^)(void)) =
        ^(void (^then)(void)) { RunTabsParityChecks(window, ^{ RunSidebarDragEndCheck(window, then); }); };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      if (all) return runFirst(^{ runSecond(^{ runThird(^{ runFourth(done); }); }); });
      if (first) return runFirst(done);
      if (second) return runSecond(done);
      if (third) return runThird(done);
      runFourth(done);
    });
    return YES;
  }
  if ([only isEqualToString:@"pagefullscreen"]) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      RunPageFullscreenCheck(window, done);
    });
    return YES;
  }
  if ([only isEqualToString:@"networkinspector"]) {
    [window openInNewTab:@"https://example.com/network-inspector"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      RunNetworkInspectorCheck(window, done);
    });
    return YES;
  }
  if ([only isEqualToString:@"findreplace"]) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      RunFindReplaceCheck(window, done);
    });
    return YES;
  }
  if ([only isEqualToString:@"blankwindow"]) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      RunBlankWindowCheck(window, done);
    });
    return YES;
  }
  if ([only isEqualToString:@"gettingstarted"]) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      RunGettingStartedCheck(window, done);
    });
    return YES;
  }
  if ([only isEqualToString:@"windowdrag"]) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      RunWindowDragCheck(window, done);
    });
    return YES;
  }
  if ([only isEqualToString:@"sidebarfocus"]) {
    [window openInNewTab:@"about:blank"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      RunSidebarFocusCheck(window, done);
    });
    return YES;
  }
  if ([only isEqualToString:@"viewappearance"]) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      RunAppearanceCheck(window, done);
    });
    return YES;
  }
  if ([only isEqualToString:@"menucmds2"]) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      RunMenuCmds2Check(window, done);
    });
    return YES;
  }
  if ([only isEqualToString:@"jump"]) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      RunJumpSelectionCheck(window, done);
    });
    return YES;
  }
  if ([only isEqualToString:@"emoji"]) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      RunEmojiCheck(window, done);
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
  if ([only isEqualToString:@"floatabove"]) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      RunFloatAboveCheck(window, done);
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
