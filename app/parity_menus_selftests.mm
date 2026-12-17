#import "app/parity_menus_selftests.h"

#include <cstdio>

#import "app/browser_client.h"
#import "app/chrome_page.h"
#import "app/main_window.h"
#import "app/plus_menu.h"
#import "app/arc_import.h"
#import "app/restore_data.h"
#import "app/sidebar_store.h"
#import "app/settings.h"
#import "app/shortcuts.h"
#import "app/arc_alert.h"
#import "app/arc_max.h"
#import "app/space_manager.h"

// Self-tests for the Arc parity of menus, shortcuts, context menus, Settings, Find and New Tab (checklist sections
// 14-19). One at a time: NOTARC_SELFTEST_ONLY=exitcmd (and the others below); NOTARC_SELFTEST_ONLY=parity runs them
// all after the other parity checks.

// Polls every 50 ms (the parity part has a hard 120 s cap on CI, so no check waits longer than it must).
static void MenusPoll(BOOL (^cond)(void), int ticks, void (^then)(void)) {
  if (cond() || ticks <= 0) return then();
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    MenusPoll(cond, ticks - 1, then);
  });
}
// Waits up to tries x 0.5 s for the tab's title to start with prefix.
static void MenusPollTitle(ArcItem* t, NSString* prefix, int tries, void (^got)(NSString*)) {
  MenusPoll(^{ return (BOOL)[(t.liveTitle ?: @"") hasPrefix:prefix]; }, tries * 10, ^{ got(t.liveTitle ?: @""); });
}
// Waits up to tries x 0.25 s for cond.
static void MenusWaitUntil(BOOL (^cond)(void), int tries, void (^then)(void)) { MenusPoll(cond, tries * 5, then); }

// NOTARC_SHOTS=<folder>: a check saves a picture of what it drew there (for the parity screenshots).
static void MenusShot(NSView* v, NSString* name) {
  const char* dir = getenv("NOTARC_SHOTS");
  if (!dir || !v) return;
  [v.window displayIfNeeded];
  NSBitmapImageRep* page = [v bitmapImageRepForCachingDisplayInRect:v.bounds];
  [v cacheDisplayInRect:v.bounds toBitmapImageRep:page];
  // The window's own background under it (a view's picture leaves it out).
  NSBitmapImageRep* rep = [page copy];
  [NSGraphicsContext saveGraphicsState];
  NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
  [v.effectiveAppearance performAsCurrentDrawingAppearance:^{
    [(v.window.backgroundColor ?: NSColor.windowBackgroundColor) setFill];
    NSRectFill(NSMakeRect(0, 0, rep.pixelsWide, rep.pixelsHigh));
  }];
  [page drawInRect:NSMakeRect(0, 0, rep.pixelsWide, rep.pixelsHigh) fromRect:NSZeroRect
         operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
  [NSGraphicsContext restoreGraphicsState];
  NSString* path = [[NSString stringWithUTF8String:dir] stringByAppendingPathComponent:[name stringByAppendingString:@".png"]];
  [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
}

// A key press as AppKit handles it: the first live menu item with these keys (depth first, top to bottom; hidden
// items only when their keys still work) gets it. Returns that item after sending its action to `w`, or nil.
static NSString* MenusKeys(NSMenuItem* it) {
  NSString* k = it.keyEquivalent;
  if (!k.length) return @"";
  NSEventModifierFlags m = it.keyEquivalentModifierMask;
  unichar c0 = [k characterAtIndex:0];
  if (c0 >= 'A' && c0 <= 'Z') m |= NSEventModifierFlagShift;
  NSMutableString* s = [NSMutableString string];
  if (m & NSEventModifierFlagControl) [s appendString:@"⌃"];
  if (m & NSEventModifierFlagOption) [s appendString:@"⌥"];
  if (m & NSEventModifierFlagShift) [s appendString:@"⇧"];
  if (m & NSEventModifierFlagCommand) [s appendString:@"⌘"];
  NSDictionary* names = @{ @(NSUpArrowFunctionKey) : @"↑", @(NSDownArrowFunctionKey) : @"↓",
                           @(NSLeftArrowFunctionKey) : @"←", @(NSRightArrowFunctionKey) : @"→", @(0x1B) : @"⎋",
                           @(0x09) : @"⇥", @(0x19) : @"⇥" };
  [s appendString:names[@(c0)] ?: k.uppercaseString];
  return s;
}
static NSMenuItem* MenusFirstWithKeys(NSMenu* menu, NSString* keys) {
  for (NSMenuItem* it in menu.itemArray) {
    if (it.isSeparatorItem) continue;
    BOOL live = !it.isHidden;
    if (@available(macOS 12.0, *)) live = live || it.allowsKeyEquivalentWhenHidden;
    if (live && it.keyEquivalent.length && [MenusKeys(it) isEqualToString:keys]) return it;
    if (it.submenu && ![it.title isEqualToString:@"Services"]) {
      NSMenuItem* got = MenusFirstWithKeys(it.submenu, keys);
      if (got) return got;
    }
  }
  return nil;
}
static NSMenuItem* Press(MainWindowController* w, NSString* keys) {
  NSMenuItem* it = MenusFirstWithKeys(NSApp.mainMenu, keys);
  if (it && it.action) [NSApp sendAction:it.action to:w from:it];
  return it;
}

static BOOL Enabled(id target, NSMenuItem* it) {
  return [target respondsToSelector:it.action] &&
         (![target respondsToSelector:@selector(validateMenuItem:)] || [target validateMenuItem:it]);
}

// SELFTEST-EXITCMD: View > Exit (Esc), as in Arc (exit:): Esc leaves the context the window is in, and only then; with
// nothing to leave the item is off, so Esc goes to the page as in any browser. item: the item is there with Arc's key
// (Esc, no modifier) on exit:; idle: with nothing to leave it's off; peek: with a Peek open it's on, and choosing it
// closes the Peek; peekOwn: the Peek's own window takes it too (a Peek is key while it's open); focus: in focus mode
// it's on and leaves focus mode; field: while the Command Bar's field is being typed in it's off (Esc closes the bar
// there); page: while a page is in its own full screen it's on and the page leaves full screen.
static void RunExitCommandCheck(MainWindowController* w, void (^done)(void)) {
  NSMenuItem* it = MenuItemAtPath(NSApp.mainMenu, @"View/Exit");
  BOOL item = it && [it.keyEquivalent isEqualToString:@"\e"] &&
              (it.keyEquivalentModifierMask & NSEventModifierFlagDeviceIndependentFlagsMask) == 0 &&
              it.action == NSSelectorFromString(@"exit:");
  if (!item) {
    std::printf("SELFTEST-EXITCMD item=0 idle=0 peek=0 peekOwn=0 focus=0 field=0 page=0\n");
    std::fflush(stdout);
    return done();
  }
  BrowserClient::SetTestResponse("https://exit.example/",
      "<html><head><title>ex</title><style>html,body{margin:0;height:100%}#b{position:fixed;left:0;top:0;width:200px;"
      "height:200px}#v{background:#123;width:320px;height:180px;margin-top:220px}</style></head><body>"
      "<button id=b onclick=\"document.getElementById('v').requestFullscreen()\">full</button><div id=v></div>"
      "<script>document.addEventListener('fullscreenchange',()=>{document.title='ex|'+(document.fullscreenElement?1:0);});"
      "addEventListener('load',()=>{document.title='ex|0';});</script></body></html>");
  [w openInNewTab:@"https://exit.example/page"];
  MenusPollTitle([w shownItem], @"ex|0", 16, ^(NSString*) {  // loaded: its button can be clicked
    ArcItem* t = [w shownItem];
    BOOL idle = !Enabled(w, it);
    // Peek
    [w openPeek:@"https://exit.example/peeked"];
    BOOL peekOn = [w isPeeking] && Enabled(w, it);
    id peekCtl = nil;
    for (NSWindow* x in NSApp.windows)
      if (x.parentWindow == w.window && [NSStringFromClass([x.delegate class]) isEqualToString:@"LittleWindowController"])
        peekCtl = x.delegate;
    BOOL peekOwn = peekCtl && Enabled(peekCtl, it);
    if (peekOn) [NSApp sendAction:it.action to:w from:it];
    MenusWaitUntil(^{ return (BOOL)![w isPeeking]; }, 12, ^{
      BOOL peek = peekOn && ![w isPeeking] && !Enabled(w, it);
      // Focus mode
      if (!w.focusMode) [w toggleFocusMode:nil];
      BOOL focusOn = w.focusMode && Enabled(w, it);
      if (focusOn) [NSApp sendAction:it.action to:w from:it];
      BOOL focus = focusOn && !w.focusMode;
      if (w.focusMode) [w toggleFocusMode:nil];
      // The Command Bar's field
      [w openLocation:nil];
      MenusWaitUntil(^{ return (BOOL)w.commandBarWindow.isVisible; }, 4, ^{
        BOOL barShown = w.commandBarWindow.isVisible;
        BOOL field = barShown && !Enabled(w, it);
        if (barShown) [w openLocation:nil];  // toggles it closed
        if (w.commandBarWindow.isVisible) [w.commandBarWindow orderOut:nil];
        // A page in its own full screen
        [w showItem:t];
        // A click on the page's button asks for full screen; again if the first one came before it could take it.
        __block int ticks = 0;
        MenusPoll(^{
          if ([t.liveTitle hasPrefix:@"ex|1"]) return YES;
          if (ticks % 20 == 0 && ticks < 80) [w clickPageForTest:t x:60 y:60];  // every second, four times at most
          ++ticks;
          return NO;
        }, 120, ^{
          BOOL pageOn = w.pageFullscreen && Enabled(w, it);
          if (pageOn) [NSApp sendAction:it.action to:w from:it];
          MenusPollTitle(t, @"ex|0", 12, ^(NSString* after) {
            BOOL page = pageOn && !w.pageFullscreen && [after hasPrefix:@"ex|0"];
            std::printf("SELFTEST-EXITCMD item=%d idle=%d peek=%d peekOwn=%d focus=%d field=%d page=%d\n", item, idle, peek,
                        peekOwn, focus, field, page);
            if (!peek || !page || !field)
              std::printf("SELFTEST-EXITCMD-DEBUG peekOn=%d barShown=%d pageOn=%d after=%s\n", peekOn, barShown, pageOn,
                          after.UTF8String);
            std::fflush(stdout);
            if (w.pageFullscreen) [w browser:0 pageFullscreen:NO];
            BrowserClient::SetTestResponse("https://exit.example/", "");
            done();
          });
        });
      });
    });
  });
}

// SELFTEST-RESTOREDATA: Help > Restore Data, as in Arc (presentRestoreDataFlow:): dated copies of the sidebar, a
// window that lists them, and the chosen one back at the next launch. item: the item is there and reaches a handler;
// backup: a copy is taken (and not again within the hour); list: the copies are listed newest first, with their Spaces
// and tabs, and a damaged one can't be restored; window: the item opens the window with every copy, Restore off until
// a good copy is picked; restore: Restore asks for a relaunch with the copy waiting; applied: at the next launch the
// copy is the sidebar and the one it replaced is kept as a copy.
static void RunRestoreDataCheck(MainWindowController* w, void (^done)(void)) {
  NSMenuItem* it = MenuItemAtPath(NSApp.mainMenu, @"Help/Restore Data");
  BOOL item = it && it.action && [NSApp targetForAction:it.action to:it.target from:it] != nil;
  NSString* store = w.storePath ?: SidebarStorePath(YES);
  [w saveSidebarNow];
  NSString* dir = store.stringByDeletingLastPathComponent;
  NSString* stem = store.lastPathComponent.stringByDeletingPathExtension;
  NSFileManager* fm = NSFileManager.defaultManager;
  NSData* storeBefore = [NSData dataWithContentsOfFile:store];
  NSUInteger spaces = w.spaces.count;
  NSString* made = SidebarBackupTake(store, 0);
  NSString* again = SidebarBackupTake(store, 3600);
  BOOL backup = made && [fm fileExistsAtPath:made] && !again && [made.lastPathComponent hasPrefix:[stem stringByAppendingString:@"."]];
  NSString* broken = [dir stringByAppendingPathComponent:[stem stringByAppendingString:@".2001-01-01-00-00-00-000.json"]];
  [@"{not json" writeToFile:broken atomically:YES encoding:NSUTF8StringEncoding error:nil];
  NSArray<NSDictionary*>* list = SidebarBackupList(store);
  BOOL listed = list.count >= 2 && [list.firstObject[@"path"] isEqual:made] && [list.firstObject[@"ok"] boolValue] &&
                [list.firstObject[@"spaces"] unsignedIntegerValue] == spaces && [list.lastObject[@"path"] isEqual:broken] &&
                ![list.lastObject[@"ok"] boolValue];
  NSInteger relaunches = w.relaunchRequestsForTest;
  if (item) [it.menu performActionForItemAtIndex:[it.menu indexOfItem:it]];
  RestoreDataWindowController* rd = [RestoreDataWindowController shared];
  BOOL shown = rd.window.isVisible && rd.rows.count == list.count;
  BOOL offAtFirst = !rd.restoreButton.enabled;
  [rd selectRow:(NSInteger)rd.rows.count - 1];
  BOOL offBroken = !rd.restoreButton.enabled;
  [rd selectRow:0];
  MenusShot(rd.window.contentView, @"restore-data");
  BOOL window = shown && offAtFirst && offBroken && rd.restoreButton.enabled;
  [rd restoreWithoutAsking];
  BOOL restore = w.relaunchRequestsForTest == relaunches + 1 && !rd.window.isVisible;
  // The next launch: the sidebar was changed meanwhile; the waiting copy goes into place, the change is kept.
  ArcSpace* other = [ArcSpace new];
  other.title = @"Changed since";
  other.spaceID = NSUUID.UUID.UUIDString;
  SidebarStoreSave(@[ other ], other.spaceID, store, nil);
  NSUInteger copiesBefore = SidebarBackupList(store).count;
  BOOL put = SidebarRestoreApplyPending(store);
  NSArray<ArcSpace*>* back = SidebarStoreLoad(store, nil, nil);
  BOOL keptChange = NO;
  for (NSDictionary* b in SidebarBackupList(store))
    if ([SidebarStoreLoad(b[@"path"], nil, nil).firstObject.title isEqual:@"Changed since"]) keptChange = YES;
  BOOL applied = put && back.count == spaces && SidebarBackupList(store).count == copiesBefore + 1 && keptChange &&
                 !SidebarRestoreApplyPending(store);
  std::printf("SELFTEST-RESTOREDATA item=%d backup=%d list=%d window=%d restore=%d applied=%d\n", item, backup, listed,
              window, restore, applied);
  if (!listed || !window || !applied)
    std::printf("SELFTEST-RESTOREDATA-DEBUG copies=%lu rows=%lu shown=%d offAtFirst=%d offBroken=%d put=%d back=%lu spaces=%lu kept=%d\n",
                (unsigned long)list.count, (unsigned long)rd.rows.count, shown, offAtFirst, offBroken, put,
                (unsigned long)back.count, (unsigned long)spaces, keptChange);
  std::fflush(stdout);
  [rd.window orderOut:nil];
  for (NSDictionary* b in SidebarBackupList(store)) [fm removeItemAtPath:b[@"path"] error:nil];
  if (storeBefore) [storeBefore writeToFile:store atomically:YES];
  done();
}

// SELFTEST-SPACEMANAGER: View > Spaces > Manage Spaces…, as in Arc (toggleSpaceManager:): every Space side by side
// over the window. item: the item is there and reaches a handler; shown: choosing it puts the manager over the window
// with one column per Space, in order, each with its Pinned and Today items; reorder: a Space's handle dropped one
// column on moves the Space there (the Space list follows); move: a tab dropped into another Space's Pinned moves it
// there (gone from the first, at the place it was dropped); same: a drop inside its own Space reorders it; choose: a
// click on a Space's name goes there and closes the manager; toggle: the item again (and Esc) closes it.
static void RunSpaceManagerCheck(MainWindowController* w, void (^done)(void)) {
  NSMenuItem* it = MenuItemAtPath(NSApp.mainMenu, @"View/Spaces/Manage Spaces…");
  if (!it) it = MenuItemAtPath(NSApp.mainMenu, @"Spaces/Manage Spaces…");
  BOOL item = it && it.action == NSSelectorFromString(@"toggleSpaceManager:") && Enabled(w, it);
  ArcSpace* start = [w currentSpace];
  NSArray<ArcSpace*>* before = [w.spaces copy];
  // Two Spaces with tabs, made for the test.
  ArcSpace* a = [w createSpaceNamed:@"Mgr A"];
  ArcSpace* b = [w createSpaceNamed:@"Mgr B"];
  ArcItem* t1 = [ArcItem new];
  t1.itemID = NSUUID.UUID.UUIDString;
  t1.title = @"One";
  t1.url = @"https://one.example/";
  t1.children = [NSMutableArray array];
  ArcItem* t2 = [ArcItem new];
  t2.itemID = NSUUID.UUID.UUIDString;
  t2.title = @"Two";
  t2.url = @"https://two.example/";
  t2.children = [NSMutableArray array];
  [a.pinned.children addObject:t1];
  [a.pinned.children addObject:t2];
  if (item) [NSApp sendAction:it.action to:w from:it];
  SpaceManagerView* m = w.spaceManager;
  NSUInteger ia = [w.spaces indexOfObject:a], ib = [w.spaces indexOfObject:b];
  BOOL shown = m && m.superview == w.window.contentView && m.columnCount == w.spaces.count &&
               [m.columnTitles[ia] isEqual:@"Mgr A"] && [m rowsOfColumn:ia pinned:YES].count == 2 &&
               [m rowsOfColumn:ib pinned:YES].count == 0;
  // Reorder: A one column on (to where B is).
  [m moveColumn:ia to:ib];
  BOOL reorder = [w.spaces indexOfObject:a] == ib && [w.spaces indexOfObject:b] == ia && [m.columnTitles[ib] isEqual:@"Mgr A"];
  ia = [w.spaces indexOfObject:a];
  ib = [w.spaces indexOfObject:b];
  // Move a tab into B's Pinned.
  MenusShot(w.window.contentView, @"space-manager");
  BOOL moved = [m dropItem:t2 onColumn:ib pinned:YES index:0];
  BOOL move = moved && ![a.pinned.children containsObject:t2] && b.pinned.children.firstObject == t2 &&
              [m rowsOfColumn:ib pinned:YES].count == 1;
  // Within B: a second tab, then drop the first under it.
  ArcItem* t3 = [ArcItem new];
  t3.itemID = NSUUID.UUID.UUIDString;
  t3.title = @"Three";
  t3.url = @"https://three.example/";
  t3.children = [NSMutableArray array];
  [b.pinned.children addObject:t3];
  [m reload];
  BOOL same = [m dropItem:t2 onColumn:ib pinned:YES index:2] && b.pinned.children.lastObject == t2 &&
              b.pinned.children.firstObject == t3;
  // Today: drop into B's Today.
  BOOL today = [m dropItem:t1 onColumn:ib pinned:NO index:0] && b.unpinned.children.firstObject == t1;
  [w switchToSpace:a];
  BOOL stillShown = w.spaceManager == m;
  [m chooseColumn:[w.spaces indexOfObject:b]];
  BOOL choose = m && [w currentSpace] == b && !w.spaceManager;
  if (item) [NSApp sendAction:it.action to:w from:it];
  BOOL reopened = w.spaceManager != nil;
  [w.spaceManager cancelOperation:nil];
  BOOL toggle = reopened && !w.spaceManager;
  if (item) [NSApp sendAction:it.action to:w from:it];
  if (item) [NSApp sendAction:it.action to:w from:it];
  toggle = toggle && !w.spaceManager;
  std::printf("SELFTEST-SPACEMANAGER item=%d shown=%d reorder=%d move=%d same=%d today=%d choose=%d toggle=%d\n", item,
              shown, reorder, move, same, today, choose, toggle);
  if (!shown || !choose)
    std::printf("SELFTEST-SPACEMANAGER-DEBUG m=%d cols=%lu spaces=%lu stillShown=%d\n", m != nil,
                (unsigned long)m.columnCount, (unsigned long)w.spaces.count, stillShown);
  std::fflush(stdout);
  [w.spaceManager dismiss];
  [w switchToSpace:start];
  [w deleteSpace:a];
  [w deleteSpace:b];
  (void)before;
  done();
}

// SELFTEST-NAVKEYS: Arc's page keys, pressed: Go Back (Cmd+[ and Cmd+Left), Go Forward (Cmd+] and Cmd+Right), Refresh
// the Page (Cmd+R), Force Refresh (Shift+Cmd+R) and Stop Loading (Cmd+.). back/forward: each key takes the tab back or
// forward a page; arrows: the hidden Cmd+Left/Right do the same; reload/force: the page loads again; stop: Cmd+. stops
// a page that's loading.
static void RunNavKeysCheck(MainWindowController* w, void (^done)(void)) {
  BrowserClient::SetTestResponse("https://nav.example/",
      "<html><head><title>nav</title></head><body>nav<script>var n=+(sessionStorage.n||0)+1;sessionStorage.n=n;"
      "document.title=location.pathname.slice(1)+'|'+n;</script></body></html>");
  [w openInNewTab:@"https://nav.example/a"];
  ArcItem* t = [w shownItem];
  MenusPollTitle(t, @"a|", 16, ^(NSString*) {
    [w navigateCurrentTab:@"https://nav.example/b"];
    MenusPollTitle(t, @"b|", 16, ^(NSString* b1) {
      NSMenuItem* k1 = Press(w, @"⌘[");
      MenusPollTitle(t, @"a|", 12, ^(NSString* a2) {
        NSMenuItem* k2 = Press(w, @"⌘]");
        MenusPollTitle(t, @"b|", 12, ^(NSString* b2) {
          BOOL back = k1 && [a2 hasPrefix:@"a|"] && k2 && [b2 hasPrefix:@"b|"];
          NSMenuItem* k3 = Press(w, @"⌘←");
          MenusPollTitle(t, @"a|", 12, ^(NSString* a3) {
            NSMenuItem* k4 = Press(w, @"⌘→");
            MenusPollTitle(t, @"b|", 12, ^(NSString* b3) {
              BOOL arrows = k3 && [a3 hasPrefix:@"a|"] && k4 && [b3 hasPrefix:@"b|"];
              int n0 = [[b3 componentsSeparatedByString:@"|"].lastObject intValue];
              NSString* want1 = [NSString stringWithFormat:@"b|%d", n0 + 1];
              NSMenuItem* k5 = Press(w, @"⌘R");
              MenusPollTitle(t, want1, 12, ^(NSString* r1) {
                BOOL reload = k5 && [r1 isEqualToString:want1];
                NSString* want2 = [NSString stringWithFormat:@"b|%d", n0 + 2];
                NSMenuItem* k6 = Press(w, @"⇧⌘R");
                MenusPollTitle(t, want2, 12, ^(NSString* r2) {
                  BOOL force = k6 && k6.action == NSSelectorFromString(@"hardReload:") && [r2 isEqualToString:want2];
                  NSMenuItem* k7 = MenusFirstWithKeys(NSApp.mainMenu, @"⌘.");
                  [w reloadPage:nil];
                  Press(w, @"⌘.");
                  MenusWaitUntil(^{ return (BOOL)![w isLoading]; }, 6, ^{
                    BOOL stop = k7 && k7.action == NSSelectorFromString(@"stopLoadingPage:") && ![w isLoading];
                    std::printf("SELFTEST-NAVKEYS back=%d arrows=%d reload=%d force=%d stop=%d\n", back, arrows, reload,
                                force, stop);
                    if (!back || !arrows || !reload || !force)
                      std::printf("SELFTEST-NAVKEYS-DEBUG b1=%s a2=%s b2=%s a3=%s b3=%s r1=%s r2=%s\n", b1.UTF8String,
                                  a2.UTF8String, b2.UTF8String, a3.UTF8String, b3.UTF8String, r1.UTF8String, r2.UTF8String);
                    std::fflush(stdout);
                    BrowserClient::SetTestResponse("https://nav.example/", "");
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
}

// SELFTEST-TABKEYS: Arc's hidden tab keys. switcherBack: Tab Switcher (backward) is there, hidden, with Ctrl+Shift+Tab
// as in Arc, and a quick press goes to the tab used longest ago (the switcher's last tile, as Arc's would); cycle:
// Cycle Tab Backward (Ctrl+Cmd+Left) and Forward (Ctrl+Cmd+Right) walk back and forth through the tabs visited, like
// Back and Forward for tabs; fresh: visiting a tab after going back drops the forward ones, as in a page's history.
static void RunTabKeysCheck(MainWindowController* w, void (^done)(void)) {
  NSMutableArray<ArcItem*>* made = [NSMutableArray array];
  for (NSString* u in @[ @"https://keys.example/1", @"https://keys.example/2", @"https://keys.example/3" ]) {
    [w openInNewTab:u];
    [made addObject:[w shownItem]];
  }
  ArcItem *a = made[0], *b = made[1], *c = made[2];
  // Visit order: a, b, c, then b again (so a is the one used longest ago of the three).
  for (ArcItem* t in w.currentSpace.allTabs)
    if (![made containsObject:t]) t.lastActiveAt = [NSDate dateWithTimeIntervalSinceNow:-86400 * 30];
  [w showItem:a];
  [w showItem:b];
  [w showItem:c];
  [w showItem:b];
  NSMenuItem* sb = MenusFirstWithKeys(NSApp.mainMenu, @"⌃⇧⇥");
  BOOL hiddenKeys = sb && sb.isHidden && [sb.title isEqualToString:@"Tab Switcher (backward)"];
  ArcItem* oldest = nil;
  for (ArcItem* t in w.currentSpace.allTabs)
    if (t != b && t.lastActiveAt && (!oldest || [t.lastActiveAt compare:oldest.lastActiveAt] == NSOrderedAscending)) oldest = t;
  Press(w, @"⌃⇧⇥");
  BOOL switcherBack = hiddenKeys && oldest && [w shownItem] == oldest;
  [w showItem:a];
  [w showItem:b];
  [w showItem:c];
  NSMenuItem* cb = Press(w, @"⌃⌘←");
  BOOL back1 = [w shownItem] == b;
  Press(w, @"⌃⌘←");
  BOOL back2 = [w shownItem] == a;
  NSMenuItem* cf = Press(w, @"⌃⌘→");
  BOOL fwd1 = [w shownItem] == b;
  BOOL cycle = cb && cb.isHidden && [cb.title isEqualToString:@"Cycle Tab Backward"] && cf && cf.isHidden &&
               [cf.title isEqualToString:@"Cycle Tab Forward"] && back1 && back2 && fwd1;
  // Back to a, then a fresh visit to c: nothing ahead any more.
  Press(w, @"⌃⌘←");
  [w showItem:c];
  Press(w, @"⌃⌘→");
  BOOL fresh = [w shownItem] == c;
  Press(w, @"⌃⌘←");
  fresh = fresh && [w shownItem] == a;
  // Duplicate and Rename Current Item: hidden as in Arc, right under New Folder…, so a key can be given to them.
  NSMenuItem* nf = MenuItemAtPath(NSApp.mainMenu, @"Tabs/New Folder…");
  NSMenu* tabsMenu = nf.menu;
  NSInteger at = nf ? [tabsMenu indexOfItem:nf] : -1;
  NSMenuItem* dup = at >= 0 && at + 2 < tabsMenu.numberOfItems ? [tabsMenu itemAtIndex:at + 1] : nil;
  NSMenuItem* ren = at >= 0 && at + 2 < tabsMenu.numberOfItems ? [tabsMenu itemAtIndex:at + 2] : nil;
  NSUInteger before = w.currentSpace.allTabs.count;
  [w showItem:c];
  if (dup.action) [NSApp sendAction:dup.action to:w from:dup];
  BOOL duplicate = [dup.title isEqualToString:@"Duplicate"] && dup.isHidden && w.currentSpace.allTabs.count == before + 1;
  BOOL rename = [ren.title isEqualToString:@"Rename Current Item"] && ren.isHidden && Enabled(w, ren);
  for (ArcItem* t in w.currentSpace.allTabs)
    if (![made containsObject:t] && [t.url isEqualToString:c.url]) [made addObject:t];
  std::printf("SELFTEST-TABKEYS switcherBack=%d cycle=%d fresh=%d duplicate=%d rename=%d\n", switcherBack, cycle, fresh,
              duplicate, rename);
  if (!switcherBack || !cycle)
    std::printf("SELFTEST-TABKEYS-DEBUG sb=%s cb=%s cf=%s back1=%d back2=%d fwd1=%d\n", sb.title.UTF8String,
                cb.title.UTF8String, cf.title.UTF8String, back1, back2, fwd1);
  std::fflush(stdout);
  [w archiveItems:made];
  done();
}

static NSMenuItem* MenusItemWithAction(NSMenu* menu, SEL action) {
  for (NSMenuItem* it in menu.itemArray) {
    if (it.action == action && !it.submenu) return it;
    NSMenuItem* got = it.submenu ? MenusItemWithAction(it.submenu, action) : nil;
    if (got) return got;
  }
  return nil;
}

// SELFTEST-KEYASSIGN: Arc's keyless commands in its Shortcuts list (Clear Cookies and Refresh, Reset all tabs in this
// Space, and the hidden Duplicate and Rename Current Item) take a key given in Settings > Shortcuts, and that key then
// does the command. listed: each is in the Shortcuts list (hidden ones too); duplicate: its new key copies the shown
// tab; rename: its new key starts renaming the shown tab in its row; reset: its new key puts a pinned tab that went
// elsewhere back on its pinned page; cookies: its new key clears this site's cookies (another site's stay) and reloads.
// Counts the cookies named `name` every 100 ms until there are none (or tries run out), then says how many are left.
static void MenusCookiesGone(MainWindowController* w, NSString* name, int tries, void (^then)(NSUInteger)) {
  [w selfTestCountCookiesNamed:name done:^(NSUInteger n) {
    if (n == 0 || tries <= 0) return then(n);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      MenusCookiesGone(w, name, tries - 1, then);
    });
  }];
}

static void RunKeyAssignCheck(MainWindowController* w, void (^done)(void)) {
  NSMenu* mm = NSApp.mainMenu;
  NSMenuItem* dup = MenusItemWithAction(mm, NSSelectorFromString(@"duplicateCurrentItem:"));
  NSMenuItem* ren = MenusItemWithAction(mm, NSSelectorFromString(@"renameCurrentItem:"));
  NSMenuItem* rst = MenusItemWithAction(mm, NSSelectorFromString(@"resetAllPinnedTabs:"));
  NSMenuItem* clr = MenusItemWithAction(mm, NSSelectorFromString(@"clearCookiesAndRefresh:"));
  NSArray<NSMenuItem*>* all = dup && ren && rst && clr ? @[ dup, ren, rst, clr ] : @[];
  BOOL listed = all.count == 4;
  for (NSMenuItem* it in all) listed = listed && MenuItemAtPath(mm, ShortcutPath(it)) == it && !it.keyEquivalent.length;
  if (!listed) {
    std::printf("SELFTEST-KEYASSIGN listed=0 saved=0 duplicate=0 rename=0 reset=0 cookies=0\n");
    std::fflush(stdout);
    return done();
  }
  NSEventModifierFlags m = NSEventModifierFlagControl | NSEventModifierFlagOption | NSEventModifierFlagCommand;
  NSArray<NSString*>* keys = @[ @"7", @"8", @"9", @"0" ];
  for (NSUInteger i = 0; i < all.count; ++i) SetShortcut(mm, ShortcutPath(all[i]), keys[i], m);
  // saved: a copy of the menu bar with these items keyless again, as a relaunch builds it, gets the keys back from
  // the saved settings (main.mm applies them the same way at launch).
  NSMenu* fresh = [mm copy];
  for (NSMenuItem* it in all) {
    NSMenuItem* again = MenuItemAtPath(fresh, ShortcutPath(it));
    again.keyEquivalent = @"";
    again.keyEquivalentModifierMask = 0;
  }
  ApplyShortcutOverrides(fresh);
  BOOL saved = YES;
  for (NSUInteger i = 0; i < all.count; ++i) {
    NSMenuItem* again = MenuItemAtPath(fresh, ShortcutPath(all[i]));
    saved = saved && again && [again.keyEquivalent isEqualToString:keys[i]] && (again.keyEquivalentModifierMask & m) == m;
  }
  // Pages served by the test itself: no network, so no waiting on one.
  BrowserClient::SetTestResponse("https://example.com/", "<html><head><title>ka-home</title></head><body>home</body></html>");
  BrowserClient::SetTestResponse("https://example.org/", "<html><head><title>ka-away</title></head><body>away</body></html>");
  [w openInNewTab:@"https://example.com/keyassign-home"];
  ArcItem* t = [w shownItem];
  MenusPollTitle(t, @"ka-home", 16, ^(NSString*) {
    NSUInteger before = w.currentSpace.allTabs.count;
    NSMenuItem* k1 = Press(w, @"⌃⌥⌘7");
    BOOL duplicate = k1 == dup && w.currentSpace.allTabs.count == before + 1;
    NSMutableArray* extra = [NSMutableArray array];
    for (ArcItem* x in w.currentSpace.allTabs)
      if (x != t && [x.url isEqualToString:t.url]) [extra addObject:x];
    [w showItem:t];
    // Rename: the key reaches it (renaming itself, in the row, is SELFTEST-TABRENAME's).
    NSMenuItem* k2 = MenusFirstWithKeys(NSApp.mainMenu, @"⌃⌥⌘8");
    NSResponder* fr = w.window.firstResponder;
    BOOL rename = k2 == ren && Enabled(w, ren);
    // Reset: pin it, go elsewhere, press.
    if (![w isPinnedItem:t]) [w togglePin:nil];
    [w navigateCurrentTab:@"https://example.org/keyassign-away"];
    MenusWaitUntil(^{ return (BOOL)([t.url hasPrefix:@"https://example.org/"] && ![w isLoading]); }, 40, ^{
      BOOL away = [t.url hasPrefix:@"https://example.org/"];
      NSMenuItem* k3 = Press(w, @"⌃⌥⌘9");
      MenusWaitUntil(^{ return (BOOL)([t.url hasPrefix:@"https://example.com/"] && ![w isLoading]); }, 40, ^{
      BOOL reset = away && k3 == rst && [t.url isEqualToString:t.pinnedURL] && [t.pinnedURL hasPrefix:@"https://example.com/"];
      [w showItem:t];
      [w selfTestSetCookie:@"https://example.com/" name:@"ka_site" done:^{
        [w selfTestSetCookie:@"https://example.org/" name:@"ka_other" done:^{
          NSMenuItem* k4 = Press(w, @"⌃⌥⌘0");
          MenusCookiesGone(w, @"ka_site", 40, ^(NSUInteger site) {
            {
              [w selfTestCountCookiesNamed:@"ka_other" done:^(NSUInteger other) {
                BOOL cookies = k4 == clr && site == 0 && other == 1;
                std::printf("SELFTEST-KEYASSIGN listed=%d saved=%d duplicate=%d rename=%d reset=%d cookies=%d\n", listed,
                            saved, duplicate, rename, reset, cookies);
                if (!saved || !duplicate || !rename || !reset || !cookies)
                  std::printf("SELFTEST-KEYASSIGN-DEBUG k1=%s k2=%s k3=%s k4=%s fr=%s away=%d url=%s pin=%s site=%lu other=%lu\n",
                              k1.title.UTF8String, k2.title.UTF8String, k3.title.UTF8String, k4.title.UTF8String,
                              NSStringFromClass(fr.class).UTF8String, away, t.url.UTF8String, t.pinnedURL.UTF8String,
                              (unsigned long)site, (unsigned long)other);
                std::fflush(stdout);
                for (NSMenuItem* it in all) SetShortcut(mm, ShortcutPath(it), nil, 0);
                if ([w isPinnedItem:t]) {
                  [w showItem:t];
                  [w togglePin:nil];
                }
                [extra addObject:t];
                [w archiveItems:extra];
                BrowserClient::SetTestResponse("https://example.com/", "");
                BrowserClient::SetTestResponse("https://example.org/", "");
                done();
              }];
            }
          });
        }];
      }];
      });
    });
  });
}

// The find bar's panel over w (Arc's floating bar at the page card's top right), its field and its "N of M" label.
static NSPanel* MenusFindBar(MainWindowController* w, NSSearchField** field, NSTextField** label) {
  for (NSWindow* c in w.window.childWindows) {
    if (![c isKindOfClass:NSPanel.class]) continue;
    NSSearchField* f = nil;
    NSTextField* l = nil;
    for (NSView* v in c.contentView.subviews) {
      if ([v isKindOfClass:NSSearchField.class]) f = (NSSearchField*)v;
      else if ([v isKindOfClass:NSTextField.class] && !((NSTextField*)v).editable) l = (NSTextField*)v;
    }
    if (f && [f.placeholderString isEqualToString:@"Find in page"]) {
      if (field) *field = f;
      if (label) *label = l;
      return (NSPanel*)c;
    }
  }
  return nil;
}

// Presses keys[i..] one at a time, each time waiting for the find label to change, and collects what it reads.
static void FindSteps(MainWindowController* w, NSTextField* label, NSArray<NSString*>* keys, NSUInteger i,
                      NSMutableArray<NSString*>* seen, void (^then)(void)) {
  if (i == keys.count) return then();
  NSString* before = label.stringValue ?: @"";
  Press(w, keys[i]);
  MenusWaitUntil(^{ return (BOOL)(![label.stringValue isEqualToString:before]); }, 30, ^{
    [seen addObject:label.stringValue ?: @"(nil)"];
    FindSteps(w, label, keys, i + 1, seen, then);
  });
}

// SELFTEST-FINDKEYS: find in page by Arc's keys. open: Cmd+F opens the bar; count: three matches read "1/3" (Arc's
// words, shots/arc/18/find-typed-*); next: Cmd+G steps to "2/3", "3/3", then wraps to "1/3"; previous: Shift+Cmd+G
// steps back to "3/3"; none: a word that isn't there reads "NOT FOUND"; escape: Esc in the field closes the bar; noCmdE: Use Selection
// to Find has no key, as in Arc (Cmd+E isn't Arc's).
static void RunFindKeysCheck(MainWindowController* w, void (^done)(void)) {
  BrowserClient::SetTestResponse("https://find.example/",
      "<html><head><title>find</title></head><body><p>apple pie</p><p>an apple</p><p>apple tree</p></body></html>");
  [w openInNewTab:@"https://find.example/page"];
  ArcItem* t = [w shownItem];
  MenusPollTitle(t, @"find", 16, ^(NSString*) {
  // The title comes in with the page's head, before its body is laid out: on main's run 49848569164 (Dec 16) the first
  // Cmd+G found nothing ("NOT FOUND", then "2/3"...). So find only once the page has finished loading.
  MenusWaitUntil(^{ return (BOOL)!t.loading; }, 40, ^{
    NSMenuItem* kf = Press(w, @"⌘F");
    NSSearchField* field = nil;
    NSTextField* label = nil;
    NSPanel* bar = MenusFindBar(w, &field, &label);
    BOOL open = kf && bar.isVisible && field && label;
    field.stringValue = @"apple";
    label.stringValue = @"";
    NSMutableArray<NSString*>* seen = [NSMutableArray array];
    FindSteps(w, label, @[ @"⌘G", @"⌘G", @"⌘G", @"⌘G", @"⇧⌘G" ], 0, seen, ^{
      NSArray* want = @[ @"1/3", @"2/3", @"3/3", @"1/3", @"3/3" ];
      NSString* lookFound = w.findBarLook;  // a match on screen: count and arrows
      BOOL count = seen.count > 0 && [seen[0] isEqual:want[0]];
      BOOL next = seen.count >= 4 && [[seen subarrayWithRange:NSMakeRange(1, 3)] isEqual:[want subarrayWithRange:NSMakeRange(1, 3)]];
      BOOL previous = seen.count >= 5 && [seen[4] isEqual:want[4]];
      field.stringValue = @"zebra";
      Press(w, @"⌘G");
      MenusWaitUntil(^{ return (BOOL)[label.stringValue isEqualToString:@"NOT FOUND"]; }, 30, ^{
        BOOL none = [label.stringValue isEqualToString:@"NOT FOUND"];
        // SELFTEST-FINDBARLOOK (section 18, Arc 1.177 shots/arc/18/find-*): a 300x32 bar with 8 pt corners, 10 pt below
        // the page card's top and 10 pt in from its right; #FAFBFF in light, #131C31 in dark; magnifier, field, "1/3",
        // up and down arrows, a thin line and an x. No match: the count and arrows give way to red "NOT FOUND" capitals.
        NSString* lookNone = w.findBarLook;
        NSDictionary* (^parse)(NSString*) = ^NSDictionary*(NSString* l) {
          NSMutableDictionary* d = [NSMutableDictionary dictionary];
          for (NSString* kv in [l componentsSeparatedByString:@" "]) {
            NSArray* p = [kv componentsSeparatedByString:@"="];
            if (p.count == 2) d[p[0]] = p[1];
          }
          return d;
        };
        NSDictionary* f = parse(lookFound), *n = parse(lookNone);
        BOOL size = [f[@"size"] isEqual:@"300x32"] && [f[@"radius"] isEqual:@"8"];
        BOOL place = [f[@"top"] isEqual:@"10"] && [f[@"right"] isEqual:@"10"];
        BOOL fill = [f[@"light"] isEqual:@"FAFBFF"] && [f[@"dark"] isEqual:@"131C31"];
        BOOL parts = [f[@"glass"] isEqual:@"1"] && [f[@"arrows"] isEqual:@"arrow.up,arrow.down"] &&
                     [f[@"line"] isEqual:@"1"] && [f[@"close"] isEqual:@"1"];
        BOOL notFound = [n[@"arrows"] isEqual:@"none"] && [n[@"countRed"] isEqual:@"1"] && [f[@"countRed"] isEqual:@"0"];
        std::printf("SELFTEST-FINDBARLOOK size=%d place=%d fill=%d parts=%d notFound=%d\n", size, place, fill, parts, notFound);
        if (!(size && place && fill && parts && notFound))
          std::printf("SELFTEST-FINDBARLOOK-DEBUG found=[%s] none=[%s]\n", lookFound.UTF8String, lookNone.UTF8String);
        NSTextView* editor = (NSTextView*)[bar fieldEditor:YES forObject:field];
        [(id<NSControlTextEditingDelegate>)w control:field textView:editor doCommandBySelector:@selector(cancelOperation:)];
        BOOL escape = !bar.isVisible && !MenusFindBar(w, nil, nil);
        NSMenuItem* use = MenusItemWithAction(NSApp.mainMenu, NSSelectorFromString(@"useSelectionToFind:"));
        BOOL noCmdE = use && use.keyEquivalent.length == 0 && !MenusFirstWithKeys(NSApp.mainMenu, @"⌘E");
        std::printf("SELFTEST-FINDKEYS open=%d count=%d next=%d previous=%d none=%d escape=%d noCmdE=%d\n", open, count,
                    next, previous, none, escape, noCmdE);
        if (!open || !count || !next || !previous || !none || !escape)
          std::printf("SELFTEST-FINDKEYS-DEBUG seen=%s label=%s\n", [seen componentsJoinedByString:@","].UTF8String,
                      label.stringValue.UTF8String);
        std::fflush(stdout);
        BrowserClient::SetTestResponse("https://find.example/", "");
        [w archiveItems:@[ t ]];
        done();
      });
    });
  });
  });
}

// SELFTEST-NEWTABKEYS: Arc's Cmd+T. bar: Cmd+T brings up the big command bar over the page that's showing (dimmed
// behind); noBlank: no tab is made while it's up, and the page stays the shown one; escape: Esc closes it and leaves no
// tab behind; opens: an address and Return make exactly one new tab, at the top of Today, showing that address.
static void RunNewTabKeysCheck(MainWindowController* w, void (^done)(void)) {
  BrowserClient::SetTestResponse("https://newtab.example/",
      "<html><head><title>newtab</title></head><body>new</body></html>");
  [w openInNewTab:@"https://newtab.example/before"];
  ArcItem* page = [w shownItem];
  MenusPollTitle(page, @"newtab", 16, ^(NSString*) {
    NSUInteger n0 = w.currentSpace.allTabs.count;
    NSMenuItem* kt = Press(w, @"⌘T");
    NSWindow* bar = w.commandBarWindow;
    NSString* geo = w.commandBarGeometry;
    BOOL barUp = kt && kt.action == @selector(newTab:) && bar.isVisible && [geo hasPrefix:@"compact=0 "] &&
                 [geo containsString:@" scrim=1"];
    BOOL noBlank = w.currentSpace.allTabs.count == n0 && [w shownItem] == page;
    [w commandBarHandleSelectorForTest:@selector(cancelOperation:)];
    BOOL escape = !bar.isVisible && w.currentSpace.allTabs.count == n0 && [w shownItem] == page;
    Press(w, @"⌘T");
    NSTextField* field = [w valueForKey:@"_commandField"];
    field.stringValue = @"https://newtab.example/after";
    [NSNotificationCenter.defaultCenter postNotificationName:NSControlTextDidChangeNotification object:field];
    [w commandBarHandleSelectorForTest:@selector(insertNewline:)];
    ArcItem* made = [w shownItem];
    MenusPollTitle(made, @"newtab", 16, ^(NSString*) {
      BOOL opens = made != page && w.currentSpace.allTabs.count == n0 + 1 &&
                   [made.url isEqualToString:@"https://newtab.example/after"] &&
                   w.currentSpace.unpinned.children.firstObject == made && !w.commandBarWindow.isVisible;
      std::printf("SELFTEST-NEWTABKEYS bar=%d noBlank=%d escape=%d opens=%d\n", barUp, noBlank, escape, opens);
      if (!barUp || !noBlank || !escape || !opens)
        std::printf("SELFTEST-NEWTABKEYS-DEBUG geo=%s n0=%lu n=%lu made=%s\n", geo.UTF8String, (unsigned long)n0,
                    (unsigned long)w.currentSpace.allTabs.count, made.url.UTF8String);
      std::fflush(stdout);
      BrowserClient::SetTestResponse("https://newtab.example/", "");
      NSMutableArray* gone = [NSMutableArray arrayWithObject:page];
      if (made != page) [gone addObject:made];
      [w archiveItems:gone];
      done();
    });
  });
}

// The window as it looks with its child panels (popovers, menus drawn as panels) over it, as one picture.
static void MenusShotWithPanels(NSWindow* win, NSString* name) {
  const char* dir = getenv("NOTARC_SHOTS");
  if (!dir || !win) return;
  NSView* v = win.contentView;
  [win displayIfNeeded];
  NSBitmapImageRep* page = [v bitmapImageRepForCachingDisplayInRect:v.bounds];
  [v cacheDisplayInRect:v.bounds toBitmapImageRep:page];
  NSImage* out = [NSImage imageWithSize:v.bounds.size flipped:NO drawingHandler:^BOOL(NSRect r) {
    [v.effectiveAppearance performAsCurrentDrawingAppearance:^{
      [(win.backgroundColor ?: NSColor.windowBackgroundColor) setFill];
      NSRectFill(r);
    }];
    [page drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    for (NSWindow* c in win.childWindows) {
      if (!c.isVisible) continue;
      NSView* cv = c.contentView;
      [c displayIfNeeded];
      NSBitmapImageRep* cr = [cv bitmapImageRepForCachingDisplayInRect:cv.bounds];
      [cv cacheDisplayInRect:cv.bounds toBitmapImageRep:cr];
      NSRect at = NSOffsetRect(c.frame, -win.frame.origin.x, -win.frame.origin.y);
      [cr drawInRect:at fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    }
    return YES;
  }];
  CGImageRef cg = [out CGImageForProposedRect:nil context:nil hints:nil];
  NSBitmapImageRep* rep = [[NSBitmapImageRep alloc] initWithCGImage:cg];
  NSString* path = [[NSString stringWithUTF8String:dir] stringByAppendingPathComponent:[name stringByAppendingString:@".png"]];
  [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
}

// SELFTEST-CTXPLUS: the sidebar's "+" menu, as Arc 1.177 draws it (shots/arc/3/bottom-plus-menu-*.png).
//   rows: New Space, New Folder | New Easel, New Note | New Split, New Tab, in that order with those two lines;
//   keys: Easel ^⇧E, Note ^⇧N, Split ^⇧=, Tab ⌘T, none on the others; icons: one on every row;
//   panel: a panel of its own over the sidebar (not a native menu), from 10 pt in to 9 pt short of the page card (210 pt
//   in Arc's shot), its body 290 pt tall, with a tail under it pointing at the
//   + button; rows 40 pt; colors: Arc's white (#FDFDFF) light, its navy (#040627) dark, the selected row and lines in
//   Arc's lilac (#D2D5FF / #2E3391); selected: New Tab is selected as it opens; cross: the + turns into an x while open;
//   arrows: Up moves the selection to New Split; enter: Down then Return runs New Tab (the command bar), and the menu
//   goes; escape: Esc closes it and the + is back; option: holding Option turns New Folder into New Live Folder.
// "panel=#RRGGBB selected=#RRGGBB line=#RRGGBB" against Arc's, each channel within 4.
static BOOL MenusColorsNear(NSString* got, NSString* want) {
  NSArray* g = [got componentsSeparatedByString:@" "];
  NSArray* w = [want componentsSeparatedByString:@" "];
  if (g.count != w.count) return NO;
  for (NSUInteger i = 0; i < g.count; ++i) {
    NSString* a = [[g[i] componentsSeparatedByString:@"#"] lastObject];
    NSString* b = [[w[i] componentsSeparatedByString:@"#"] lastObject];
    if (a.length != 6 || b.length != 6) return NO;
    for (NSUInteger c = 0; c < 6; c += 2) {
      unsigned x = 0, y = 0;
      [[NSScanner scannerWithString:[a substringWithRange:NSMakeRange(c, 2)]] scanHexInt:&x];
      [[NSScanner scannerWithString:[b substringWithRange:NSMakeRange(c, 2)]] scanHexInt:&y];
      if (abs((int)x - (int)y) > 4) return NO;
    }
  }
  return YES;
}

static void RunPlusMenuCheck(MainWindowController* w, void (^done)(void)) {
  NSArray<NSString*>* rows = [w plusMenuRowsForTest];
  BOOL rowsOK = [[rows valueForKey:@"description"] isEqual:@[
    @"New Space||1", @"New Folder||1", @"-", @"New Easel|⌃⇧E|1", @"New Note|⌃⇧N|1", @"-", @"New Split|⌃⇧=|1",
    @"New Tab|⌘T|1"
  ]];
  NSArray* titles = @[], *keys = @[];
  BOOL icons = YES;
  for (NSString* r in rows) {
    if ([r isEqual:@"-"]) continue;
    NSArray* f = [r componentsSeparatedByString:@"|"];
    titles = [titles arrayByAddingObject:f[0]];
    keys = [keys arrayByAddingObject:f[1]];
    icons = icons && [f[2] isEqual:@"1"];
  }
  BOOL order = [titles isEqual:@[ @"New Space", @"New Folder", @"New Easel", @"New Note", @"New Split", @"New Tab" ]];
  BOOL keysOK = [keys isEqual:@[ @"", @"", @"⌃⇧E", @"⌃⇧N", @"⌃⇧=", @"⌘T" ]];
  NSButton* plus = [w plusButtonForTest];
  NSRect pb = [plus convertRect:plus.bounds toView:nil];  // before it turns into an x
  ArcSpace* space = w.currentSpace;
  NSString* scheme = space.colorScheme;
  [w setColorScheme:@"light" forSpace:space];
  [w showPlusMenuFrom:plus];
  NSWindow* panel = [w plusMenuPanel];
  NSRect pf = NSOffsetRect(panel.frame, -w.window.frame.origin.x, -w.window.frame.origin.y);
  CGFloat tailX = [w plusMenuTailXForTest];  // in window coordinates
  BOOL shown = panel.isVisible && panel.parentWindow == w.window && ![panel isKindOfClass:NSClassFromString(@"NSPopoverWindow")];
  BOOL size = NSMinX(pf) == 10 && fabs(NSWidth(pf) - (w.sidebarWidth - 19)) <= 1 &&
              fabs([w plusMenuBodyHeightForTest] - 290) <= 1;
  BOOL place = NSMinY(pf) > NSMaxY(pb) && NSMinY(pf) - NSMaxY(pb) < 6 && fabs(tailX - NSMidX(pb)) <= 2;
  BOOL rowHeight = [w plusMenuRowHeightForTest] == 40;
  NSString* sel = [w plusMenuSelectedTitle];
  BOOL selected = [sel isEqual:@"New Tab"];
  BOOL cross = fabs(fabs(plus.frameCenterRotation) - 45) < 0.5;
  NSString* lightColors = [w plusMenuColorsForTest];  // "panel=#RRGGBB selected=#RRGGBB line=#RRGGBB"
  MenusShotWithPanels(w.window, @"plus-menu-light");
  [w plusMenuKeyForTest:NSUpArrowFunctionKey];
  BOOL arrows = [[w plusMenuSelectedTitle] isEqual:@"New Split"];
  [w plusMenuOptionForTest:YES];
  BOOL option = [[w plusMenuRowTitleAt:1] isEqual:@"New Live Folder"];
  [w plusMenuOptionForTest:NO];
  option = option && [[w plusMenuRowTitleAt:1] isEqual:@"New Folder"];
  [w plusMenuKeyForTest:NSDownArrowFunctionKey];
  [w plusMenuKeyForTest:'\r'];
  BOOL enter = w.commandBarWindow.isVisible && !panel.isVisible;
  [w commandBarHandleSelectorForTest:@selector(cancelOperation:)];
  BOOL plusBack = fabs(plus.frameCenterRotation) < 0.5;
  // Dark: Arc's navy panel.
  [w setColorScheme:@"dark" forSpace:space];
  [w showPlusMenuFrom:plus];
  NSString* darkColors = [w plusMenuColorsForTest];
  MenusShotWithPanels(w.window, @"plus-menu-dark");
  [w plusMenuKeyForTest:27];
  BOOL escape = ![w plusMenuPanel].isVisible && fabs(plus.frameCenterRotation) < 0.5;
  [w setColorScheme:scheme forSpace:space];
  BOOL colors = MenusColorsNear(lightColors, @"panel=#FDFDFF selected=#D2D5FF line=#D2D5FF") &&
                MenusColorsNear(darkColors, @"panel=#040627 selected=#2E3391 line=#2E3391");
  std::printf("SELFTEST-CTXPLUS rows=%d order=%d keys=%d icons=%d panel=%d size=%d place=%d rowHeight=%d colors=%d "
              "selected=%d cross=%d arrows=%d option=%d enter=%d escape=%d\n", rowsOK, order, keysOK, icons, shown, size,
              place, rowHeight, colors, selected, cross && plusBack, arrows, option, enter, escape);
  if (!rowsOK || !shown || !size || !place || !colors || !selected)
    std::printf("SELFTEST-CTXPLUS-DEBUG rows=%s frame=%s plus=%s sidebar=%.1f tail=%.1f body=%.1f sel=%s light=%s dark=%s\n",
                [rows componentsJoinedByString:@","].UTF8String, NSStringFromRect(pf).UTF8String,
                NSStringFromRect(pb).UTF8String, w.sidebarWidth, tailX, [w plusMenuBodyHeightForTest], sel.UTF8String,
                lightColors.UTF8String, darkColors.UTF8String);
  std::fflush(stdout);
  done();
}

// One menu as a list: "-" per line, else the title, " key" when it shows a key, " >" with a submenu, " (grey)" when off.
// Option alternates are left out (they only show while Option is held), and so is anything hidden.
static NSArray<NSString*>* MenusDescribe(NSMenu* m) {
  NSMutableArray* out = [NSMutableArray array];
  for (NSMenuItem* it in m.itemArray) {
    if (it.isAlternate || it.isHidden) continue;
    if (it.isSeparatorItem) {
      [out addObject:@"-"];
      continue;
    }
    NSMutableString* s = [it.title mutableCopy];
    if (it.keyEquivalent.length) {
      NSEventModifierFlags f = it.keyEquivalentModifierMask;
      [s appendFormat:@" %@%@%@%@%@", f & NSEventModifierFlagControl ? @"⌃" : @"", f & NSEventModifierFlagOption ? @"⌥" : @"",
                      f & NSEventModifierFlagShift ? @"⇧" : @"", f & NSEventModifierFlagCommand ? @"⌘" : @"",
                      it.keyEquivalent.uppercaseString];
    }
    if (it.submenu) [s appendString:@" >"];
    if (!it.isEnabled) [s appendString:@" (grey)"];
    [out addObject:s];
  }
  return out;
}
static NSMenuItem* MenusFind(NSMenu* m, NSString* title) {
  for (NSMenuItem* it in m.itemArray)
    if (!it.isAlternate && [it.title isEqualToString:title]) return it;
  return nil;
}
static void MenusRun(NSMenuItem* it) {
  if (it.action) [NSApp sendAction:it.action to:it.target from:it];
}

// SELFTEST-CTXSIDEBAR: the sidebar's right-click menus, as Arc 1.177 has them (shots/arc/16/ctx-tab-today-*,
// ctx-tab-pinned-*, ctx-folder-*, ctx-multi-select-*): their rows, groups, words and keys, and no icons.
//   today: the open Today tab; pinned: a pinned tab that isn't open; folder: a folder; multi: two Today tabs selected,
//   with a tab below them, and multiBottom: the last two (nothing below, so Archive Tabs Below is grey);
//   noIcons: no row carries an icon; option: NotArc's extras (Copy Link as Markdown...) show only with Option;
//   icon: Change Icon gives the tab an emoji that is drawn in its row and kept on save; removePin: Remove Pin moves the
//   tab to Today; toSpace: Turn "<folder>" into Space makes a Space of that name holding the folder's tabs, pinned;
//   split: Open in Split View on two tabs puts them in one split; archive: Archive Tabs archives both; delete: Delete
//   removes a folder and its tabs.
static void RunSidebarMenusCheck(MainWindowController* w, void (^done)(void)) {
  BrowserClient::SetTestResponse("https://ctx.example/", "<html><head><title>Ctx</title></head><body>ctx</body></html>");
  ArcSpace* sp = w.currentSpace;
  for (NSString* p in @[ @"d", @"c", @"b", @"a" ]) [w openInNewTab:[@"https://ctx.example/" stringByAppendingString:p]];
  NSArray<ArcItem*>* today = [sp.unpinned.children copy];
  ArcItem* a = today[0], *b = today[1], *c = today[2], *d = today[3];
  [w showItem:a];
  NSArray* todayRows = MenusDescribe([w sidebarMenuForItem:a]);
  BOOL todayOK = [todayRows isEqual:@[
    @"Copy Link ⇧⌘C", @"Share >", @"-", @"Change Icon…", @"Rename…", @"Mute (grey)", @"-", @"Add Split View",
    @"Duplicate", @"Move to >", @"-", @"Archive Tab", @"Archive Tabs Below"
  ]];
  // A pinned tab that isn't the open one.
  [w moveItem:d toParent:sp.pinned index:0];
  d.pinnedURL = d.url;
  NSArray* pinnedRows = MenusDescribe([w sidebarMenuForItem:d]);
  BOOL pinnedOK = [pinnedRows isEqual:@[
    @"Copy Link", @"Share >", @"-", @"Change Icon…", @"Rename…", @"Mute (grey)", @"Edit Pinned Page >", @"-",
    @"Open in Split View", @"Duplicate", @"Move to >", @"-", @"Remove Pin"
  ]];
  // A folder.
  ArcItem* folder = [w newFolderWithItems:@[ c ]];
  [w renameItem:folder to:@"Test folder"];
  NSArray* folderRows = MenusDescribe([w sidebarMenuForItem:folder]);
  BOOL folderOK = [folderRows isEqual:@[
    @"Share Folder…", @"-", @"New Nested Folder…", @"Turn “Test folder” into Space", @"-", @"Change Icon…", @"Rename…",
    @"-", @"Duplicate", @"Move to >", @"-", @"Delete"
  ]];
  // Two Today tabs selected: a and b, with the folder below them; then b and the folder's... the last two Today rows.
  NSArray* multiRows = MenusDescribe([w sidebarMenuForItems:@[ a, b ]]);
  NSArray* multiWant = @[
    @"Copy Links", @"Share 2 Items…", @"-", @"Change Icon… (grey)", @"Mute (grey)", @"-", @"Open in Split View",
    @"Duplicate", @"Move to >", @"New Folder with 2 Items", @"-", @"Archive Tabs", @"Archive Tabs Below"
  ];
  BOOL multiOK = [multiRows isEqual:multiWant];
  NSArray* lastTwo = [sp.unpinned.children subarrayWithRange:NSMakeRange(sp.unpinned.children.count - 2, 2)];
  NSMutableArray* bottomWant = [multiWant mutableCopy];
  bottomWant[bottomWant.count - 1] = @"Archive Tabs Below (grey)";
  NSArray* bottomRows = MenusDescribe([w sidebarMenuForItems:lastTwo]);
  BOOL bottomOK = [bottomRows isEqual:bottomWant];
  __block BOOL noIcons = YES;
  for (NSMenu* m in @[ [w sidebarMenuForItem:a], [w sidebarMenuForItem:d], [w sidebarMenuForItem:folder],
                       [w sidebarMenuForItems:@[ a, b ]] ])
    for (NSMenuItem* it in m.itemArray)
      if (it.image && !it.isAlternate) noIcons = NO;
  NSMenu* am = [w sidebarMenuForItem:a];
  NSInteger copyAt = [am indexOfItem:MenusFind(am, @"Copy Link")];
  NSMenuItem* alt = copyAt >= 0 && copyAt + 1 < am.numberOfItems ? [am itemAtIndex:copyAt + 1] : nil;
  BOOL option = alt.isAlternate && [alt.title isEqualToString:@"Copy Link as Markdown"] &&
                (alt.keyEquivalentModifierMask & NSEventModifierFlagOption);
  // Change Icon: an emoji on the tab, drawn in its row and kept on save.
  [w setIcon:@"🚀" forItem:b];
  NSString* store = [NSTemporaryDirectory() stringByAppendingPathComponent:@"ctx-sidebar.json"];
  SidebarStoreSave(@[ sp ], sp.spaceID, store, nil);
  __block BOOL kept = NO;
  void (^find)(ArcItem*) = nil;
  __block __weak void (^weakFind)(ArcItem*) = nil;
  find = ^(ArcItem* it) {
    if ([it.itemID isEqual:b.itemID] && [it.iconEmoji isEqual:@"🚀"]) kept = YES;
    for (ArcItem* ch in it.children) weakFind(ch);
  };
  weakFind = find;
  ArcSpace* back = SidebarStoreLoad(store, nil, nil).firstObject;
  find(back.unpinned);
  BOOL drawn = [[w sidebarRowFactsForItem:b][@"emoji"] isEqual:@"🚀"];
  BOOL icon = [b.iconEmoji isEqual:@"🚀"] && kept && drawn;
  // Remove Pin.
  MenusRun(MenusFind([w sidebarMenuForItem:d], @"Remove Pin"));
  BOOL removePin = [sp.unpinned.children containsObject:d] && ![sp.pinned.children containsObject:d];
  // Open in Split View on two tabs.
  MenusRun(MenusFind([w sidebarMenuForItems:@[ a, b ]], @"Open in Split View"));
  ArcItem* group = [w parentOfItemForTest:a];
  BOOL split = group.isSplit && [group.children containsObject:a] && [group.children containsObject:b];
  // Turn the folder into a Space.
  NSUInteger spacesBefore = w.spaces.count;
  MenusRun(MenusFind([w sidebarMenuForItem:folder], @"Turn “Test folder” into Space"));
  ArcSpace* made = nil;
  for (ArcSpace* s in w.spaces)
    if ([s.title isEqual:@"Test folder"]) made = s;
  BOOL toSpace = w.spaces.count == spacesBefore + 1 && [made.pinned.children containsObject:c] &&
                 ![sp.unpinned.children containsObject:folder] && ![sp.pinned.children containsObject:folder];
  [w switchToSpace:sp];
  // Archive Tabs on d and the split's... d alone has a partner: open e, archive both.
  [w openInNewTab:@"https://ctx.example/e"];
  ArcItem* e = sp.unpinned.children.firstObject;
  MenusRun(MenusFind([w sidebarMenuForItems:@[ e, d ]], @"Archive Tabs"));
  BOOL archive = ![sp.unpinned.children containsObject:e] && ![sp.unpinned.children containsObject:d];
  // Delete a folder.
  [w openInNewTab:@"https://ctx.example/f"];
  ArcItem* f = sp.unpinned.children.firstObject;
  ArcItem* doomed = [w newFolderWithItems:@[ f ]];
  MenusRun(MenusFind([w sidebarMenuForItem:doomed], @"Delete"));
  BOOL del = ![sp.unpinned.children containsObject:doomed] && ![sp.pinned.children containsObject:doomed];
  std::printf("SELFTEST-CTXSIDEBAR today=%d pinned=%d folder=%d multi=%d multiBottom=%d noIcons=%d option=%d icon=%d "
              "removePin=%d split=%d toSpace=%d archive=%d delete=%d\n", todayOK, pinnedOK, folderOK, multiOK, bottomOK,
              noIcons, option, icon, removePin, split, toSpace, archive, del);
  if (!todayOK || !pinnedOK || !folderOK || !multiOK || !bottomOK || !icon)
    std::printf("SELFTEST-CTXSIDEBAR-DEBUG today=[%s] pinned=[%s] folder=[%s] multi=[%s] bottom=[%s] icon=%d/%d/%d\n",
                [todayRows componentsJoinedByString:@","].UTF8String, [pinnedRows componentsJoinedByString:@","].UTF8String,
                [folderRows componentsJoinedByString:@","].UTF8String, [multiRows componentsJoinedByString:@","].UTF8String,
                [bottomRows componentsJoinedByString:@","].UTF8String, [b.iconEmoji isEqual:@"🚀"], kept, drawn);
  std::fflush(stdout);
  BrowserClient::SetTestResponse("https://ctx.example/", "");
  done();
}

// SELFTEST-CTXFAVSPLIT: the Favorite tile's and the split row's right-click menus, as Arc 1.177 has them
// (shots/arc/16/ctx-favorite-*, ctx-split-row-*): their rows, groups, words and keys, no icons, and what they do.
//   fav: the open Favorite's rows; favMove: its Move to ▸ offers Pinned; favClose: Close Tab closes the page and keeps
//   the Favorite; favRemove: Remove Favorite puts it back in Today; split: a Today split's rows, a grey "Tab Options"
//   then one row per pane, each with its own menu; pane: a pane's menu (Copy Link, Separate Page from Split View, Close
//   this Split Pane); noIcons: no row carries an icon; convert: Convert to Vertical Split View stacks it (the row then
//   offers Horizontal); separate: Separate All Tabs leaves the two tabs in Today; archive: Archive Item archives both.
static void RunFavSplitMenusCheck(MainWindowController* w, void (^done)(void)) {
  BrowserClient::SetTestResponse("https://ctxf.example/", "<html><head><title>CtxF</title></head><body>f</body></html>");
  ArcSpace* sp = w.currentSpace;
  for (NSString* p in @[ @"d", @"c", @"b", @"a" ]) [w openInNewTab:[@"https://ctxf.example/" stringByAppendingString:p]];
  NSArray<ArcItem*>* today = [sp.unpinned.children copy];
  ArcItem* a = today[0], *b = today[1], *c = today[2], *d = today[3];
  // The open Favorite.
  [w moveItemToFavorites:a];
  [w showItem:a];
  NSMenu* fm = [w sidebarMenuForItem:a];
  NSArray* favRows = MenusDescribe(fm);
  BOOL fav = [favRows isEqual:@[
    @"Copy Link ⇧⌘C", @"Share >", @"-", @"Change Icon…", @"Rename…", @"Mute (grey)", @"Edit Pinned Page >", @"-",
    @"Add Split View", @"Duplicate", @"Move to >", @"-", @"Close Tab ⌘W", @"Remove Favorite"
  ]];
  BOOL favMove = [MenusFind(fm, @"Move to").submenu itemWithTitle:@"Pinned"] != nil;
  __block BOOL noIcons = YES;
  void (^bare)(NSMenu*) = ^(NSMenu* m) {
    for (NSMenuItem* it in m.itemArray)
      if (it.image && !it.isAlternate) noIcons = NO;
  };
  bare(fm);
  MenusRun(MenusFind(fm, @"Close Tab"));
  BOOL favClose = [sp.favorites.children containsObject:a] && w.shownItem != a;
  MenusRun(MenusFind([w sidebarMenuForItem:a], @"Remove Favorite"));
  BOOL favRemove = ![sp.favorites.children containsObject:a] && [sp.unpinned.children containsObject:a];
  // A Today split of b and c, with d below it.
  MenusRun(MenusFind([w sidebarMenuForItems:@[ b, c ]], @"Open in Split View"));
  ArcItem* split = [w parentOfItemForTest:b];
  BOOL two = split.isSplit && split.children.count == 2;
  NSMenu* sm = two ? [w sidebarMenuForItem:split] : nil;
  NSArray* splitRows = MenusDescribe(sm);
  NSString* moveRow = w.spaces.count > 1 ? @"Move to >" : @"Move to > (grey)";
  BOOL splitOK = two && [splitRows isEqual:@[
    @"Share Split View…", @"-", @"Separate All Tabs", @"Add Tab…", @"Convert to Vertical Split View", @"-",
    @"Tab Options (grey)", [split.children[0].displayTitle stringByAppendingString:@" >"],
    [split.children[1].displayTitle stringByAppendingString:@" >"], @"-", @"Change Icon…", @"Rename…", @"-",
    @"Duplicate", moveRow, @"-", @"Archive Item", @"Archive Tabs Below"
  ]];
  NSMenu* pm = two ? [sm itemAtIndex:7].submenu : nil;
  BOOL pane = [MenusDescribe(pm) isEqual:@[ @"Copy Link", @"Separate Page from Split View", @"Close this Split Pane" ]];
  if (sm) bare(sm);
  if (pm) bare(pm);
  MenusRun(MenusFind(sm, @"Convert to Vertical Split View"));
  BOOL convert = split.splitHorizontal && MenusFind([w sidebarMenuForItem:split], @"Convert to Horizontal Split View") != nil;
  MenusRun(MenusFind([w sidebarMenuForItem:split], @"Separate All Tabs"));
  BOOL separate = ![w parentOfItemForTest:b].isSplit && [sp.unpinned.children containsObject:b] &&
                  [sp.unpinned.children containsObject:c] && ![sp.unpinned.children containsObject:split];
  MenusRun(MenusFind([w sidebarMenuForItems:@[ b, c ]], @"Open in Split View"));
  ArcItem* again = [w parentOfItemForTest:b];
  MenusRun(MenusFind([w sidebarMenuForItem:again], @"Archive Item"));
  BOOL archive = again.isSplit && ![sp.unpinned.children containsObject:again] && ![sp.unpinned.children containsObject:b] &&
                 ![sp.unpinned.children containsObject:c];
  MenusRun(MenusFind([w sidebarMenuForItems:@[ a, d ]], @"Archive Tabs"));
  std::printf("SELFTEST-CTXFAVSPLIT fav=%d favMove=%d favClose=%d favRemove=%d split=%d pane=%d noIcons=%d convert=%d "
              "separate=%d archive=%d\n", fav, favMove, favClose, favRemove, splitOK, pane, noIcons, convert, separate,
              archive);
  if (!fav || !splitOK || !pane)
    std::printf("SELFTEST-CTXFAVSPLIT-DEBUG fav=[%s] split=[%s] pane=[%s]\n", [favRows componentsJoinedByString:@","].UTF8String,
                [splitRows componentsJoinedByString:@","].UTF8String, [MenusDescribe(pm) componentsJoinedByString:@","].UTF8String);
  std::fflush(stdout);
  BrowserClient::SetTestResponse("https://ctxf.example/", "");
  done();
}

// SELFTEST-CTXPAGE: the right-click menus on a page, as Arc 1.177 has them (shots/arc/16/ctx-page-*, ctx-link-*,
// ctx-image-*, ctx-text-*), in place of Chromium's.
//   page, link, linkPlain, image, text, speech, long, field: the rows for each kind of right-click (built from what
//   Chromium reports, with Google as the engine); real*: a real right-click on a test page's blank space, link, image
//   and selected text gets that menu; copyAddress: Copy Link Address copies the link; saveAs: Save Link As… asks where;
//   capture: Capture Image… captures just the image; lookUp: Look Up gets the text; speak: Start Speaking reads the
//   text (never aloud in tests); source: View Page Source opens the source.
static NSArray<NSString*>* PageMenuRows(BrowserClient::PageMenuContext c) {
  NSMutableArray* out = [NSMutableArray array];
  for (auto& s : BrowserClient::DescribePageMenu(BrowserClient::ArcPageMenu(c))) [out addObject:@(s.c_str())];
  return out;
}
static NSArray<NSString*>* LastPageMenu() {
  NSMutableArray* out = [NSMutableArray array];
  for (auto& s : BrowserClient::LastContextMenuForTest()) [out addObject:@(s.c_str())];
  return out;
}
static void RunPageMenusCheck(MainWindowController* w, void (^done)(void)) {
  BrowserClient::PageMenuContext page;
  page.canGoBack = true;
  NSArray* pageRows = PageMenuRows(page);
  BOOL pageOK = [pageRows isEqual:@[
    @"Back", @"Forward (grey)", @"Reload", @"-", @"Save As…", @"Print…", @"Cast… (grey)", @"Translate to English", @"-",
    @"View Page Source", @"Inspect"
  ]];
  BrowserClient::PageMenuContext link;
  link.link = link.selection = true;
  link.selectionText = "Example link";
  NSArray* linkRows = PageMenuRows(link);
  BOOL linkOK = [linkRows isEqual:@[
    @"Open Link in New Tab", @"Open Link in New Window", @"Open Link in Split View", @"Open Link in Little Arc",
    @"Open Link in Incognito Window", @"-", @"Save Link As…", @"Copy Link Address", @"-", @"Copy",
    @"Search Google for “Example link”", @"Print…", @"-", @"Inspect", @"-", @"Speech >"
  ]];
  BrowserClient::PageMenuContext plain;
  plain.link = true;
  NSArray* plainRows = PageMenuRows(plain);
  BOOL linkPlain = [plainRows isEqual:@[
    @"Open Link in New Tab", @"Open Link in New Window", @"Open Link in Split View", @"Open Link in Little Arc",
    @"Open Link in Incognito Window", @"-", @"Save Link As…", @"Copy Link Address", @"-", @"Inspect"
  ]];
  BrowserClient::PageMenuContext image;
  image.image = true;
  NSArray* imageRows = PageMenuRows(image);
  BOOL imageOK = [imageRows isEqual:@[
    @"Open Image in New Tab", @"Save Image As…", @"Capture Image…", @"Copy Image", @"Copy Image Address",
    @"Search Google for Image", @"-", @"Inspect"
  ]];
  BrowserClient::PageMenuContext text;
  text.selection = true;
  text.selectionText = "this";
  NSArray* textRows = PageMenuRows(text);
  BOOL textOK = [textRows isEqual:@[
    @"Look Up “this”", @"-", @"Search Google for “this”", @"Copy", @"Print…", @"-", @"Inspect", @"-", @"Speech >"
  ]];
  auto rows = BrowserClient::ArcPageMenu(text);
  BOOL speech = !rows.empty() && BrowserClient::DescribePageMenu(rows.back().submenu) ==
                                     std::vector<std::string>{"Start Speaking", "Stop Speaking (grey)"};
  text.speaking = true;
  rows = BrowserClient::ArcPageMenu(text);
  speech = speech && BrowserClient::DescribePageMenu(rows.back().submenu) ==
                         std::vector<std::string>{"Start Speaking", "Stop Speaking"};
  BrowserClient::PageMenuContext lng;
  lng.selection = true;
  lng.selectionText = "one two\nthree four five six seven eight nine ten eleven twelve";
  NSArray* longRows = PageMenuRows(lng);
  BOOL longOK = [longRows.firstObject isEqual:@"Look Up “one two three four five six seven eight nine ten…”"];
  BrowserClient::PageMenuContext field;
  field.editable = field.selection = true;
  field.selectionText = "x";
  BOOL fieldOK = BrowserClient::ArcPageMenu(field).empty();

  // Real right-clicks on a test page.
  NSString* png = @"iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAEUlEQVR4nGP4z8DwH4QZYAwAR8oH+WdZbrcAAAAASUVORK5CYII=";
  NSString* html = [NSString stringWithFormat:
      @"<html><head><title>pm|0</title><style>body{margin:0;font:20px Helvetica}</style></head><body>"
      @"<a id=l href='https://pm.example/next' style='position:absolute;left:20px;top:20px'>Example link</a>"
      @"<img id=i src='data:image/png;base64,%@' style='position:absolute;left:20px;top:80px;width:60px;height:60px'>"
      @"<p id=t style='position:absolute;left:20px;top:170px;margin:0'>this text</p>"
      @"<script>document.title='pm|1'</script></body></html>", png];
  BrowserClient::SetTestResponse("https://pm.example/", html.UTF8String);
  BrowserClient::SetCaptureContextMenusForTest(true);
  [w openInNewTab:@"https://pm.example/page"];
  ArcItem* tab = w.shownItem;
  NSMutableDictionary* got = [NSMutableDictionary dictionary];
  NSArray* clicks = @[
    @[ @"blank", @420, @320, @"getSelection().removeAllRanges()" ],
    @[ @"link", @40, @30, @"getSelection().removeAllRanges()" ],
    @[ @"image", @50, @110, @"getSelection().removeAllRanges()" ],
    @[ @"text", @30, @180, @"getSelection().selectAllChildren(document.getElementById('t'))" ],
  ];
  __block void (^step)(NSUInteger) = nil;
  __block int tries = 0;  // the first right-click after a load can be lost on a slow CI Mac: up to three
  void (^finish)(void) = ^{
    BrowserClient::SetCaptureContextMenusForTest(false);
    NSArray* blank = got[@"blank"], *l = got[@"link"], *im = got[@"image"], *tx = got[@"text"];
    BOOL realPage = [blank.firstObject isEqual:@"Back (grey)"] && blank.count > 1 && [blank[1] isEqual:@"Forward (grey)"] &&
                    [blank containsObject:@"View Page Source"];
    BOOL realLink = [l.firstObject isEqual:@"Open Link in New Tab"] && [l containsObject:@"Copy Link Address"];
    BOOL realImage = [im.firstObject isEqual:@"Open Image in New Tab"] && [im containsObject:@"Capture Image…"];
    BOOL realText = [tx.firstObject hasPrefix:@"Look Up “this"] && [tx containsObject:@"Speech >"];
    // The commands.
    int bid = tab.browserId;
    NSPasteboard* pb = w.copyPasteboard;
    [w handleLinkCommand:BrowserClient::kLinkCopyAddress url:@"https://pm.example/next" text:nil fromBrowser:bid];
    BOOL copyAddress = [[pb stringForType:NSPasteboardTypeString] isEqual:@"https://pm.example/next"];
    [w handleLinkCommand:BrowserClient::kLinkSaveAs url:@"https://pm.example/file.zip" text:nil fromBrowser:bid];
    BOOL saveAs = BrowserClient::WillAskWhereToSaveForTest("https://pm.example/file.zip");
    [w handleLinkCommand:BrowserClient::kSelectionLookUp url:nil text:@"this text" at:NSMakePoint(30, 180) fromBrowser:bid];
    BOOL lookUp = [w.lastLookUpForTest isEqual:@"this text"];
    [w handleLinkCommand:BrowserClient::kSpeechStart url:nil text:@"this text" at:NSMakePoint(30, 180) fromBrowser:bid];
    BOOL speak = [w.lastSpokenForTest isEqual:@"this text"];
    NSUInteger before = w.currentSpace.unpinned.children.count;
    [w handleLinkCommand:BrowserClient::kPageViewSource url:@"https://pm.example/page" text:nil fromBrowser:bid];
    ArcItem* src = w.currentSpace.unpinned.children.firstObject;
    BOOL source = w.currentSpace.unpinned.children.count == before + 1 && [src.url hasPrefix:@"view-source:https://pm.example/page"];
    if (src && src != tab) [w deleteSidebarItem:src];
    [w showItem:tab];
    NSString* dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"ctxpage-capture"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    w.captureDirectory = dir;
    NSData* earlier = w.lastCaptureForTest;
    [w handleLinkCommand:BrowserClient::kImageCapture url:@"data:image/png" text:nil at:NSMakePoint(50, 110) fromBrowser:bid];
    MenusWaitUntil(^{ return (BOOL)(w.lastCaptureForTest && w.lastCaptureForTest != earlier); }, 24, ^{
      NSBitmapImageRep* rep = w.lastCaptureForTest != earlier ? [NSBitmapImageRep imageRepWithData:w.lastCaptureForTest] : nil;
      CGFloat scale = w.window.backingScaleFactor ?: 1;
      BOOL capture = rep && llabs((long long)rep.pixelsWide - (long long)(60 * scale)) <= 2 * scale &&
                     llabs((long long)rep.pixelsHigh - (long long)(60 * scale)) <= 2 * scale;
      w.captureDirectory = nil;
      std::printf("SELFTEST-CTXPAGE page=%d link=%d linkPlain=%d image=%d text=%d speech=%d long=%d field=%d realPage=%d "
                  "realLink=%d realImage=%d realText=%d copyAddress=%d saveAs=%d capture=%d lookUp=%d speak=%d source=%d\n",
                  pageOK, linkOK, linkPlain, imageOK, textOK, speech, longOK, fieldOK, realPage, realLink, realImage,
                  realText, copyAddress, saveAs, capture, lookUp, speak, source);
      if (!pageOK || !linkOK || !imageOK || !textOK || !longOK || !realPage || !realLink || !realImage || !realText || !capture)
        std::printf("SELFTEST-CTXPAGE-DEBUG page=[%s] link=[%s] image=[%s] text=[%s] long=[%s] realBlank=[%s] realLink=[%s] "
                    "realImage=[%s] realText=[%s] capture=%ldx%ld\n",
                    [pageRows componentsJoinedByString:@","].UTF8String, [linkRows componentsJoinedByString:@","].UTF8String,
                    [imageRows componentsJoinedByString:@","].UTF8String, [textRows componentsJoinedByString:@","].UTF8String,
                    [longRows.firstObject UTF8String], [blank componentsJoinedByString:@","].UTF8String,
                    [l componentsJoinedByString:@","].UTF8String, [im componentsJoinedByString:@","].UTF8String,
                    [tx componentsJoinedByString:@","].UTF8String, (long)rep.pixelsWide, (long)rep.pixelsHigh);
      std::fflush(stdout);
      BrowserClient::SetTestResponse("https://pm.example/", "");
      done();
    });
  };
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-retain-cycles"
  step = ^(NSUInteger i) {
    if (i >= clicks.count) {
      dispatch_async(dispatch_get_main_queue(), ^{ step = nil; });  // not while this very block runs
      return finish();
    }
    NSArray* c = clicks[i];
    [w runJS:c[3] inItem:tab];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      BrowserClient::ClearLastContextMenuForTest();
      [w rightClickPageForTest:tab x:[c[1] intValue] y:[c[2] intValue]];
      MenusPoll(^{ return (BOOL)(BrowserClient::LastContextMenuForTest().size() > 0); }, 20, ^{
        got[c[0]] = LastPageMenu();
        if (!LastPageMenu().count && ++tries < 3) return step(i);
        tries = 0;
        step(i + 1);
      });
    });
  };
#pragma clang diagnostic pop
  MenusPollTitle(tab, @"pm|1", 16, ^(NSString*) { step(0); });
}

// SELFTEST-CTXSPACE: the Space menu, as Arc 1.177 has it from the Space's title and its switcher icon
// (shots/arc/16/ctx-space-title-*, ctx-space-icon-*).
//   rows: its rows, groups and words; noIcons: no row has an icon; option: Appearance shows with Option in place of
//   Edit Theme Color…; profile/live: Set Profile ▸ lists the profiles, Live Folders ▸ has the + menu's kinds; icon: the
//   switcher icon of another Space has that Space's menu; switches: a command from it switches to that Space first;
//   export: Export "<Space>" into Folder ▸ <other> makes a folder of the Space (its name, icon and tabs, pinned and Today)
//   in the other Space and the Space goes. (Delete Space and Export are grey with one Space left: not checked.)
static void RunSpaceMenuCheck(MainWindowController* w, void (^done)(void)) {
  BrowserClient::SetTestResponse("https://sp.example/", "<html><head><title>Sp</title></head><body>sp</body></html>");
  ArcSpace* home = w.currentSpace;
  ArcSpace* other = [w createSpaceNamed:@"Ctx Export"];
  [w switchToSpace:home];
  NSString* name = home.title ?: @"Space";
  NSArray* rows = MenusDescribe(w.spaceMenu);
  BOOL rowsOK = [rows isEqual:@[
    @"Change Space Icon…", @"Rename Space…", @"Edit Theme Color…", @"Set Profile >", @"-", @"New Folder", @"Live Folders >",
    @"-", @"Share Space…", [NSString stringWithFormat:@"Export “%@” into Folder >", name], @"-", @"Manage Spaces…", @"-",
    @"Delete Space"
  ]];
  BOOL noIcons = YES;
  for (NSMenuItem* mi in w.spaceMenu.itemArray)
    if (mi.image && !mi.isAlternate) noIcons = NO;
  NSMenu* sm = w.spaceMenu;
  NSMenuItem* theme = MenusFind(sm, @"Edit Theme Color…");
  NSInteger at = [sm indexOfItem:theme];
  NSMenuItem* alt = at >= 0 && at + 1 < sm.numberOfItems ? [sm itemAtIndex:at + 1] : nil;
  BOOL option = alt.isAlternate && [alt.title isEqual:@"Appearance"] && alt.submenu.numberOfItems == 3;
  NSMenu* prof = MenusFind(sm, @"Set Profile").submenu;
  BOOL profile = prof.numberOfItems >= (NSInteger)w.profileDirectories.count + 2;
  NSMenu* live = MenusFind(sm, @"Live Folders").submenu;
  BOOL liveOK = live.numberOfItems > 0 && live.numberOfItems == [w newLiveFolderMenuItem].submenu.numberOfItems;
  // The other Space's switcher icon.
  NSMenu* im = [w spaceBarIconMenuForTest:[w.spaces indexOfObject:other]];
  BOOL icon = [MenusDescribe(im) containsObject:@"Export “Ctx Export” into Folder >"] && MenusDescribe(im).count == rows.count;
  MenusRun(MenusFind(im, @"New Folder"));
  BOOL switches = w.currentSpace == other && other.pinned.children.count + other.unpinned.children.count > 0;
  // Export the other Space (a pinned tab, a Today tab, the folder just made) into a folder here.
  [w openInNewTab:@"https://sp.example/today"];
  [w openInNewTab:@"https://sp.example/pinned"];
  ArcItem* pin = other.unpinned.children.firstObject;
  [w moveItem:pin toParent:other.pinned index:0];
  other.iconEmoji = @"🧪";
  NSUInteger count = other.pinned.children.count + other.unpinned.children.count;
  NSMenu* fromOther = [w spaceMenuForSpace:other];
  MenusRun(MenusFind(MenusFind(fromOther, @"Export “Ctx Export” into Folder").submenu, name));
  ArcItem* folder = nil;
  for (ArcItem* it in home.pinned.children)
    if (it.isFolder && [(it.displayTitle ?: it.title) isEqual:@"Ctx Export"]) folder = it;
  BOOL exported = ![w.spaces containsObject:other] && w.currentSpace == home && folder &&
                folder.children.count == count && [folder.iconEmoji isEqual:@"🧪"] && [folder.children containsObject:pin];
  std::printf("SELFTEST-CTXSPACE rows=%d noIcons=%d option=%d profile=%d live=%d icon=%d switches=%d export=%d "
              "spaces=%lu\n", rowsOK, noIcons, option, profile, liveOK, icon, switches, exported, (unsigned long)w.spaces.count);
  if (!rowsOK || !icon || !exported)
    std::printf("SELFTEST-CTXSPACE-DEBUG rows=[%s] icon=[%s] folder=%s kids=%lu/%lu\n", [rows componentsJoinedByString:@","].UTF8String,
                [MenusDescribe(im) componentsJoinedByString:@","].UTF8String, (folder.displayTitle ?: folder.title).UTF8String,
                (unsigned long)folder.children.count, (unsigned long)count);
  std::fflush(stdout);
  if (folder) [w deleteSidebarItem:folder];
  BrowserClient::SetTestResponse("https://sp.example/", "");
  done();
}

// Checklist section 17: Settings laid out as in Arc 1.177 (shots/arc/17/*): a 684x650 window titled with the tab's
// name, 8 tabs in Arc's order, and each pane's rows in Arc's order and words (NotArc's own settings kept, in cards of
// their own). Also "Warn before quitting": Arc's "Quit Arc?" card on Cmd+Q, on by default. Never shows the window.
static void RunSettingsArcCheck(MainWindowController* w, void (^done)(void)) {
  SettingsWindowController* sw = [SettingsWindowController shared];
  NSSize size = sw.window.frame.size;
  BOOL frame = fabs(size.width - 684) <= 4 && fabs(size.height - 650) <= 12;
  NSArray* ids = @[ @"notarc", @"general", @"profiles", @"max", @"links", @"shortcuts", @"icon", @"advanced" ];
  NSArray* labels = @[ @"NotArc", @"General", @"Profiles", @"Max", @"Links", @"Shortcuts", @"Icon", @"Advanced" ];
  BOOL tabs = [sw.paneIdentifiers isEqualToArray:ids] && [sw.paneLabels isEqualToArray:labels];
  [sw selectPane:@"links"];
  BOOL title = [sw.window.title isEqualToString:@"Links"];
  [sw selectPane:@"general"];
  title = title && [sw.window.title isEqualToString:@"General"];
  auto has = ^BOOL(NSArray* texts, NSArray* want) {
    for (NSString* s in want)
      if (![texts containsObject:s]) return NO;
    return YES;
  };
  auto inOrder = ^BOOL(NSArray* texts, NSArray* want) {
    NSUInteger last = 0;
    for (NSString* s in want) {
      NSUInteger i = [texts indexOfObject:s];
      if (i == NSNotFound || (s != want.firstObject && i <= last)) return NO;
      last = i;
    }
    return YES;
  };
  NSArray* tn = [sw textsOfPane:@"notarc"], *tg = [sw textsOfPane:@"general"], *tp = [sw textsOfPane:@"profiles"];
  NSArray* ti = [sw textsOfPane:@"icon"], *tl = [sw textsOfPane:@"links"], *ts = [sw textsOfPane:@"shortcuts"];
  NSArray* tm = [sw textsOfPane:@"max"], *ta = [sw textsOfPane:@"advanced"];
  BOOL notarc = has(tn, @[ @"Make NotArc my default browser", @"Check for Updates…", @"NotArc" ]) &&
                [[sw buttonTitled:@"Check for Updates…" inPane:@"notarc"] action] == @selector(checkForUpdates:);
  BOOL general = [tg.firstObject isEqual:@"Warn before quitting"] &&
                 inOrder(tg, @[ @"Warn before quitting", @"Archive tabs after", @"Previews", @"Previews Settings…",
                                @"Profile Settings…" ]) &&
                 [sw checkboxForSetting:kSettingWarnBeforeQuit] != nil && SettingBool(kSettingWarnBeforeQuit) &&
                 [sw headingsOfPane:@"general"].count == 0;
  BOOL profiles = [tp.firstObject hasPrefix:@"Profiles help keep your data separate across Spaces"] &&
                  inOrder(tp, @[ @"Your Profiles", @"Search engine", @"Include search engine suggestions",
                                 @"Download location", @"Your Data and Settings", @"Passwords", @"Clear Browsing Data" ]) &&
                  has(tp, @[ @"Import Everything from Arc..." ]);
  BOOL icon = [ti indexesOfObjectsPassingTest:^BOOL(NSString* s, NSUInteger, BOOL*) { return [s isEqual:@"CURRENT ICON"]; }]
                  .count == 1;
  BOOL links = inOrder(tl, @[ @"Open a Little Window when I press \u2325\u2318N in any app",
                              @"Open a Little Window when clicking on links with \u2325\u2318 held",
                              @"Links from other apps open in a Little Window",
                              @"Open a Peek window when clicking on links with Shift held",
                              @"Open a Peek window when clicking on links to other sites",
                              @"Note: This only affects Favorites and Pinned tabs", @"Air Traffic Control..." ]) &&
               [sw checkboxForSetting:kSettingExternalLinksLittle] != nil;
  BOOL shortcuts = inOrder(ts, @[ @"Start with the basics", @"Learn the Essential Shortcuts", @"Default Shortcuts",
                                  @"Custom Shortcuts", @"Reset All Shortcuts" ]) &&
                   [[sw buttonTitled:@"Reset All Shortcuts" inPane:@"shortcuts"] action] == @selector(resetAllShortcuts:) &&
                   [[sw buttonTitled:@"Learn the Essential Shortcuts" inPane:@"shortcuts"] action] ==
                       @selector(showEssentialShortcuts:);
  // Reset All Shortcuts puts a changed command back on its own keys; the essentials list reads the menu bar.
  __block NSMenuItem* findNext = nil;
  __block void (^look)(NSMenu*);
  void (^lookIn)(NSMenu*) = ^(NSMenu* m) {
    for (NSMenuItem* i in m.itemArray) {
      if (i.submenu) look(i.submenu);
      else if (!findNext && i.action == @selector(findNext:)) findNext = i;
    }
  };
  look = lookIn;
  look(NSApp.mainMenu);
  look = nil;
  NSString* before = ShortcutDisplay(findNext.keyEquivalent, findNext.keyEquivalentModifierMask);
  if (findNext) SetShortcut(NSApp.mainMenu, ShortcutPath(findNext), @"j", NSEventModifierFlagCommand | NSEventModifierFlagOption);
  BOOL changed = [ShortcutDisplay(findNext.keyEquivalent, findNext.keyEquivalentModifierMask) isEqual:@"\u2325\u2318J"];
  ResetAllShortcuts(NSApp.mainMenu);
  BOOL resetAll = findNext && changed && [before isEqual:@"\u2318G"] &&
                  [ShortcutDisplay(findNext.keyEquivalent, findNext.keyEquivalentModifierMask) isEqual:before];
  NSArray* essentials = EssentialShortcutLines(NSApp.mainMenu);
  shortcuts = shortcuts && resetAll && essentials.count >= 8 && [essentials containsObject:@"New Tab\u2026  \u2318T"] &&
                   [essentials containsObject:@"Copy URL  \u21e7\u2318C"];
  BOOL max = inOrder(tm, @[ @"Enable Max", SettingBool(kSettingMaxEnabled) ? @"Turn Off Max" : @"Turn On Max",
                            @"Tidy Tabs" ]) &&
             [[sw checkboxForSetting:kSettingMaxEnabled] boolValue] == SettingBool(kSettingMaxEnabled);
  BOOL advanced = inOrder(ta, @[ @"Play NotArc sound effects", @"Haptic feedback when reordering tabs",
                                 @"Enable Picture in Picture when you leave a video tab" ]);
  // Warn before quitting: Cmd+Q (a menu item) asks; quits NotArc starts itself (updates, tests) never do.
  NSMenuItem* quit = [[NSMenuItem alloc] initWithTitle:@"Quit NotArc" action:@selector(terminate:) keyEquivalent:@"q"];
  BOOL asks = QuitShouldWarn(quit) && !QuitShouldWarn(nil);
  SettingSetBool(kSettingWarnBeforeQuit, NO);
  asks = asks && !QuitShouldWarn(quit);
  SettingSetBool(kSettingWarnBeforeQuit, YES);
  ArcAlert* a = QuitWarningAlert();
  NSMutableArray* buttons = [NSMutableArray array];
  for (NSButton* b in a.buttons) [buttons addObject:b.title];
  BOOL card = [a.messageText isEqual:@"Quit NotArc?"] &&
              [buttons isEqualToArray:@[ @"Quit", @"Cancel", @"Quit, and don\u2019t ask again" ]];
  if (!shortcuts)
    std::printf("SELFTEST-SETTINGSARC-KEYS resetAll=%d before=%s essentials=[%s]\n", resetAll, before.UTF8String,
                [essentials componentsJoinedByString:@"|"].UTF8String);
  std::printf("SELFTEST-SETTINGSARC frame=%d title=%d tabs=%d notarc=%d general=%d profiles=%d icon=%d links=%d "
              "shortcuts=%d max=%d advanced=%d quitAsks=%d quitCard=%d\n", frame, title, tabs, notarc, general, profiles,
              icon, links, shortcuts, max, advanced, asks, card);
  if (!(frame && title && tabs && notarc && general && profiles && icon && links && shortcuts && max && advanced))
    std::printf("SELFTEST-SETTINGSARC-DEBUG size=%.0fx%.0f title=%s tabs=[%s] notarc=[%s] general=[%s] profiles=[%s] "
                "links=[%s] shortcuts=[%s] max=[%s] advanced=[%s]\n", size.width, size.height, sw.window.title.UTF8String,
                [sw.paneLabels componentsJoinedByString:@","].UTF8String, [tn componentsJoinedByString:@"|"].UTF8String,
                [tg componentsJoinedByString:@"|"].UTF8String, [tp componentsJoinedByString:@"|"].UTF8String,
                [tl componentsJoinedByString:@"|"].UTF8String, [ts componentsJoinedByString:@"|"].UTF8String,
                [tm componentsJoinedByString:@"|"].UTF8String, [ta componentsJoinedByString:@"|"].UTF8String);
  std::fflush(stdout);
  done();
}

void RunMenusParityChecks(MainWindowController* w, void (^done)(void)) {
  RunExitCommandCheck(w, ^{ RunRestoreDataCheck(w, ^{ RunSpaceManagerCheck(w, ^{ RunNavKeysCheck(w, ^{ RunTabKeysCheck(w, ^{ RunKeyAssignCheck(w, ^{ RunFindKeysCheck(w, ^{ RunNewTabKeysCheck(w, ^{ RunPlusMenuCheck(w, ^{ RunSidebarMenusCheck(w, ^{ RunPageMenusCheck(w, ^{ RunSpaceMenuCheck(w, ^{ RunFavSplitMenusCheck(w, ^{ RunSettingsArcCheck(w, done); }); }); }); }); }); }); }); }); }); }); }); }); });
}

BOOL RunMenusParitySelfTest(MainWindowController* w, NSString* only, void (^done)(void)) {
  void (*run)(MainWindowController*, void (^)(void)) = nullptr;
  if ([only isEqualToString:@"exitcmd"]) run = RunExitCommandCheck;
  if ([only isEqualToString:@"restoredata"]) run = RunRestoreDataCheck;
  if ([only isEqualToString:@"spacemanager"]) run = RunSpaceManagerCheck;
  if ([only isEqualToString:@"navkeys"]) run = RunNavKeysCheck;
  if ([only isEqualToString:@"tabkeys"]) run = RunTabKeysCheck;
  if ([only isEqualToString:@"keyassign"]) run = RunKeyAssignCheck;
  if ([only isEqualToString:@"findkeys"]) run = RunFindKeysCheck;
  if ([only isEqualToString:@"newtabkeys"]) run = RunNewTabKeysCheck;
  if ([only isEqualToString:@"ctxplus"]) run = RunPlusMenuCheck;
  if ([only isEqualToString:@"ctxsidebar"]) run = RunSidebarMenusCheck;
  if ([only isEqualToString:@"ctxfavsplit"]) run = RunFavSplitMenusCheck;
  if ([only isEqualToString:@"settingsarc"]) run = RunSettingsArcCheck;
  if ([only isEqualToString:@"ctxpage"]) run = RunPageMenusCheck;
  if ([only isEqualToString:@"ctxspace"]) run = RunSpaceMenuCheck;
  if ([only isEqualToString:@"menusparity"]) run = RunMenusParityChecks;
  if (!run) return NO;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    run(w, done);
  });
  return YES;
}
