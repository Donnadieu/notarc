#import "app/tabs_parity_selftests.h"
#import <objc/runtime.h>

#include <cstdio>

#import "app/arc_alert.h"
#import "app/arc_import.h"
#import "app/arc_max.h"
#import "app/archive_store.h"
#import "app/browser_client.h"
#import "app/link_routing.h"
#import "app/main_window.h"
#import "app/settings.h"
#import "app/sidebar_store.h"
#import "app/theme_picker.h"

static void TabsWaitUntil(BOOL (^cond)(void), int tries, void (^then)(void)) {
  if (cond() || tries <= 0)
    return then();
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC),
                 dispatch_get_main_queue(), ^{
                   TabsWaitUntil(cond, tries - 1, then);
                 });
}
static void After(double secs, void (^then)(void)) {
  dispatch_after(
      dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)),
      dispatch_get_main_queue(), then);
}
// Runs then as soon as ready() holds, checking every 0.1 s, or after at most
// secs.
static void WhenReady(double secs, BOOL (^ready)(void), void (^then)(void)) {
  if (ready() || secs <= 0)
    return then();
  After(0.1, ^{
    WhenReady(secs - 0.1, ready, then);
  });
}
static NSPoint Mid(NSRect r) { return NSMakePoint(NSMidX(r), NSMidY(r)); }

// SELFTEST-PINNEDAWAY (arc-parity 5, "Pinned tab: navigated-away indicator and
// reset button"). Arc: a pinned tab that left its pinned URL shows a slash
// between its icon and its title; the icon's tooltip is "Back to Pinned URL"
// and a click on it goes back there (the slash goes). home: no slash on the
// pinned URL; slash: the slash after navigating away; tip: the icon's tooltip;
// titleMoves: the title moves right to make room; iconResets: clicking the icon
// loads the pinned URL again; slashGone: the slash is gone after that; today: a
// Today tab never shows it.
static void RunPinnedAwayCheck(MainWindowController *w, void (^done)(void)) {
  BrowserClient::SetTestResponse(
      "https://pinaway.example/",
      "<html><head><title>pinaway</title></head><body>pinned</body></html>");
  [w openInNewTab:@"https://pinaway.example/home"];
  ArcItem *t = [w shownItem];
  [w togglePin:nil];
  TabsWaitUntil(
      ^{
        return (BOOL)(t.liveTitle.length > 0);
      },
      120,
      ^{
        NSDictionary *f0 = [w sidebarRowFactsForItem:t];
        BOOL home = [w isPinnedItem:t] && ![f0[@"slash"] boolValue];
        [w navigateCurrentTab:@"https://pinaway.example/other"];
        TabsWaitUntil(
            ^{
              return [t.url hasPrefix:@"https://pinaway.example/other"];
            },
            120,
            ^{
              After(0.3, ^{
                NSDictionary *f1 = [w sidebarRowFactsForItem:t];
                BOOL slash = [f1[@"slash"] boolValue];
                BOOL tip =
                    [f1[@"iconTip"] isEqualToString:@"Back to Pinned URL"];
                BOOL titleMoves = [f1[@"titleX"] doubleValue] >
                                  [f0[@"titleX"] doubleValue] + 4;
                [w clickSidebarItemForTest:t
                               atCellPoint:Mid([f1[@"iconRect"] rectValue])
                                    clicks:1];
                // The click sets the tab's address at once, but the slash
                // follows the page, which gets home only when the load
                // commits: on main's run 49848569164 (Dec 16) 0.3 s after the
                // address the page was still away (slashGone=0). So wait for
                // the row to drop the slash too, up to the same 6 s.
                TabsWaitUntil(
                    ^{
                      return (BOOL)(
                          [t.url hasPrefix:@"https://pinaway.example/home"] &&
                          ![[w sidebarRowFactsForItem:t][@"slash"] boolValue]);
                    },
                    120,
                    ^{
                      After(0.3, ^{
                        BOOL iconResets =
                            [t.url hasPrefix:@"https://pinaway.example/home"];
                        BOOL slashGone =
                            ![[w sidebarRowFactsForItem:t][@"slash"] boolValue];
                        [w openInNewTab:@"https://pinaway.example/today"];
                        ArcItem *today = [w shownItem];
                        [w navigateCurrentTab:
                                @"https://pinaway.example/today2"];
                        TabsWaitUntil(
                            ^{
                              return [today.url
                                  hasPrefix:@"https://pinaway.example/today2"];
                            },
                            120,
                            ^{
                              BOOL todayNo =
                                  ![[w sidebarRowFactsForItem:today][@"slash"]
                                      boolValue];
                              std::printf(
                                  "SELFTEST-PINNEDAWAY home=%d slash=%d tip=%d "
                                  "titleMoves=%d iconResets=%d slashGone=%d "
                                  "today=%d\n",
                                  home, slash, tip, titleMoves, iconResets,
                                  slashGone, todayNo);
                              if (!slash || !tip || !iconResets)
                                std::printf("SELFTEST-PINNEDAWAY-DEBUG f0=%s "
                                            "f1=%s url=%s\n",
                                            f0.description.UTF8String,
                                            f1.description.UTF8String,
                                            t.url.UTF8String ?: "-");
                              std::fflush(stdout);
                              [w showItem:today];
                              [w closeCurrentTab];
                              [w showItem:t];
                              [w togglePin:nil]; // back to Today
                              [w closeCurrentTab];
                              BrowserClient::SetTestResponse(
                                  "https://pinaway.example/", "");
                              done();
                            });
                      });
                    });
              });
            });
      });
}

// SELFTEST-ROWTIPS (arc-parity 5, close and pinned rows). Arc's row close
// button says what it does: "Archive this tab" on a Today tab, "Close and Keep
// Pinned" on a pinned one; the Today divider's Clear button says "Clear Today
// tabs".
static void RunRowTipsCheck(MainWindowController *w, void (^done)(void)) {
  BrowserClient::SetTestResponse(
      "https://rowtips.example/",
      "<html><head><title>tips</title></head><body>t</body></html>");
  [w openInNewTab:@"https://rowtips.example/today"];
  ArcItem *today = [w shownItem];
  [w openInNewTab:@"https://rowtips.example/pinned"];
  ArcItem *pinned = [w shownItem];
  [w togglePin:nil];
  After(0.3, ^{
    NSDictionary *ft = [w sidebarRowFactsForItem:today];
    NSDictionary *fp = [w sidebarRowFactsForItem:pinned];
    BOOL t = [ft[@"closeTip"] isEqualToString:@"Archive this tab"];
    BOOL p = [fp[@"closeTip"] isEqualToString:@"Close and Keep Pinned"];
    BOOL c = [ft[@"clearTip"] isEqualToString:@"Clear Today tabs"];
    std::printf("SELFTEST-ROWTIPS today=%d pinned=%d clear=%d\n", t, p, c);
    if (!t || !p || !c)
      std::printf("SELFTEST-ROWTIPS-DEBUG today=%s pinned=%s clear=%s\n",
                  [ft[@"closeTip"] UTF8String], [fp[@"closeTip"] UTF8String],
                  [ft[@"clearTip"] UTF8String]);
    std::fflush(stdout);
    [w showItem:pinned];
    [w togglePin:nil];
    [w closeCurrentTab];
    [w showItem:today];
    [w closeCurrentTab];
    BrowserClient::SetTestResponse("https://rowtips.example/", "");
    done();
  });
}

// SELFTEST-TABRENAME (arc-parity 5, "Rename tab (double-click and menu)"). Arc:
// "Double-click to rename": a double-click on a tab's row edits its name in
// place; the row menu's Rename does the same (no dialog). doubleClick: editing
// starts in the row; renamed: the typed name shows and sticks; menuInline: the
// menu's Rename edits in place (a dialog counts as a fail and is dismissed);
// single: a single click doesn't start editing.
static void RunTabRenameCheck(MainWindowController *w, void (^done)(void)) {
  BrowserClient::SetTestResponse(
      "https://rename.example/",
      "<html><head><title>Page A</title></head><body>a</body></html>");
  [w openInNewTab:@"https://rename.example/a"];
  ArcItem *t = [w shownItem];
  TabsWaitUntil(
      ^{
        return [t.liveTitle isEqualToString:@"Page A"];
      },
      120,
      ^{
        NSRect title = [[w sidebarRowFactsForItem:t][@"titleRect"] rectValue];
        [w clickSidebarItemForTest:t atCellPoint:Mid(title) clicks:1];
        BOOL single = [w sidebarEditingItemForTest] == nil;
        [w clickSidebarItemForTest:t atCellPoint:Mid(title) clicks:2];
        BOOL doubleClick = [w sidebarEditingItemForTest] == t;
        [w finishSidebarEditForTest:@"My own name"];
        BOOL renamed = t.renamed &&
                       [t.displayTitle isEqualToString:@"My own name"] &&
                       [[w sidebarRowFactsForItem:t][@"title"]
                           isEqualToString:@"My own name"];
        NSMenuItem *rename = nil;
        for (NSMenuItem *mi in [w sidebarMenuForItem:t].itemArray)
          if (mi.action == NSSelectorFromString(@"menuRename:"))
            rename = mi;
        __block BOOL dialog = NO;
        NSTimer *guard = [NSTimer timerWithTimeInterval:0.5
                                                repeats:NO
                                                  block:^(NSTimer *) {
                                                    if (NSApp.modalWindow) {
                                                      dialog = YES;
                                                      [NSApp abortModal];
                                                    }
                                                  }];
        [NSRunLoop.mainRunLoop addTimer:guard forMode:NSRunLoopCommonModes];
        if (rename)
          [NSApp sendAction:rename.action to:rename.target from:rename];
        [guard invalidate];
        BOOL menuInline =
            rename && !dialog && [w sidebarEditingItemForTest] == t;
        [w finishSidebarEditForTest:nil];
        std::printf("SELFTEST-TABRENAME doubleClick=%d renamed=%d "
                    "menuInline=%d single=%d\n",
                    doubleClick, renamed, menuInline, single);
        if (!renamed)
          std::printf("SELFTEST-TABRENAME-DEBUG title=%s\n",
                      t.displayTitle.UTF8String ?: "-");
        std::fflush(stdout);
        [w showItem:t];
        [w closeCurrentTab];
        BrowserClient::SetTestResponse("https://rename.example/", "");
        done();
      });
}

// SELFTEST-FOLDERSALL (arc-parity 5, Folders: Close All Folders / Expand All).
// Arc's command bar has "Close All Folders" and "Reveal All Folders" (Arc's
// strings; found by "open all folders" / "show all folders" too) for the
// Space's folders, nested ones too. closeOffered / expandOffered: typing offers
// the action; closed / expanded: running it closes / opens every folder;
// aliases: "hide all folders" and "show all folders" find them.
static void RunFoldersAllCheck(MainWindowController *w, void (^done)(void)) {
  ArcItem *outer = [w createFolderNamed:@"Outer parity"];
  ArcItem *inner = [w newNestedFolderIn:outer];
  [w openInNewTab:@"about:blank#f1"];
  ArcItem *a = [w shownItem];
  [w openInNewTab:@"about:blank#f2"];
  ArcItem *b = [w shownItem];
  [w moveItem:a toParent:outer index:0];
  [w moveItem:b toParent:inner index:0];
  if (![w folderExpanded:outer])
    [w toggleFolder:outer];
  if (![w folderExpanded:inner])
    [w toggleFolder:inner];
  NSDictionary * (^find)(NSString *, NSString *) =
      ^NSDictionary *(NSString *q, NSString *title) {
        for (NSDictionary *s in [w commandSuggestionsFor:q])
          if ([s[@"kind"] isEqual:@"action"] && [s[@"title"] isEqual:title])
            return s;
        return nil;
      };
  NSDictionary *close = find(@"close all folders", @"Close All Folders");
  if (close)
    [w performCommandSuggestion:close];
  BOOL closed = close && ![w folderExpanded:outer] && ![w folderExpanded:inner];
  NSDictionary *expand = find(@"open all folders", @"Reveal All Folders");
  if (expand)
    [w performCommandSuggestion:expand];
  BOOL expanded =
      expand && [w folderExpanded:outer] && [w folderExpanded:inner];
  BOOL aliases = find(@"hide all folders", @"Close All Folders") &&
                 find(@"show all folders", @"Reveal All Folders");
  std::printf("SELFTEST-FOLDERSALL closeOffered=%d closed=%d expandOffered=%d "
              "expanded=%d aliases=%d\n",
              close != nil, closed, expand != nil, expanded, aliases);
  std::fflush(stdout);
  [w deleteSidebarItem:outer];
  done();
}

// SELFTEST-REVEALTAB (arc-parity 5, "Reveal current tab in sidebar"). Arc: Tabs
// > Reveal Tab in Sidebar brings the shown tab into view in the sidebar. shown:
// a hidden sidebar comes back; opened: the folders holding the tab open;
// visible: its row is scrolled into view; selected: its row is the selected
// one.
static void RunRevealTabCheck(MainWindowController *w, void (^done)(void)) {
  ArcItem *outer = [w createFolderNamed:@"Reveal outer"];
  ArcItem *inner = [w newNestedFolderIn:outer];
  [w openInNewTab:@"about:blank#reveal"];
  ArcItem *t = [w shownItem];
  [w moveItem:t toParent:inner index:0];
  if ([w folderExpanded:inner])
    [w toggleFolder:inner];
  if ([w folderExpanded:outer])
    [w toggleFolder:outer];
  if (![w sidebarHidden])
    [w toggleSidebar:nil];
  [w showItem:t];
  BOOL sent =
      [NSApp sendAction:NSSelectorFromString(@"revealCurrentTabInSidebar:")
                     to:w
                   from:nil];
  TabsWaitUntil(
      ^{
        return [[w sidebarRowFactsForItem:t][@"selected"] boolValue];
      },
      40,
      ^{
        NSDictionary *f = [w sidebarRowFactsForItem:t];
        BOOL shown = sent && ![w sidebarHidden];
        BOOL opened = [w folderExpanded:outer] && [w folderExpanded:inner];
        BOOL visible = [f[@"rowVisible"] boolValue];
        BOOL selected = [f[@"selected"] boolValue];
        std::printf(
            "SELFTEST-REVEALTAB shown=%d opened=%d visible=%d selected=%d\n",
            shown, opened, visible, selected);
        if (!selected)
          std::printf("SELFTEST-REVEALTAB-DEBUG %s\n",
                      [w revealDebugForTest].UTF8String);
        std::fflush(stdout);
        [w deleteSidebarItem:outer];
        done();
      });
}

// SELFTEST-TABBASICS (arc-parity 5: new tab, close, pin, duplicate, archive
// others / above / below, next / previous, Cmd+1-9). Arc: Cmd+T opens the
// command bar and the tab lands at the top of Today (newBar, newTop); Cmd+W on
// a Today tab archives it and selects the tab below, or the one above at the
// bottom (closeNext, closeLast, archived); Cmd+D pins and unpins (pin, unpin);
// Duplicate puts the copy right below the original (dup); Archive Other Tabs
// keeps only the tab, Above / Below archive the tabs above / below it, pinned
// tabs untouched ("Deletes all tabs from the sidebar that are below the
// selected ones") (others, above, below, pinnedKept); Cmd+Opt+Down / Up step
// through the sidebar's tabs (next, prev); Cmd+1 goes to the first tab, Cmd+9
// to the last (cmd1, cmd9).
static void RunTabBasicsCheck(MainWindowController *w, void (^done)(void)) {
  ArcSpace *sp = w.currentSpace;
  NSMutableArray<ArcItem *> *made = [NSMutableArray array];
  ArcItem * (^open)(NSString *) = ^ArcItem *(NSString *u) {
    [w openInNewTab:u];
    [made addObject:[w shownItem]];
    return [w shownItem];
  };
  // New tab: the command bar, then the tab at the top of Today.
  [w newTab:nil];
  BOOL newBar = [w commandBarWindow].visible;
  [w hideCommandBar];
  ArcItem *a = open(@"about:blank#basics-a");
  BOOL newTop = sp.unpinned.children.firstObject == a;
  ArcItem *b = open(@"about:blank#basics-b");
  ArcItem *c = open(@"about:blank#basics-c"); // Today: c b a ...
  // Close: the tab below gets selected.
  NSUInteger archivedBefore = [w archivedTabs].count;
  [w showItem:b];
  [w closeCurrentTab];
  [made removeObject:b];
  BOOL closeNext = [w shownItem] == a;
  BOOL archived = [w archivedTabs].count == archivedBefore + 1 &&
                  ![sp.unpinned.children containsObject:b];
  // At the bottom of Today: the one above.
  ArcItem *last = sp.unpinned.children.lastObject;
  NSUInteger li = [sp.unpinned.children indexOfObject:last];
  ArcItem *above = li > 0 ? sp.unpinned.children[li - 1] : nil;
  BOOL closeLast = NO;
  if (above && !last.isFolder && last.url.length) {
    [w showItem:above]; // loads it
    [w showItem:last];
    [w closeCurrentTab];
    [made removeObject:last];
    closeLast = [w shownItem] == above;
  }
  // Pin / unpin.
  [w showItem:c];
  [w togglePin:nil];
  BOOL pin = [w isPinnedItem:c];
  [w togglePin:nil];
  BOOL unpin = ![w isPinnedItem:c] && [sp.unpinned.children containsObject:c];
  // Duplicate.
  ArcItem *copy = [w duplicateItem:a];
  if (copy)
    [made addObject:copy];
  NSUInteger ai = [sp.unpinned.children indexOfObject:a];
  BOOL dup = copy && ai != NSNotFound && ai + 1 < sp.unpinned.children.count &&
             sp.unpinned.children[ai + 1] == copy &&
             [copy.url isEqualToString:a.url];
  // Archive Above / Below / Others, with a pinned tab that must stay.
  ArcItem *p = open(@"about:blank#basics-pinned");
  [w togglePin:nil];
  ArcItem *t1 = open(@"about:blank#t1");
  ArcItem *t2 = open(@"about:blank#t2");
  ArcItem *t3 = open(@"about:blank#t3");
  ArcItem *t4 = open(@"about:blank#t4");
  ArcItem *t5 = open(@"about:blank#t5"); // Today: t5 t4 t3 t2 t1
  NSArray * (^tabsOnly)(void) =
      ^NSArray * { // Today's tabs (folders always stay)
        NSMutableArray *o = [NSMutableArray array];
        for (ArcItem *x in sp.unpinned.children)
          if (!x.isFolder)
            [o addObject:x];
        return o;
      };
  [w archiveTodayTabsRelativeTo:t2 mode:2];
  BOOL below = [tabsOnly() isEqualToArray:@[ t5, t4, t3, t2 ]];
  [w archiveTodayTabsRelativeTo:t4 mode:1];
  BOOL aboveOK = [tabsOnly() isEqualToArray:@[ t4, t3, t2 ]];
  [w archiveTodayTabsRelativeTo:t3 mode:0];
  BOOL others = [tabsOnly() isEqualToArray:@[ t3 ]];
  BOOL pinnedKept = [w isPinnedItem:p];
  (void)t1;
  // Next / previous and Cmd+1 / Cmd+9 over the sidebar's tabs (Favorites,
  // Pinned, Today in order).
  NSArray<ArcItem *> *all = sp.allTabs;
  [w selectTabAtIndex:0];
  BOOL cmd1 = [w shownItem] == all.firstObject;
  [w selectTabAtIndex:8];
  BOOL cmd9 = [w shownItem] == all.lastObject;
  [w showItem:all.firstObject];
  [w nextTab:nil];
  BOOL next = all.count > 1 && [w shownItem] == all[1];
  [w previousTab:nil];
  BOOL prev = [w shownItem] == all.firstObject;
  std::printf("SELFTEST-TABBASICS newBar=%d newTop=%d closeNext=%d "
              "closeLast=%d archived=%d pin=%d unpin=%d dup=%d "
              "below=%d above=%d others=%d pinnedKept=%d next=%d prev=%d "
              "cmd1=%d cmd9=%d\n",
              newBar, newTop, closeNext, closeLast, archived, pin, unpin, dup,
              below, aboveOK, others, pinnedKept, next, prev, cmd1, cmd9);
  std::fflush(stdout);
  [w showItem:p];
  [w togglePin:nil];
  [w closeCurrentTab];
  for (ArcItem *t in made)
    if ([sp.unpinned.children containsObject:t]) {
      [w showItem:t];
      [w closeCurrentTab];
    }
  done();
}

// SELFTEST-CMDTABACTIONS (arc-parity 5, Duplicate and Rename from the command
// bar). Arc's command bar has "Duplicate current tab" (also found by "copy
// current tab") and "Rename current item" (also "change current item name").
// dupOffered / dupAlias: offered for both; dup: running it puts a copy right
// below the tab and shows it; renameOffered / renameAlias: offered; rename:
// running it edits the shown tab's name in its row.
static void RunCmdTabActionsCheck(MainWindowController *w, void (^done)(void)) {
  NSDictionary * (^find)(NSString *, NSString *) =
      ^NSDictionary *(NSString *q, NSString *title) {
        for (NSDictionary *s in [w commandSuggestionsFor:q])
          if ([s[@"kind"] isEqual:@"action"] && [s[@"title"] isEqual:title])
            return s;
        return nil;
      };
  [w openInNewTab:@"about:blank#cmd-actions"];
  ArcItem *t = [w shownItem];
  ArcSpace *sp = w.currentSpace;
  NSDictionary *dup = find(@"duplicate current tab", @"Duplicate current tab");
  BOOL dupAlias = find(@"copy current tab", @"Duplicate current tab") != nil;
  if (dup)
    [w performCommandSuggestion:dup];
  ArcItem *copy = [w shownItem];
  NSUInteger ti = [sp.unpinned.children indexOfObject:t];
  BOOL dupOK = dup && copy != t && ti != NSNotFound &&
               ti + 1 < sp.unpinned.children.count &&
               sp.unpinned.children[ti + 1] == copy;
  if (copy != t) {
    [w closeCurrentTab];
    [w showItem:t];
  }
  NSDictionary *ren = find(@"rename current item", @"Rename current item");
  BOOL renAlias =
      find(@"change current item name", @"Rename current item") != nil;
  if (ren)
    [w performCommandSuggestion:ren];
  BOOL renOK = ren && [w sidebarEditingItemForTest] == t;
  [w finishSidebarEditForTest:nil];
  std::printf("SELFTEST-CMDTABACTIONS dupOffered=%d dupAlias=%d dup=%d "
              "renameOffered=%d renameAlias=%d rename=%d\n",
              dup != nil, dupAlias, dupOK, ren != nil, renAlias, renOK);
  std::fflush(stdout);
  [w showItem:t];
  [w closeCurrentTab];
  done();
}

// SELFTEST-TODAYTIDY (arc-parity 5, "Tidy Today tabs"). Arc: hovering the Today
// divider shows "Tidy" (tooltip "Organize Today Tabs", Arc's string) left of
// "Clear" while Tidy Tabs is on; it organizes Today's tabs. shown / title / tip
// / leftOfClear / action: the button while hovered with Tidy Tabs on;
// hiddenOff: gone with it off; hiddenIdle: gone when the divider isn't hovered.
static void RunTodayTidyCheck(MainWindowController *w, void (^done)(void)) {
  BOOL was = SettingBool(kSettingMaxTidyTabs);
  SettingSetBool(kSettingMaxTidyTabs, YES);
  [w openInNewTab:@"about:blank#tidy-a"];
  ArcItem *t = [w shownItem];
  [w setTodayHeaderHoveredForTest:YES];
  NSDictionary *on = [w todayHeaderFactsForTest];
  SettingSetBool(kSettingMaxTidyTabs, NO);
  [w setTodayHeaderHoveredForTest:YES];
  NSDictionary *off = [w todayHeaderFactsForTest];
  SettingSetBool(kSettingMaxTidyTabs, YES);
  [w setTodayHeaderHoveredForTest:NO];
  NSDictionary *idle = [w todayHeaderFactsForTest];
  BOOL shown = [on[@"tidyShown"] boolValue];
  BOOL title = [on[@"tidyTitle"] isEqualToString:@"Tidy"];
  BOOL tip = [on[@"tidyTip"] isEqualToString:@"Organize Today Tabs"];
  BOOL left = [on[@"tidyMaxX"] doubleValue] <= [on[@"clearMinX"] doubleValue] &&
              [on[@"clearShown"] boolValue];
  BOOL action = [on[@"tidyAction"] isEqualToString:@"tidyTodayTabs:"];
  BOOL hiddenOff = ![off[@"tidyShown"] boolValue];
  BOOL hiddenIdle = ![idle[@"tidyShown"] boolValue];
  std::printf("SELFTEST-TODAYTIDY shown=%d title=%d tip=%d leftOfClear=%d "
              "action=%d hiddenOff=%d hiddenIdle=%d\n",
              shown, title, tip, left, action, hiddenOff, hiddenIdle);
  if (!shown || !left)
    std::printf("SELFTEST-TODAYTIDY-DEBUG on=%s\n", on.description.UTF8String);
  std::fflush(stdout);
  SettingSetBool(kSettingMaxTidyTabs, was);
  [w showItem:t];
  [w closeCurrentTab];
  done();
}

// A drag carrying one sidebar item, as the list's own drags do (the pasteboard
// holds the item's id).
@interface TabsDragInfo : NSObject <NSDraggingInfo>
@property(nonatomic, strong) NSPasteboard *pasteboard;
@property(nonatomic, weak) NSWindow *window;
@property(nonatomic) NSPoint loc; // window coordinates of the pointer
@property(nonatomic) NSSize lastImageSize;
@property(nonatomic) NSDragOperation mask; // 0 = Move (a tab from the sidebar)
@end
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-implementations"
@implementation TabsDragInfo
@synthesize draggingFormation, animatesToDestination, numberOfValidItemsForDrop;
- (NSWindow *)draggingDestinationWindow {
  return self.window;
}
- (NSDragOperation)draggingSourceOperationMask {
  return self.mask ?: NSDragOperationMove;
}
- (NSPoint)draggingLocation {
  return self.loc;
}
- (NSPoint)draggedImageLocation {
  return NSZeroPoint;
}
- (NSImage *)draggedImage {
  return nil;
}
- (NSPasteboard *)draggingPasteboard {
  return self.pasteboard;
}
- (id)draggingSource {
  return nil;
}
- (NSInteger)draggingSequenceNumber {
  return 0;
}
- (void)slideDraggedImageTo:(NSPoint)p {
}
- (NSArray<NSString *> *)namesOfPromisedFilesDroppedAtDestination:(NSURL *)u {
  return @[];
}
- (void)enumerateDraggingItemsWithOptions:(NSDraggingItemEnumerationOptions)o
                                  forView:(NSView *)v
                                  classes:(NSArray *)c
                            searchOptions:(NSDictionary *)s
                               usingBlock:(void (^)(NSDraggingItem *, NSInteger,
                                                    BOOL *))b {
  NSDraggingItem *d =
      [[NSDraggingItem alloc] initWithPasteboardWriter:[NSPasteboardItem new]];
  BOOL stop = NO;
  b(d, 0, &stop);
  self.lastImageSize =
      d.draggingFrame.size; // what a destination set the drag image to
}
- (NSSpringLoadingHighlight)springLoadingHighlight {
  return NSSpringLoadingHighlightNone;
}
- (void)resetSpringLoading {
}
@end
#pragma clang diagnostic pop

static TabsDragInfo *TabsDragOf(ArcItem *item, NSWindow *win) {
  TabsDragInfo *d = [TabsDragInfo new];
  d.pasteboard = [NSPasteboard
      pasteboardWithName:@"io.github.donnadieu.notarc.selftest.tabsdrag"];
  [d.pasteboard clearContents];
  [d.pasteboard setString:item.itemID ?: @""
                  forType:@"io.github.donnadieu.notarc.sidebar-item"];
  d.window = win;
  return d;
}

// SELFTEST-DRAGLINE (arc-parity 6, "Drag a tab within Today / Pinned: lift
// look, drop indicator"). Arc's reference (shots/arc/6/today-reorder-*,
// into-folder-*): while a tab is dragged in the list, no gap opens and the
// other rows and the dragged tab's own row stay where they are; a 2 pt line
// with a 7 pt ring at its left end marks the spot, on the boundary between the
// two rows, from 2 pt left of the rows' icons to the pill's right edge, light
// lavender (202,204,246) in light mode and near white (235,236,252) in dark
// mode; inside a folder it starts 16 pt further in. noGap / rowsStay / line /
// onBoundary / ring / startsAtIcon / colour / folderIndent / cleared.
static void RunDragLineCheck(MainWindowController *w, void (^done)(void)) {
  ArcSpace *sp = w.currentSpace;
  [w openInNewTab:@"about:blank#drag-a"];
  ArcItem *a = [w shownItem];
  [w openInNewTab:@"about:blank#drag-b"];
  ArcItem *b = [w shownItem];
  [w openInNewTab:@"about:blank#drag-c"];
  ArcItem *c = [w shownItem];
  After(0.5, ^{
    NSRect aRow = [[w sidebarRowFactsForItem:a][@"rowRect"] rectValue];
    NSRect cIcon =
        [[w sidebarRowFactsForItem:c][@"iconRectInOutline"] rectValue];
    // c (top) dragged to just above a (bottom): index of a in Today.
    NSInteger ai = (NSInteger)[sp.unpinned.children indexOfObject:a];
    NSDragOperation op = [w validateSidebarDropForTest:TabsDragOf(c, w.window)
                                                parent:sp.unpinned
                                                 index:ai];
    NSDictionary *f = [w sidebarDropFactsForTest];
    NSRect line = [f[@"lineRect"] rectValue], ring = [f[@"ringRect"] rectValue];
    BOOL noGap = ![f[@"gapStyle"] boolValue];
    BOOL rowsStay = NSEqualRects(aRow, [[w sidebarRowFactsForItem:a][@"rowRect"]
                                           rectValue]) &&
                    [[w sidebarRowFactsForItem:c][@"rowShown"] boolValue];
    BOOL shown = op != NSDragOperationNone && [f[@"line"] boolValue];
    BOOL onBoundary = fabs(NSMidY(line) - NSMinY(aRow)) <= 1 &&
                      fabs(NSHeight(line) - 2) < 0.01;
    BOOL ringOK = fabs(NSWidth(ring) - 7) < 0.6 &&
                  fabs(NSHeight(ring) - 7) < 0.6 &&
                  fabs(NSMidY(ring) - NSMidY(line)) <= 0.5;
    BOOL startsAtIcon = fabs(NSMinX(ring) - (NSMinX(cIcon) - 2)) <= 1 &&
                        fabs(NSMinX(line) - NSMinX(ring)) <= 0.5 &&
                        fabs(NSMaxX(line) - (NSMaxX(aRow) - 4)) <= 1;
    BOOL dark = [f[@"dark"] boolValue];
    NSArray *rgb = f[@"rgb"];
    NSArray *want = dark ? @[ @235, @236, @252 ] : @[ @202, @204, @246 ];
    BOOL colour = rgb.count == 3;
    for (NSUInteger i = 0; colour && i < 3; ++i)
      colour = abs([rgb[i] intValue] - [want[i] intValue]) <= 3;
    // Inside a folder: the line starts one indent (16 pt) further in.
    ArcItem *folder = [w createFolderNamed:@"Drag line"];
    [w moveItem:b toParent:folder index:0];
    if (![w folderExpanded:folder])
      [w toggleFolder:folder];
    [w validateSidebarDropForTest:TabsDragOf(c, w.window)
                           parent:folder
                            index:0];
    NSRect fl = [[w sidebarDropFactsForTest][@"ringRect"] rectValue];
    BOOL folderIndent = fabs(NSMinX(fl) - NSMinX(ring) - 16) <= 1;
    [w endSidebarDropForTest];
    NSDictionary *after = [w sidebarDropFactsForTest];
    BOOL cleared = ![after[@"line"] boolValue];
    std::printf("SELFTEST-DRAGLINE noGap=%d rowsStay=%d line=%d onBoundary=%d "
                "ring=%d startsAtIcon=%d colour=%d "
                "folderIndent=%d cleared=%d\n",
                noGap, rowsStay, shown, onBoundary, ringOK, startsAtIcon,
                colour, folderIndent, cleared);
    if (!(onBoundary && ringOK && startsAtIcon && colour && folderIndent))
      std::printf(
          "SELFTEST-DRAGLINE-DEBUG aRow=%s icon=%s line=%s ring=%s "
          "folderRing=%s rgb=%s\n",
          NSStringFromRect(aRow).UTF8String, NSStringFromRect(cIcon).UTF8String,
          NSStringFromRect(line).UTF8String, NSStringFromRect(ring).UTF8String,
          NSStringFromRect(fl).UTF8String,
          [rgb componentsJoinedByString:@","].UTF8String);
    std::fflush(stdout);
    [w deleteSidebarItem:folder];
    for (ArcItem *t in @[ a, c ]) {
      [w showItem:t];
      [w closeCurrentTab];
    }
    done();
  });
}

// SELFTEST-DRAGPIN (arc-parity 6, "Drag a tab between Today and Pinned"). Arc
// (shots/arc/6/today-to-pinned-*, pinned-to-today-*): the same drop line;
// dropping in Pinned pins the tab (its address becomes the pinned one),
// dropping in Today unpins it. line / pinned / savedURL / unpinned /
// urlCleared.
static void RunDragPinCheck(MainWindowController *w, void (^done)(void)) {
  ArcSpace *sp = w.currentSpace;
  [w openInNewTab:@"https://example.com/drag-pin"];
  ArcItem *t = [w shownItem];
  After(0.4, ^{
    NSInteger n = (NSInteger)sp.pinned.children.count;
    NSDragOperation op = [w validateSidebarDropForTest:TabsDragOf(t, w.window)
                                                parent:sp.pinned
                                                 index:n];
    NSDictionary *f = [w sidebarDropFactsForTest];
    BOOL line = op != NSDragOperationNone && [f[@"line"] boolValue];
    BOOL dropped = [w sidebarDropForTest:TabsDragOf(t, w.window)
                                  parent:sp.pinned
                                   index:n];
    [w endSidebarDropForTest];
    BOOL pinned =
        dropped && [w isPinnedItem:t] && sp.pinned.children.lastObject == t;
    BOOL saved = [t.pinnedURL hasPrefix:@"https://example.com/drag-pin"];
    BOOL back = [w sidebarDropForTest:TabsDragOf(t, w.window)
                               parent:sp.unpinned
                                index:0];
    [w endSidebarDropForTest];
    BOOL unpinned =
        back && ![w isPinnedItem:t] && sp.unpinned.children.firstObject == t;
    BOOL cleared = t.pinnedURL == nil;
    std::printf("SELFTEST-DRAGPIN line=%d pinned=%d savedURL=%d unpinned=%d "
                "urlCleared=%d\n",
                line, pinned, saved, unpinned, cleared);
    if (!line || !saved)
      std::printf("SELFTEST-DRAGPIN-DEBUG op=%lu facts=%s pinnedURL=%s\n",
                  (unsigned long)op, f.description.UTF8String,
                  t.pinnedURL.UTF8String ?: "-");
    std::fflush(stdout);
    if ([w isPinnedItem:t])
      [w deleteSidebarItem:t];
    else {
      [w showItem:t];
      [w closeCurrentTab];
    }
    done();
  });
}

// SELFTEST-DRAGFOLDER (arc-parity 6, "Drag a tab into and out of a folder; onto
// a folder row"). Arc (shots/arc/6/onto-folder-row-*,
// onto-folder-row-lowerhalf-*, into-folder-*, out-of-folder-*): the folder row
// never lights up. On its lower half the line sits under the folder row at the
// child level and the tab goes in as the first child; on its upper half the
// line sits above the folder at the folder's level and the tab lands before it.
// A child dropped in Today leaves the folder.
static void RunDragFolderCheck(MainWindowController *w, void (^done)(void)) {
  ArcSpace *sp = w.currentSpace;
  [w openInNewTab:@"https://example.com/drag-folder-a"];
  ArcItem *a = [w shownItem];
  [w openInNewTab:@"https://example.com/drag-folder-b"];
  ArcItem *b = [w shownItem];
  ArcItem *folder = [w createFolderNamed:@"Drag folder"];
  [w moveItem:b toParent:folder index:0];
  if (![w folderExpanded:folder])
    [w toggleFolder:folder];
  After(0.4, ^{
    NSInteger fi = (NSInteger)[sp.pinned.children indexOfObject:folder];
    [w validateSidebarDropForTest:TabsDragOf(a, w.window)
                           parent:sp.pinned
                            index:fi];
    NSRect topRing = [[w sidebarDropFactsForTest][@"ringRect"] rectValue];
    NSRect fr = [[w sidebarRowFactsForItem:folder][@"rowRect"] rectValue];
    TabsDragInfo *lower = TabsDragOf(a, w.window);
    lower.loc = [w sidebarWindowPointForItem:folder fraction:0.75];
    NSDragOperation op = [w validateSidebarDropForTest:lower
                                                parent:folder
                                                 index:-1];
    NSDictionary *f = [w sidebarDropFactsForTest];
    NSRect line = [f[@"lineRect"] rectValue], ring = [f[@"ringRect"] rectValue];
    BOOL lowerLine = op != NSDragOperationNone && [f[@"line"] boolValue] &&
                     fabs(NSMidY(line) - NSMaxY(fr)) <= 1;
    BOOL lowerIndent = fabs(NSMinX(ring) - NSMinX(topRing) - 16) <= 1;
    BOOL noHighlight = ![f[@"targetRowLit"] boolValue];
    BOOL intoFirst = [w sidebarDropForTest:lower parent:folder index:-1] &&
                     folder.children.firstObject == a;
    [w endSidebarDropForTest];
    NSString *lowerDebug = [NSString
        stringWithFormat:@"fr=%@ line=%@ ring=%@ top=%@ lit=%@",
                         NSStringFromRect(fr), NSStringFromRect(line),
                         NSStringFromRect(ring), NSStringFromRect(topRing),
                         f[@"targetRowLit"]];
    After(0.3, ^{
      NSRect fr2 = [[w sidebarRowFactsForItem:folder][@"rowRect"] rectValue];
      TabsDragInfo *upper = TabsDragOf(a, w.window);
      upper.loc = [w sidebarWindowPointForItem:folder fraction:0.25];
      NSDragOperation op2 = [w validateSidebarDropForTest:upper
                                                   parent:folder
                                                    index:-1];
      NSDictionary *g = [w sidebarDropFactsForTest];
      NSRect l2 = [g[@"lineRect"] rectValue], r2 = [g[@"ringRect"] rectValue];
      BOOL upperLine = op2 != NSDragOperationNone && [g[@"line"] boolValue] &&
                       fabs(NSMidY(l2) - NSMinY(fr2)) <= 1 &&
                       fabs(NSMinX(r2) - NSMinX(topRing)) <= 1 &&
                       ![g[@"targetRowLit"] boolValue];
      BOOL dropped = [w sidebarDropForTest:upper parent:folder index:-1];
      NSUInteger fi2 = [sp.pinned.children indexOfObject:folder];
      BOOL beforeFolder = dropped && fi2 != NSNotFound && fi2 > 0 &&
                          sp.pinned.children[fi2 - 1] == a;
      [w endSidebarDropForTest];
      BOOL out = [w sidebarDropForTest:TabsDragOf(b, w.window)
                                parent:sp.unpinned
                                 index:0];
      [w endSidebarDropForTest];
      BOOL outOfFolder = out && sp.unpinned.children.firstObject == b &&
                         folder.children.count == 0;
      std::printf("SELFTEST-DRAGFOLDER lowerLine=%d lowerIndent=%d "
                  "noHighlight=%d intoFirst=%d upperLine=%d "
                  "beforeFolder=%d outOfFolder=%d\n",
                  lowerLine, lowerIndent, noHighlight, intoFirst, upperLine,
                  beforeFolder, outOfFolder);
      if (!(lowerLine && lowerIndent && noHighlight && upperLine))
        std::printf("SELFTEST-DRAGFOLDER-DEBUG lower %s | upper fr=%s line=%s "
                    "ring=%s\n",
                    lowerDebug.UTF8String, NSStringFromRect(fr2).UTF8String,
                    NSStringFromRect(l2).UTF8String,
                    NSStringFromRect(r2).UTF8String);
      std::fflush(stdout);
      if ([w isPinnedItem:a])
        [w deleteSidebarItem:a];
      [w deleteSidebarItem:folder];
      [w showItem:b];
      [w closeCurrentTab];
      if ([sp.unpinned.children containsObject:a]) {
        [w showItem:a];
        [w closeCurrentTab];
      }
      done();
    });
  });
}

static NSPopUpButton *TabsFindArchivePopup(NSView *v) {
  if ([v isKindOfClass:NSPopUpButton.class])
    for (NSMenuItem *it in ((NSPopUpButton *)v).itemArray)
      if ([it.representedObject isEqual:@24] &&
          [it.title containsString:@"24 hours"])
        return (NSPopUpButton *)v;
  for (NSView *sub in v.subviews)
    if (NSPopUpButton *found = TabsFindArchivePopup(sub))
      return found;
  return nil;
}
static BOOL TabsHasLabel(NSView *v, NSString *text) {
  if ([v isKindOfClass:NSTextField.class] &&
      [((NSTextField *)v).stringValue isEqualToString:text])
    return YES;
  for (NSView *sub in v.subviews)
    if (TabsHasLabel(sub, text))
      return YES;
  return NO;
}

// SELFTEST-AUTOARCHIVE (arc-parity 5, "Auto-archive timing and setting"). Arc
// (shots/arc/5/settings-general-auto-archive-*,
// settings-auto-archive-menu-light.png): Settings > General "Archive tabs
// after" pop-up with 12 hours (default), 24 hours, 7 days, 30 days; Today tabs
// not viewed for that long go to the Archive, pinned tabs and the tab on screen
// never do. A value saved before (6 hours, Never) stays chosen and listed so
// nobody's setting changes silently.
static void RunAutoArchiveCheck(MainWindowController *w, void (^done)(void)) {
  NSView *pane = [[SettingsWindowController shared] viewOfPane:@"general"];
  NSPopUpButton *pop = TabsFindArchivePopup(pane);
  if (const char *dir =
          getenv("NOTARC_TABS_SETTINGS_SHOTS")) // parity shots only, never in
                                                // normal runs
    [[SettingsWindowController shared]
        writePaneSnapshotsTo:[NSString stringWithUTF8String:dir]];
  NSArray *want =
      @[ @"12 hours (default)", @"24 hours", @"7 days", @"30 days" ];
  BOOL titles = [pop.itemTitles isEqual:want];
  BOOL hours = [[pop.itemArray valueForKey:@"representedObject"]
      isEqual:@[ @12, @24, @168, @720 ]];
  BOOL chosen = [pop.selectedItem.title isEqualToString:@"12 hours (default)"];
  BOOL label = TabsHasLabel(pane, @"Archive tabs after");
  NSArray *never = AutoArchiveMenuChoices(0), *six = AutoArchiveMenuChoices(6);
  BOOL keepsOld = never.count == 5 && [never.lastObject[0] isEqual:@"Never"] &&
                  [never.lastObject[1] isEqual:@0] && six.count == 5 &&
                  [six.lastObject[0] isEqual:@"6 hours"] &&
                  AutoArchiveMenuChoices(24).count == 4;
  // Timing: a Today tab idle 13 hours goes; one idle 11 hours stays; pinned and
  // on-screen tabs stay.
  ArcSpace *sp = w.currentSpace;
  [w openInNewTab:@"https://example.com/archive-old"];
  ArcItem *old = [w shownItem];
  [w openInNewTab:@"https://example.com/archive-young"];
  ArcItem *young = [w shownItem];
  [w openInNewTab:@"https://example.com/archive-pinned"];
  ArcItem *pin = [w shownItem];
  [w togglePin:nil];
  [w openInNewTab:@"https://example.com/archive-shown"];
  ArcItem *shown = [w shownItem];
  NSDate *now = [NSDate date];
  old.lastActiveAt = [now dateByAddingTimeInterval:-13 * 3600];
  young.lastActiveAt = [now dateByAddingTimeInterval:-11 * 3600];
  pin.lastActiveAt = shown.lastActiveAt =
      [now dateByAddingTimeInterval:-13 * 3600];
  [w runAutoArchiveWithThreshold:12 * 3600 now:now];
  BOOL timing = ![sp.unpinned.children containsObject:old] &&
                [sp.unpinned.children containsObject:young] &&
                [w isPinnedItem:pin] &&
                [sp.unpinned.children containsObject:shown];
  std::printf("SELFTEST-AUTOARCHIVE titles=%d hours=%d chosen=%d label=%d "
              "keepsOld=%d timing=%d\n",
              titles, hours, chosen, label, keepsOld, timing);
  if (!titles || !label)
    std::printf("SELFTEST-AUTOARCHIVE-DEBUG pop=%d titles=%s\n", pop != nil,
                [pop.itemTitles componentsJoinedByString:@"|"].UTF8String);
  std::fflush(stdout);
  [w deleteSidebarItem:pin];
  for (ArcItem *t in @[ young, shown ]) {
    [w showItem:t];
    [w closeCurrentTab];
  }
  done();
}

// SELFTEST-NEWSPACEFLOW (arc-parity 4, "New Space flow (name, icon, colour,
// profile)"). Arc (shots/arc/4/new-space-form-*.png): New Space turns the
// sidebar itself into a "Create a Space" panel (no sheet, no dialog): the
// title, "Separate your tabs for life, work, projects, and more.", a "Space
// name..." field with an icon well at its left, a "Profile" row with the
// profile's pop-up, a "Choose a Theme" row, and at the bottom a "Create Space"
// button that's dimmed until there's a name, and "Cancel". The address pill,
// Favorites and tabs are hidden meanwhile and come back after.
static void RunNewSpaceFlowCheck(MainWindowController *w, void (^done)(void)) {
  ArcSpace *before = w.currentSpace;
  NSUInteger count = w.spaces.count;
  [w newSpace:nil];
  NSDictionary *f = [w newSpacePanelFactsForTest];
  BOOL inSidebar = [f[@"inSidebar"] boolValue] && w.window.attachedSheet == nil;
  BOOL words =
      [f[@"title"] isEqual:@"Create a Space"] &&
      [f[@"subtitle"]
          isEqual:@"Separate your tabs for life, work, projects, and more."] &&
      [f[@"placeholder"] isEqual:@"Space name..."] &&
      [f[@"createTitle"] isEqual:@"Create Space"] &&
      [f[@"cancelTitle"] isEqual:@"Cancel"];
  BOOL rows = [f[@"iconWell"] boolValue] &&
              [f[@"profileLabel"] isEqual:@"Profile"] &&
              [f[@"profileTitle"] length] > 0 &&
              [f[@"themeTitle"] isEqual:@"Choose a Theme"];
  BOOL dimmedEmpty = ![f[@"createEnabled"] boolValue];
  BOOL listHidden =
      [f[@"listHidden"] boolValue] && [f[@"addressHidden"] boolValue];
  BOOL layout =
      [f[@"order"] boolValue]; // title above the field above Profile above
                               // Theme; Create, then Cancel, low
  [w typeNewSpaceNameForTest:@"SelfTest Flow Space"];
  BOOL enabledTyped =
      [[w newSpacePanelFactsForTest][@"createEnabled"] boolValue];
  [w fillNewSpaceCard:@"SelfTest Flow Space" emoji:@"\U0001F9EA" swatch:3];
  [w finishNewSpaceForTest:YES];
  ArcSpace *made = w.currentSpace;
  BOOL created = made != before && w.spaces.count == count + 1 &&
                 [made.title isEqual:@"SelfTest Flow Space"] &&
                 [made.iconEmoji isEqual:@"\U0001F9EA"] &&
                 [made.themeColors.firstObject isEqual:@"#F25E6B"];
  BOOL listBack = ![[w newSpacePanelFactsForTest][@"shown"] boolValue] &&
                  ![[w newSpacePanelFactsForTest][@"listHidden"] boolValue];
  [w deleteSpace:made];
  [w switchToSpace:before];
  [w newSpace:nil];
  [w finishNewSpaceForTest:NO];
  BOOL cancelled = w.spaces.count == count && w.currentSpace == before &&
                   ![[w newSpacePanelFactsForTest][@"shown"] boolValue];
  std::printf("SELFTEST-NEWSPACEFLOW inSidebar=%d words=%d rows=%d layout=%d "
              "dimmedEmpty=%d enabledTyped=%d listHidden=%d "
              "created=%d listBack=%d cancelled=%d\n",
              inSidebar, words, rows, layout, dimmedEmpty, enabledTyped,
              listHidden, created, listBack, cancelled);
  if (!(inSidebar && words && rows && layout))
    std::printf("SELFTEST-NEWSPACEFLOW-DEBUG %s\n", f.description.UTF8String);
  std::fflush(stdout);
  done();
}

static NSMenuItem *TabsMenuItemForKey(NSMenu *menu, NSString *key,
                                      NSEventModifierFlags mods) {
  for (NSMenuItem *it in menu.itemArray) {
    if ([it.keyEquivalent isEqualToString:key] &&
        (it.keyEquivalentModifierMask &
         NSEventModifierFlagDeviceIndependentFlagsMask) == mods)
      return it;
    if (it.submenu)
      if (NSMenuItem *found = TabsMenuItemForKey(it.submenu, key, mods))
        return found;
  }
  return nil;
}

// SELFTEST-SPACEKEYS (arc-parity 4, "Ctrl+1-9 and Cmd+Opt+arrows switch
// Spaces"). Arc: Ctrl+1 to Ctrl+9 go to the Space in that place (a number past
// the last Space does nothing); Cmd+Opt+Right/Left go to the next/previous
// Space. The keys are read from the live menu bar, then sent as the menu would.
static void RunSpaceKeysCheck(MainWindowController *w, void (^done)(void)) {
  ArcSpace *start = w.currentSpace;
  NSMutableArray<ArcSpace *> *made = [NSMutableArray array];
  while (w.spaces.count < 3)
    [made addObject:[w createSpaceNamed:[NSString
                                            stringWithFormat:@"Keys %lu",
                                                             (unsigned long)
                                                                 made.count]]];
  [w switchToSpace:w.spaces[0]];
  BOOL digits = YES, go = YES;
  for (int i = 1; i <= 9; ++i) {
    NSMenuItem *it =
        TabsMenuItemForKey(NSApp.mainMenu, [NSString stringWithFormat:@"%d", i],
                           NSEventModifierFlagControl);
    digits = digits && it && it.action == @selector(selectSpaceFromMenu:) &&
             it.tag == i - 1;
  }
  NSUInteger n = w.spaces.count;
  for (NSUInteger i = 0; i < MIN(n, (NSUInteger)3); ++i) {
    NSMenuItem *it = TabsMenuItemForKey(
        NSApp.mainMenu,
        [NSString stringWithFormat:@"%lu", (unsigned long)i + 1],
        NSEventModifierFlagControl);
    if (it)
      [NSApp sendAction:it.action to:w from:it];
    go = go && w.currentSpace == w.spaces[i];
  }
  ArcSpace *before = w.currentSpace;
  BOOL pastEnd = YES;
  if (n < 9) {
    NSMenuItem *it =
        TabsMenuItemForKey(NSApp.mainMenu, @"9", NSEventModifierFlagControl);
    if (it)
      [NSApp sendAction:it.action to:w from:it];
    pastEnd = w.currentSpace == before;
  }
  unichar l = NSLeftArrowFunctionKey, r = NSRightArrowFunctionKey;
  NSEventModifierFlags co =
      NSEventModifierFlagCommand | NSEventModifierFlagOption;
  NSMenuItem *prev = TabsMenuItemForKey(
      NSApp.mainMenu, [NSString stringWithCharacters:&l length:1], co);
  NSMenuItem *next = TabsMenuItemForKey(
      NSApp.mainMenu, [NSString stringWithCharacters:&r length:1], co);
  BOOL arrows = prev.action == @selector(previousSpace:) &&
                next.action == @selector(nextSpace:);
  [w switchToSpace:w.spaces[0]];
  if (next)
    [NSApp sendAction:next.action to:w from:next];
  BOOL nextOK = w.currentSpace == w.spaces[1];
  if (prev)
    [NSApp sendAction:prev.action to:w from:prev];
  BOOL prevOK = w.currentSpace == w.spaces[0];
  std::printf("SELFTEST-SPACEKEYS digits=%d go=%d pastEnd=%d arrows=%d next=%d "
              "previous=%d\n",
              digits, go, pastEnd, arrows, nextOK, prevOK);
  std::fflush(stdout);
  for (ArcSpace *sp in made)
    [w deleteSpace:sp];
  [w switchToSpace:start];
  done();
}

static TabsDragInfo *TabsDragOfURL(NSURL *url, NSString *name, NSWindow *win) {
  TabsDragInfo *d = [TabsDragInfo new];
  d.pasteboard = [NSPasteboard
      pasteboardWithName:@"io.github.donnadieu.notarc.selftest.tabsdrag"];
  [d.pasteboard clearContents];
  [d.pasteboard writeObjects:@[ url ]];
  if (name)
    [d.pasteboard setString:name forType:@"public.url-name"];
  d.window = win;
  return d;
}

// SELFTEST-DRAGLINK (arc-parity 6, "Drag a link or image from a page into the
// sidebar" and "Drag files/URLs from Finder onto the sidebar"). Arc
// (shots/arc/6/link-into-sidebar-*, finder-file-onto-sidebar-*): a link dragged
// over the list shows the drop line and lands as a new tab at the line, named
// from the link, while the tab on screen stays; a Finder file over the list
// shows no line and adds nothing.
static void RunDragLinkCheck(MainWindowController *w, void (^done)(void)) {
  ArcSpace *sp = w.currentSpace;
  [w openInNewTab:@"https://example.com/drag-link-a"];
  ArcItem *a = [w shownItem];
  [w openInNewTab:@"https://example.com/drag-link-b"];
  ArcItem *b = [w shownItem];
  After(0.3, ^{
    TabsDragInfo *link =
        TabsDragOfURL([NSURL URLWithString:@"https://example.org/learn-more"],
                      @"Example Domains", w.window);
    NSDragOperation op = [w validateSidebarDropForTest:link
                                                parent:sp.unpinned
                                                 index:1];
    BOOL line = op != NSDragOperationNone &&
                [[w sidebarDropFactsForTest][@"line"] boolValue];
    NSUInteger count = sp.unpinned.children.count;
    BOOL dropped = [w sidebarDropForTest:link parent:sp.unpinned index:1];
    [w endSidebarDropForTest];
    ArcItem *added =
        sp.unpinned.children.count == count + 1 ? sp.unpinned.children[1] : nil;
    BOOL atLine =
        dropped && [added.url isEqual:@"https://example.org/learn-more"];
    BOOL named = [added.displayTitle isEqual:@"Example Domains"];
    BOOL stays = [w shownItem] == b;
    NSString *file = [NSTemporaryDirectory()
        stringByAppendingPathComponent:@"notarc-drag-file.html"];
    [@"<p>two</p>" writeToFile:file
                    atomically:YES
                      encoding:NSUTF8StringEncoding
                         error:nil];
    TabsDragInfo *finder =
        TabsDragOfURL([NSURL fileURLWithPath:file], nil, w.window);
    NSUInteger count2 = sp.unpinned.children.count;
    NSDragOperation fop = [w validateSidebarDropForTest:finder
                                                 parent:sp.unpinned
                                                  index:0];
    BOOL fileNoLine = fop == NSDragOperationNone &&
                      ![[w sidebarDropFactsForTest][@"line"] boolValue];
    BOOL fileNothing = ![w sidebarDropForTest:finder
                                       parent:sp.unpinned
                                        index:0] &&
                       sp.unpinned.children.count == count2;
    [w endSidebarDropForTest];
    std::printf("SELFTEST-DRAGLINK line=%d atLine=%d named=%d tabStays=%d "
                "fileNoLine=%d fileAddsNothing=%d\n",
                line, atLine, named, stays, fileNoLine, fileNothing);
    if (!atLine || !named)
      std::printf(
          "SELFTEST-DRAGLINK-DEBUG op=%lu dropped=%d added=%s title=%s\n",
          (unsigned long)op, dropped, added.url.UTF8String ?: "-",
          added.displayTitle.UTF8String ?: "-");
    std::fflush(stdout);
    for (ArcItem *t in @[ a, b ]) {
      [w showItem:t];
      [w closeCurrentTab];
    }
    if (added)
      [w deleteSidebarItem:added];
    done();
  });
}

static TabsDragInfo *TabsDragOfItems(NSArray<ArcItem *> *items, NSWindow *win) {
  TabsDragInfo *d = [TabsDragInfo new];
  d.pasteboard = [NSPasteboard
      pasteboardWithName:@"io.github.donnadieu.notarc.selftest.tabsdrag"];
  [d.pasteboard clearContents];
  NSMutableArray *pis = [NSMutableArray array];
  for (ArcItem *it in items) {
    NSPasteboardItem *pi = [NSPasteboardItem new];
    [pi setString:it.itemID forType:@"io.github.donnadieu.notarc.sidebar-item"];
    [pis addObject:pi];
  }
  [d.pasteboard writeObjects:pis];
  d.window = win;
  return d;
}
static BOOL TabsImageRedNear(NSImage *img, NSPoint p) {
  NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
      initWithBitmapDataPlanes:NULL
                    pixelsWide:(NSInteger)img.size.width
                    pixelsHigh:(NSInteger)img.size.height
                 bitsPerSample:8
               samplesPerPixel:4
                      hasAlpha:YES
                      isPlanar:NO
                colorSpaceName:NSDeviceRGBColorSpace
                   bytesPerRow:0
                  bitsPerPixel:0];
  [NSGraphicsContext saveGraphicsState];
  NSGraphicsContext.currentContext =
      [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
  [img drawInRect:NSMakeRect(0, 0, img.size.width, img.size.height)];
  [NSGraphicsContext restoreGraphicsState];
  for (int dx = -3; dx <= 3; ++dx)
    for (int dy = -3; dy <= 3; ++dy) {
      NSColor *c = [[rep colorAtX:(NSInteger)p.x + dx
                                y:(NSInteger)(img.size.height - p.y) + dy]
          colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
      if (c.redComponent > 0.85 && c.greenComponent < 0.4 &&
          c.blueComponent < 0.4)
        return YES;
    }
  return NO;
}

// SELFTEST-MULTIDRAG (arc-parity 6, "Multi-selected items drag together"). Arc
// (shots/arc/6/multi-selected-light.png, multi-drag2-*): the selected rows lift
// as a stack, the first with a red count badge at the top-left of its icon, and
// all land together, in their order, at the line. badge / noBadgeAlone /
// together / inOrder / othersStay.
static void RunMultiDragCheck(MainWindowController *w, void (^done)(void)) {
  ArcSpace *sp = w.currentSpace;
  NSMutableArray<ArcItem *> *t = [NSMutableArray array];
  for (NSString *n in @[ @"a", @"b", @"c", @"d" ]) {
    [w openInNewTab:[@"https://example.com/multi-" stringByAppendingString:n]];
    [t addObject:[w shownItem]];
  }
  After(0.3, ^{
    // Today now reads d c b a ...; drag c and a (selected, in list order) to
    // the end of Today.
    NSOutlineView *ov = [w valueForKey:@"_outline"];
    NSInteger row = [ov rowForItem:t[2]];
    NSImage *stack = [w liftedDragImageForTestRow:row badge:2];
    NSImage *alone = [w liftedDragImageForTestRow:row badge:0];
    const CGFloat pad = 12, scale = 1.04;
    NSPoint badgeAt = NSMakePoint(
        pad + 10 * scale, pad + (stack.size.height - 2 * pad) / 2 + 8 * scale);
    BOOL badge = TabsImageRedNear(stack, badgeAt);
    BOOL noBadgeAlone = !TabsImageRedNear(alone, badgeAt);
    NSInteger end = (NSInteger)sp.unpinned.children.count;
    BOOL dropped =
        [w sidebarDropForTest:TabsDragOfItems(@[ t[2], t[0] ], w.window)
                       parent:sp.unpinned
                        index:end];
    [w endSidebarDropForTest];
    NSArray *kids = sp.unpinned.children;
    NSUInteger n = kids.count;
    BOOL together =
        dropped && n >= 2 && kids[n - 2] == t[2] && kids[n - 1] == t[0];
    BOOL inOrder = together;
    BOOL othersStay = kids[0] == t[3] && kids[1] == t[1];
    std::printf("SELFTEST-MULTIDRAG badge=%d noBadgeAlone=%d together=%d "
                "inOrder=%d othersStay=%d\n",
                badge, noBadgeAlone, together, inOrder, othersStay);
    std::fflush(stdout);
    for (ArcItem *it in t) {
      [w showItem:it];
      [w closeCurrentTab];
    }
    done();
  });
}

// SELFTEST-SPACEDROP (arc-parity 6, "Drag a tab onto another Space's icon to
// move it"). Arc (shots/arc/6/tab-onto-space-icon-*): hovering a Space's icon
// during a drag shows its name and key ("Work ⌃2"); after a short hover the
// sidebar springs to that Space, and the tab drops into its list at the line
// (leaving the first Space). Dropped right on an icon, a tab goes to the top of
// that Space's Today.
static void RunSpaceDropCheck(MainWindowController *w, void (^done)(void)) {
  ArcSpace *start = w.currentSpace;
  ArcSpace *other = [w createSpaceNamed:@"Drop Here"];
  [w switchToSpace:start];
  NSUInteger oi = [w.spaces indexOfObject:other];
  [w openInNewTab:@"https://example.com/space-drop-a"];
  ArcItem *a = [w shownItem];
  [w openInNewTab:@"https://example.com/space-drop-b"];
  ArcItem *b = [w shownItem];
  After(0.3, ^{
    NSView<NSDraggingDestination> *icons =
        (NSView<NSDraggingDestination> *)[w spaceIconsViewForTest];
    NSString *want = [NSString
        stringWithFormat:@"Drop Here \u2303%lu", (unsigned long)oi + 1];
    TabsDragInfo *d = TabsDragOf(a, w.window);
    d.loc = [w spaceIconPointForTest:oi];
    NSDragOperation op = [icons draggingEntered:d];
    BOOL tip =
        op != NSDragOperationNone && [[w spaceIconDragTipForTest] isEqual:want];
    BOOL notYet = w.currentSpace == start;
    After(0.8, ^{
      BOOL sprang = w.currentSpace == other;
      [icons draggingExited:d];
      BOOL tipGone = [w spaceIconDragTipForTest].length == 0;
      TabsDragInfo *d2 = TabsDragOf(a, w.window);
      NSDragOperation lop = [w validateSidebarDropForTest:d2
                                                   parent:other.unpinned
                                                    index:0];
      BOOL line = lop != NSDragOperationNone &&
                  [[w sidebarDropFactsForTest][@"line"] boolValue];
      BOOL dropped = [w sidebarDropForTest:d2 parent:other.unpinned index:0];
      [w endSidebarDropForTest];
      BOOL moved = dropped && other.unpinned.children.firstObject == a &&
                   ![start.unpinned.children containsObject:a];
      [w switchToSpace:start];
      // Dropped straight onto the icon: the top of that Space's Today, the
      // sidebar stays.
      TabsDragInfo *d3 = TabsDragOf(b, w.window);
      d3.loc = [w spaceIconPointForTest:oi];
      BOOL onIcon = [icons performDragOperation:d3] &&
                    other.unpinned.children.firstObject == b &&
                    ![start.unpinned.children containsObject:b] &&
                    w.currentSpace == start;
      BOOL tipKey = YES;
      for (NSView *v in icons.subviews)
        if ([v isKindOfClass:NSButton.class] && v.tag == (NSInteger)oi)
          tipKey = [((NSButton *)v).toolTip isEqual:want];
      std::printf("SELFTEST-SPACEDROP tip=%d tipKey=%d notYet=%d sprang=%d "
                  "tipGone=%d line=%d moved=%d onIcon=%d\n",
                  tip, tipKey, notYet, sprang, tipGone, line, moved, onIcon);
      if (!tip)
        std::printf("SELFTEST-SPACEDROP-DEBUG op=%lu tip=[%s] want=[%s]\n",
                    (unsigned long)op, [w spaceIconDragTipForTest].UTF8String,
                    want.UTF8String);
      std::fflush(stdout);
      [w deleteSpace:other];
      [w switchToSpace:start];
      done();
    });
  });
}

// SELFTEST-FAVINTO (arc-parity 6, "Drag a tab into Favorites and back out").
// Arc (shots/arc/6/into-favorites-{1,2}-*, favorites-two-light.png,
// favorite-out-to-today-*): over Favorites the lifted row turns into a lifted
// tile the size of the drop spot, and the tiles make room; dropped, one
// Favorite fills the grid's width (212 x 47) and two are 102 x 47 with an 8 pt
// gap; a Favorite dragged back over the list turns into a row and lands at the
// line.
static void RunFavIntoCheck(MainWindowController *w, void (^done)(void)) {
  ArcSpace *sp = w.currentSpace;
  NSArray<ArcItem *> *origFavs = [sp.favorites.children copy];
  for (ArcItem *f in origFavs)
    [w moveItem:f toParent:sp.pinned index:0]; // set aside, put back after
  [w updateFavoritesGrid];
  [w openInNewTab:@"https://example.com/fav-into-a"];
  ArcItem *a = [w shownItem];
  [w openInNewTab:@"https://example.com/fav-into-b"];
  ArcItem *b = [w shownItem];
  After(0.3, ^{
    NSView<NSDraggingDestination> *grid =
        (NSView<NSDraggingDestination> *)[w favoritesGridView];
    CGFloat W = NSWidth(grid.bounds);
    TabsDragInfo *da = TabsDragOf(a, w.window);
    da.loc = [grid convertPoint:NSMakePoint(W / 2, 20) toView:nil];
    [grid draggingEntered:da];
    NSString *lookA = [w sidebarDragLookForTest];
    BOOL tileOne =
        [lookA isEqual:[NSString stringWithFormat:@"tile %.0fx%.0f",
                                                  round(W) + 24, 47.0 + 24]] &&
        NSEqualSizes(da.lastImageSize, NSMakeSize(round(W) + 24, 47 + 24));
    BOOL in1 = [grid performDragOperation:da];
    [grid draggingEnded:da];
    NSRect r1 = [w favoriteTargetRectForTest:a];
    BOOL oneFull = in1 && NSWidth(r1) == round(W) && NSHeight(r1) == 47;
    TabsDragInfo *db = TabsDragOf(b, w.window);
    db.loc = [grid convertPoint:NSMakePoint(W - 10, 20) toView:nil];
    [grid draggingEntered:db];
    NSString *lookB = [w sidebarDragLookForTest];
    CGFloat half = round((W - 8) / 2);
    BOOL tileTwo =
        [lookB isEqual:[NSString stringWithFormat:@"tile %.0fx%.0f", half + 24,
                                                  47.0 + 24]];
    BOOL makesRoom = NSWidth([w favoriteTargetRectForTest:a]) == half;
    BOOL in2 = [grid performDragOperation:db];
    [grid draggingEnded:db];
    NSRect ra = [w favoriteTargetRectForTest:a],
           rb = [w favoriteTargetRectForTest:b];
    BOOL twoSplit = in2 && NSWidth(ra) == half && NSWidth(rb) == half &&
                    NSMinX(rb) - NSMaxX(ra) == 8 && NSMaxX(rb) == round(W) &&
                    NSHeight(rb) == 47;
    // Back out: over the list it's a row again, and it lands in Today at the
    // line.
    TabsDragInfo *dout = TabsDragOf(b, w.window);
    NSDragOperation op = [w validateSidebarDropForTest:dout
                                                parent:sp.unpinned
                                                 index:0];
    NSString *lookOut = [w sidebarDragLookForTest];
    BOOL rowAgain = op != NSDragOperationNone && [lookOut hasPrefix:@"row "] &&
                    dout.lastImageSize.height == ceil(36 * 1.04) + 24;
    BOOL out = [w sidebarDropForTest:dout parent:sp.unpinned index:0] &&
               sp.unpinned.children.firstObject == b &&
               ![sp.favorites.children containsObject:b];
    [w endSidebarDropForTest];
    std::printf("SELFTEST-FAVINTO tileOverGrid=%d oneFull=%d tileIsSpot=%d "
                "makesRoom=%d twoSplit=%d rowOverList=%d out=%d\n",
                tileOne, oneFull, tileTwo, makesRoom, twoSplit, rowAgain, out);
    if (!tileOne || !oneFull || !tileTwo || !twoSplit || !rowAgain)
      std::printf("SELFTEST-FAVINTO-DEBUG W=%.1f lookA=[%s] lookB=[%s] "
                  "lookOut=[%s] r1=%s ra=%s rb=%s img=%s\n",
                  W, lookA.UTF8String, lookB.UTF8String, lookOut.UTF8String,
                  NSStringFromRect(r1).UTF8String,
                  NSStringFromRect(ra).UTF8String,
                  NSStringFromRect(rb).UTF8String,
                  NSStringFromSize(dout.lastImageSize).UTF8String);
    std::fflush(stdout);
    [w removeItemFromFavorites:a pinned:NO];
    for (ArcItem *t in @[ a, b ])
      [w deleteSidebarItem:t];
    for (ArcItem *f in origFavs.reverseObjectEnumerator)
      [w moveItem:f toParent:sp.favorites index:0];
    [w updateFavoritesGrid];
    done();
  });
}

// SELFTEST-SPLITPREVIEW (arc-parity 6, "Drag a tab onto the page to make a
// split"). Arc (shots/arc/6/tab-onto-page-*): held over the right half of the
// page, the page's card shrinks to the left half and the right half shows an
// outlined drop pane, 10 pt away, with a black 164 x 250 card holding the tab's
// icon and title; moving into the pane keeps it; leaving restores the card;
// dropping makes the split.
static void RunSplitPreviewCheck(MainWindowController *w, void (^done)(void)) {
  ArcSpace *sp = w.currentSpace;
  [w openInNewTab:@"https://example.com/split-preview-a"];
  ArcItem *a = [w shownItem];
  [w openInNewTab:@"https://example.com/split-preview-b"];
  ArcItem *b = [w shownItem];
  After(0.4, ^{
    NSView<NSDraggingDestination> *card =
        (NSView<NSDraggingDestination> *)[w pageDropViewForTest];
    NSRect full = [card convertRect:card.bounds toView:nil];
    TabsDragInfo *d = TabsDragOf(a, w.window);
    d.loc = NSMakePoint(NSMaxX(full) - 60, NSMidY(full));
    [card draggingEntered:d];
    NSDictionary *f = [w pageDropPreviewFactsForTest];
    NSRect c = [f[@"card"] rectValue], pane = [f[@"pane"] rectValue],
           inner = [f[@"inner"] rectValue];
    BOOL shrinks = [f[@"side"] integerValue] == 0 &&
                   NSMinX(c) == NSMinX(full) &&
                   fabs(NSWidth(c) - (NSWidth(full) - 10) / 2) <= 1;
    BOOL paneOK = NSMaxX(pane) == NSMaxX(full) &&
                  fabs(NSMinX(pane) - NSMaxX(c) - 10) <= 0.5 &&
                  NSHeight(pane) == NSHeight(full) && [f[@"outline"] boolValue];
    BOOL cardOK = NSWidth(inner) == 164 && NSHeight(inner) == 250 &&
                  fabs(NSMidX(inner) - NSWidth(pane) / 2) <= 1 &&
                  [f[@"title"] isEqual:a.displayTitle ?: @""] &&
                  [f[@"icon"] boolValue];
    // Into the pane (now outside the shrunk card): the preview stays.
    NSView<NSDraggingDestination> *paneView =
        (NSView<NSDraggingDestination> *)[w pageDropPaneForTest];
    [card draggingExited:d];
    [paneView draggingEntered:d];
    After(0.2, ^{
      BOOL stays = [[w pageDropPreviewFactsForTest][@"side"] integerValue] == 0;
      [paneView draggingExited:d];
      After(0.2, ^{
        NSDictionary *g = [w pageDropPreviewFactsForTest];
        BOOL restores = [g[@"side"] integerValue] == -1 &&
                        NSEqualRects([g[@"card"] rectValue], full) &&
                        NSIsEmptyRect([g[@"pane"] rectValue]);
        [card draggingEntered:d];
        BOOL dropped = [paneView performDragOperation:d];
        After(0.4, ^{
          ArcItem *group =
              [sp.unpinned.children indexOfObjectPassingTest:^BOOL(
                                        ArcItem *it, NSUInteger i, BOOL *st) {
                return it.isSplit && [it.children containsObject:a] &&
                       [it.children containsObject:b];
              }] != NSNotFound
                  ? [w shownItem]
                  : nil;
          BOOL split = dropped && group != nil;
          BOOL cleared =
              [[w pageDropPreviewFactsForTest][@"side"] integerValue] == -1;
          std::printf("SELFTEST-SPLITPREVIEW shrinks=%d pane=%d card=%d "
                      "staysInPane=%d restores=%d split=%d cleared=%d\n",
                      shrinks, paneOK, cardOK, stays, restores, split, cleared);
          if (!shrinks || !paneOK || !cardOK)
            std::printf("SELFTEST-SPLITPREVIEW-DEBUG full=%s card=%s pane=%s "
                        "inner=%s title=[%s]\n",
                        NSStringFromRect(full).UTF8String,
                        NSStringFromRect(c).UTF8String,
                        NSStringFromRect(pane).UTF8String,
                        NSStringFromRect(inner).UTF8String,
                        [f[@"title"] UTF8String]);
          std::fflush(stdout);
          for (ArcItem *it in [sp.unpinned.children copy])
            if (it.isSplit && [it.children containsObject:a])
              [w deleteSidebarItem:it];
          for (ArcItem *t in @[ a, b ])
            [w deleteSidebarItem:t];
          done();
        });
      });
    });
  });
}

static NSView *TabsFileDropView(NSView *v) { // the deepest view in v that takes
                                             // dropped files (the page's own)
  for (NSView *sub in v.subviews.reverseObjectEnumerator) {
    if (sub.hidden)
      continue;
    if (NSView *found = TabsFileDropView(sub))
      return found;
  }
  return [v.registeredDraggedTypes containsObject:NSPasteboardTypeFileURL]
             ? v
             : nil;
}

// SELFTEST-FILEONPAGE (arc-parity 6, "Drag files/URLs from Finder onto the
// sidebar and the page"; the sidebar half is DRAGLINK). Arc
// (shots/arc/6/finder-file-onto-page-*): a file from Finder dropped on the page
// opens in the current tab, Chrome's own behaviour. NotArc leaves that drop to
// the page: the view under the pointer is the page's own (Chromium's
// WebContentsViewCocoa, registered for file URLs), it takes the drop, and no
// NotArc view or new tab gets in the way. (The page's renderer answers drops
// asynchronously to real mouse moves, so the load itself isn't driven here.)
static void RunFileOnPageCheck(MainWindowController *w, void (^done)(void)) {
  ArcSpace *sp = w.currentSpace;
  NSString *one = [NSTemporaryDirectory()
      stringByAppendingPathComponent:@"notarc-file-one.html"];
  NSString *two = [NSTemporaryDirectory()
      stringByAppendingPathComponent:@"notarc-file-two.html"];
  [@"<title>one</title><p>one</p>" writeToFile:one
                                    atomically:YES
                                      encoding:NSUTF8StringEncoding
                                         error:nil];
  [@"<title>two</title><p>two</p>" writeToFile:two
                                    atomically:YES
                                      encoding:NSUTF8StringEncoding
                                         error:nil];
  [w openInNewTab:[NSURL fileURLWithPath:one].absoluteString];
  ArcItem *t = [w shownItem];
  After(1.5, ^{
    NSUInteger tabs = sp.unpinned.children.count;
    // The page may sit in its own child window over the card (CEF's view); look
    // there too.
    NSView *card = [w pageDropViewForTest];
    NSRect cardOnScreen = [w.window
        convertRectToScreen:[card convertRect:card.bounds toView:nil]];
    NSView *found = TabsFileDropView(card);
    for (NSWindow *cw in w.window.childWindows)
      if (!found && cw.isVisible && NSIntersectsRect(cw.frame, cardOnScreen))
        found = TabsFileDropView(cw.contentView.superview ?: cw.contentView);
    NSView<NSDraggingDestination> *target =
        (NSView<NSDraggingDestination> *)found;
    TabsDragInfo *d = TabsDragOfURL([NSURL fileURLWithPath:two], nil, w.window);
    d.mask = NSDragOperationCopy | NSDragOperationLink | NSDragOperationGeneric;
    NSRect r = [target convertRect:target.bounds toView:nil];
    d.loc = NSMakePoint(NSMidX(r), NSMidY(r));
    if (target)
      d.window = target.window;
    // Hover and leave (a real drop's load is the page's own; a fake drop would
    // leave Chromium mid-drag).
    if (target) {
      [target draggingEntered:d];
      [target draggingUpdated:d];
      [target draggingExited:d];
    }
    After(0.3, ^{
      BOOL pageView =
          target &&
          [NSStringFromClass(target.class) isEqual:@"WebContentsViewCocoa"] &&
          [target.registeredDraggedTypes
              containsObject:NSPasteboardTypeFileURL];
      BOOL notOurs =
          target &&
          target.window !=
              w.window; // the page's own child window, above NotArc's card
      BOOL sameTab = [w shownItem] == t && sp.unpinned.children.count == tabs;
      std::printf(
          "SELFTEST-FILEONPAGE target=%d pageView=%d notOurs=%d noNewTab=%d\n",
          target != nil, pageView, notOurs, sameTab);
      if (!pageView)
        std::printf("SELFTEST-FILEONPAGE-DEBUG view=%s\n",
                    target ? object_getClassName(target) : "-");
      std::fflush(stdout);
      [w showItem:t];
      [w closeCurrentTab];
      done();
    });
  });
}

// SELFTEST-TABOUT (arc-parity 6, "Drag a tab out of the window to make a new
// window"). Arc (shots/arc/6/tab-out-of-window-*, arcvm/sec6c.json): a sidebar
// tab dropped outside the window opens a new window, the same size and
// cascaded, showing that tab; the old window no longer shows it. Dropped back
// over a window (a cancel), nothing opens.
static void RunTabOutCheck(MainWindowController *w, void (^done)(void)) {
  ArcSpace *sp = w.currentSpace;
  [w openInNewTab:@"https://example.com/tab-out-a"];
  ArcItem *a = [w shownItem];
  [w openInNewTab:@"https://example.com/tab-out-b"];
  ArcItem *b = [w shownItem];
  [w showItem:a];
  After(0.4, ^{
    NSUInteger before = [MainWindowController openWindowCount];
    NSRect wf = w.window.frame;
    MainWindowController *none =
        [w tabDragEndedOutside:a
                 atScreenPoint:NSMakePoint(NSMidX(wf), NSMidY(wf))];
    BOOL cancelOver =
        none == nil && [MainWindowController openWindowCount] == before;
    NSRect screen = w.window.screen.frame;
    NSPoint outside = NSMakePoint(NSMaxX(wf) + 40, NSMidY(wf));
    for (NSWindow *win in NSApp.windows)
      if (win.isVisible && NSPointInRect(outside, win.frame))
        outside = NSMakePoint(NSMinX(screen) + 2, NSMinY(screen) + 2);
    MainWindowController *nw = [w tabDragEndedOutside:a atScreenPoint:outside];
    After(0.6, ^{
      BOOL opened =
          nw != nil && [MainWindowController openWindowCount] == before + 1;
      BOOL showsIt = opened && [nw shownItem] == a;
      NSRect nf = nw.window.frame;
      BOOL sameSize = opened && NSEqualSizes(nf.size, wf.size);
      // Offset from the first; a window that already fills the screen (CI's
      // small one) can't move, as in Arc.
      NSRect vis = (w.window.screen ?: NSScreen.mainScreen).visibleFrame;
      BOOL fills =
          NSWidth(wf) + 28 > NSWidth(vis) || NSHeight(wf) + 28 > NSHeight(vis);
      BOOL cascaded = opened && (!NSEqualPoints(nf.origin, wf.origin) || fills);
      BOOL leftOld = [w shownItem] != a;
      BOOL stillListed =
          [sp.unpinned.children containsObject:a]; // one shared sidebar (#39)
      std::printf("SELFTEST-TABOUT cancelOver=%d opened=%d showsIt=%d "
                  "sameSize=%d cascaded=%d leftOld=%d listed=%d\n",
                  cancelOver, opened, showsIt, sameSize, cascaded, leftOld,
                  stillListed);
      if (!cascaded)
        std::printf("SELFTEST-TABOUT-DEBUG old=%s new=%s screen=%s\n",
                    NSStringFromRect(wf).UTF8String,
                    NSStringFromRect(nf).UTF8String,
                    NSStringFromRect(w.window.screen.frame).UTF8String);
      std::fflush(stdout);
      [nw.window performClose:nil];
      After(0.3, ^{
        [w showItem:a];
        [w closeCurrentTab];
        [w showItem:b];
        [w closeCurrentTab];
        done();
      });
    });
  });
}

// SELFTEST-SPLITGAP (arc-parity 6, "Drag split panes to reorder, drag
// dividers"). Arc (arcvm/sec6c.json, shots/arc/6/split-divider-drag-*): two
// panes 516 + 10 + 516 pt; the 10 pt gap is the divider; dragging it 150 pt to
// the left resizes live (516 -> 373 / 659), the gap staying 10. gap /
// dividerFillsGap / live / sumKept / gapKept.
static void RunSplitGapCheck(MainWindowController *w, void (^done)(void)) {
  [w openInNewTab:@"https://example.com/split-gap-a"];
  After(0.6, ^{
    [w openInSplit:@"https://example.com/split-gap-b" horizontal:NO];
    After(0.8, ^{
      NSArray<NSValue *> *f = [w paneFrames];
      NSArray<NSView *> *dv = [w valueForKey:@"_dividers"];
      NSView *d = dv.firstObject;
      BOOL two = f.count == 2;
      NSRect a = two ? f[0].rectValue : NSZeroRect,
             b = two ? f[1].rectValue : NSZeroRect;
      BOOL gap = two && NSMinX(b) - NSMaxX(a) == 10;
      BOOL fills = d && NSWidth(d.frame) == 10 && NSMinX(d.frame) == NSMaxX(a);
      // Drag it 150 pt left, as the pointer would.
      NSWindow *win = d.window;
      NSPoint mid =
          [d convertPoint:NSMakePoint(NSMidX(d.bounds), NSMidY(d.bounds))
                   toView:nil];
      NSPoint to = NSMakePoint(mid.x - 150, mid.y);
      auto ev = ^NSEvent *(NSEventType t, NSPoint at) {
        return
            [NSEvent mouseEventWithType:t
                               location:at
                          modifierFlags:0
                              timestamp:NSProcessInfo.processInfo.systemUptime
                           windowNumber:win.windowNumber
                                context:nil
                            eventNumber:0
                             clickCount:1
                               pressure:1];
      };
      [d mouseDown:ev(NSEventTypeLeftMouseDown, mid)];
      [d mouseDragged:ev(NSEventTypeLeftMouseDragged, to)];
      NSArray<NSValue *> *g = [w paneFrames]; // before mouse-up: live
      [d mouseUp:ev(NSEventTypeLeftMouseUp, to)];
      NSRect a2 = g.count == 2 ? g[0].rectValue : NSZeroRect,
             b2 = g.count == 2 ? g[1].rectValue : NSZeroRect;
      BOOL live = fabs((NSWidth(a) - NSWidth(a2)) - 150) <= 2;
      BOOL sumKept =
          fabs((NSWidth(a2) + NSWidth(b2)) - (NSWidth(a) + NSWidth(b))) <= 1;
      BOOL gapKept = NSMinX(b2) - NSMaxX(a2) == 10;
      std::printf("SELFTEST-SPLITGAP gap=%d dividerFillsGap=%d live=%d "
                  "sumKept=%d gapKept=%d\n",
                  gap, fills, live, sumKept, gapKept);
      if (!gap || !fills || !live)
        std::printf(
            "SELFTEST-SPLITGAP-DEBUG a=%s b=%s d=%s a2=%s b2=%s\n",
            NSStringFromRect(a).UTF8String, NSStringFromRect(b).UTF8String,
            NSStringFromRect(d.frame).UTF8String,
            NSStringFromRect(a2).UTF8String, NSStringFromRect(b2).UTF8String);
      std::fflush(stdout);
      [w closeSplitPane:nil];
      [w closeCurrentTab];
      done();
    });
  });
}

// SELFTEST-SPACEEDIT (arc-parity 4, "Rename / delete Space, confirmation"). Arc
// renames a Space in place: its title turns into a field with the name
// selected; Return keeps the new name, Escape puts the old one back. Deleting
// asks first in Arc's words (Arc 1.x strings): "Delete your <name> Space?" /
// "This will archive all the tabs and folders inside it." with Delete
// (destructive) and Cancel; the Space's tabs go to the Archive.
// The numbers in a "key=value key=value" description.
static double PaneVal(NSString *d, NSString *key) {
  NSRange r = [d rangeOfString:[@" " stringByAppendingString:[key stringByAppendingString:@"="]]];
  return r.location == NSNotFound ? -999 : [[d substringFromIndex:NSMaxRange(r)] doubleValue];
}

// SELFTEST-PANECHROME (arc-parity 10, "Pane chrome"). Arc 1.177
// (shots/arc/10/pane-focus-{left,right}-*): the focused pane has a 2 pt
// outline in the Space's colour inside its edges, following the card's
// corners; the other pane has none, and the outline moves with the focus.
// The panes are separate cards: the 10 pt gap shows the window behind them
// (no card fill in it), with a 2x24 grip centred in it. No header on a pane.
// outline / moves / gap / grip / single (one pane: no outline, the card's
// fill back).
static void RunPaneChromeCheck(MainWindowController *w, void (^done)(void)) {
  [w openInNewTab:@"https://example.com/pane-chrome-a"];
  After(0.6, ^{
    [w openInSplit:@"https://example.com/pane-chrome-b" horizontal:NO];
    After(0.8, ^{
      [w focusPreviousPane:nil];
      NSString *first = [w paneChromeForTest];
      [w focusNextPane:nil];
      NSString *second = [w paneChromeForTest];
      BOOL outline = PaneVal(first, @"panes") == 2 &&
                     PaneVal(first, @"outline") == 1 &&
                     PaneVal(first, @"width") == 2 &&
                     PaneVal(first, @"accent") == 1 &&
                     PaneVal(first, @"onPane") == 1 &&
                     PaneVal(first, @"radius") == PaneVal(first, @"card");
      BOOL moves = PaneVal(first, @"focus") == 0 &&
                   PaneVal(second, @"focus") == 1 &&
                   PaneVal(second, @"onPane") == 1;
      BOOL gap = PaneVal(first, @"gapFill") == 0 &&
                 PaneVal(first, @"paneCorners") == PaneVal(first, @"card");
      BOOL grip = PaneVal(first, @"gripW") == 2 &&
                  PaneVal(first, @"gripH") == 24 &&
                  PaneVal(first, @"gripCentred") == 1 &&
                  PaneVal(first, @"gripAlpha") >= 0.15 &&
                  PaneVal(first, @"gripAlpha") <= 0.25;
      [w closeSplitPane:nil];
      After(0.3, ^{
        NSString *one = [w paneChromeForTest];
        BOOL single = PaneVal(one, @"outline") == 0 &&
                      PaneVal(one, @"gapFill") > 0;
        std::printf("SELFTEST-PANECHROME outline=%d moves=%d gap=%d grip=%d "
                    "single=%d\n",
                    outline, moves, gap, grip, single);
        if (!outline || !moves || !gap || !grip || !single)
          std::printf("SELFTEST-PANECHROME-DEBUG first=%s second=%s one=%s\n",
                      first.UTF8String, second.UTF8String, one.UTF8String);
        std::fflush(stdout);
        [w closeCurrentTab];
        done();
      });
    });
  });
}

@interface NSView (SpaceReorderForTest)
- (void)beginReorderOf:(NSButton *)dot;
- (void)reorderMovedTo:(CGFloat)x;
- (void)endReorder;
@end

static void RunSpaceEditCheck(MainWindowController *w, void (^done)(void)) {
  ArcSpace *start = w.currentSpace;
  ArcSpace *sp = [w createSpaceNamed:@"Edit Me"];
  [w switchToSpace:sp];
  After(0.4, ^{
    [w renameCurrentSpace:nil];
    NSTextView *ed = [w spaceTitleEditorForTest];
    BOOL inPlace = [w spaceTitleEditingForTest];
    BOOL caretAtStart = ed && ed.selectedRange.location == 0 &&
                        ed.selectedRange.length == 0 &&
                        [ed.string isEqual:@"Edit Me"];
    BOOL doneShown = [w spaceTitleDoneForTest] != nil &&
                     [[w spaceTitleDoneForTest].title isEqual:@"Done"];
    BOOL filled = [w spaceTitleFillAlphaForTest] > 0.04;
    [ed setString:@"Renamed Here"];
    [[w spaceTitleDoneForTest]
        performClick:nil]; // Arc's Done keeps it, as Return does
    BOOL kept = [sp.title isEqual:@"Renamed Here"] &&
                ![w spaceTitleEditingForTest] &&
                [[w spaceHeaderText] hasSuffix:@"Renamed Here"];
    [w renameCurrentSpace:nil];
    NSTextView *ed2 = [w spaceTitleEditorForTest];
    [ed2 setString:@"Not This Either"];
    [ed2 doCommandBySelector:@selector(cancelOperation:)];
    BOOL escapedOnce = [sp.title isEqual:@"Renamed Here"];
    [w renameCurrentSpace:nil];
    NSTextView *ed3 = [w spaceTitleEditorForTest];
    [ed3 setString:@"Renamed Here"];
    [ed3 insertNewline:nil]; // Return keeps it
    BOOL escaped = escapedOnce && [sp.title isEqual:@"Renamed Here"] &&
                   ![w spaceTitleEditingForTest] &&
                   [[w spaceHeaderText] hasSuffix:@"Renamed Here"];
    ArcAlert *alert = [w deleteSpaceAlert:sp];
    BOOL words =
        [alert.messageText
            isEqual:@"Delete your \u201cRenamed Here\u201d Space?"] &&
        [alert.informativeText
            isEqual:@"This will archive all the tabs and folders inside it."];
    BOOL buttons = alert.buttons.count == 2 &&
                   [alert.buttons[0].title isEqual:@"Delete"] &&
                   alert.buttons[0].hasDestructiveAction &&
                   [alert.buttons[1].title isEqual:@"Cancel"];
    [w openInNewTab:@"https://example.com/space-edit-archived"];
    After(0.3, ^{
      NSUInteger before = w.spaces.count;
      BOOL deleted = [w deleteSpace:sp] && w.spaces.count == before - 1 &&
                     ![w.spaces containsObject:sp];
      BOOL archived = NO;
      for (ArchivedTab *a in [w archivedTabs])
        if ([a.url hasPrefix:@"https://example.com/space-edit-archived"] &&
            [a.reason isEqual:@"spaceDeleted"])
          archived = YES;
      std::printf("SELFTEST-SPACEEDIT inPlace=%d caretAtStart=%d done=%d "
                  "filled=%d kept=%d "
                  "escaped=%d words=%d buttons=%d deleted=%d "
                  "archived=%d\n",
                  inPlace, caretAtStart, doneShown, filled, kept, escaped,
                  words, buttons, deleted, archived);
      std::fflush(stdout);
      if ([w.spaces containsObject:start])
        [w switchToSpace:start];
      done();
    });
  });
}

// SELFTEST-SPACEREORDER (arc-parity 4, "Reorder Spaces (drag in switcher, Move
// Up/Down)"). Arc: a Space icon dragged sideways along the switcher follows the
// pointer, the other icons slide to make room, and it lands in the open slot;
// the current Space stays current. A press without a drag still switches Space.
// Move Up/Down stay in the Spaces menu. live / follows / moved / currentKept
// (driven step by step), eventDrag / click (real mouse events through the
// icon).
static void RunSpaceReorderCheck(MainWindowController *w, void (^done)(void)) {
  ArcSpace *start = w.currentSpace;
  ArcSpace *a = [w createSpaceNamed:@"Reorder A"];
  ArcSpace *b = [w createSpaceNamed:@"Reorder B"];
  [w switchToSpace:start];
  After(0.4, ^{
    NSView *bar = [w spaceIconsViewForTest];
    NSUInteger n = w.spaces.count;
    NSUInteger ia = [w.spaces indexOfObject:a];
    NSButton *dotA = nil, *dotLast = nil;
    for (NSButton *d in bar.subviews) {
      if (d.tag == (NSInteger)ia)
        dotA = d;
      if (d.tag == (NSInteger)n - 1)
        dotLast = d;
    }
    BOOL isDot = [dotA isKindOfClass:NSClassFromString(@"SpaceDotButton")];
    NSRect lastBefore = dotLast.frame;
    // Drag A onto the first slot, step by step.
    CGFloat firstX = 0;
    for (NSButton *d in bar.subviews)
      if (d.tag == 0)
        firstX = NSMidX(d.frame);
    NSRect firstFrame = NSZeroRect;
    for (NSButton *d in bar.subviews)
      if (d.tag == 0)
        firstFrame = d.frame;
    [(id)bar beginReorderOf:dotA];
    [(id)bar reorderMovedTo:firstX + 1];
    After(0.35, ^{
      BOOL follows = fabs(NSMidX(dotA.frame) - (firstX + 1)) <= 1;
      NSButton *dot0 = nil;
      for (NSButton *d in bar.subviews)
        if (d.tag == 0)
          dot0 = d;
      BOOL live =
          NSMinX(dot0.frame) >
          NSMinX(firstFrame) + 2; // the first icon slid right to make room
      [(id)bar endReorder];
      BOOL moved = [w.spaces indexOfObject:a] == 0 && w.spaces.count == n;
      BOOL currentKept = w.currentSpace == start;
      (void)lastBefore;
      // Now with real mouse events: drag A (first) back to the last slot.
      NSButton *nowA = nil, *nowLast = nil;
      for (NSButton *d in bar.subviews) {
        if (d.tag == 0)
          nowA = d;
        if (d.tag == (NSInteger)n - 1)
          nowLast = d;
      }
      NSWindow *win = bar.window;
      NSPoint from =
          [bar convertPoint:NSMakePoint(NSMidX(nowA.frame), NSMidY(nowA.frame))
                     toView:nil];
      NSPoint to = [bar
          convertPoint:NSMakePoint(NSMidX(nowLast.frame), NSMidY(nowLast.frame))
                toView:nil];
      NSEvent * (^ev)(NSEventType, NSPoint) =
          ^NSEvent *(NSEventType type, NSPoint at) {
            return [NSEvent
                mouseEventWithType:type
                          location:at
                     modifierFlags:0
                         timestamp:NSProcessInfo.processInfo.systemUptime
                      windowNumber:win.windowNumber
                           context:nil
                       eventNumber:0
                        clickCount:1
                          pressure:1];
          };
      [NSApp postEvent:ev(NSEventTypeLeftMouseDragged,
                          NSMakePoint(from.x + 10, from.y))
               atStart:NO];
      [NSApp postEvent:ev(NSEventTypeLeftMouseDragged, to) atStart:NO];
      [NSApp postEvent:ev(NSEventTypeLeftMouseUp, to) atStart:NO];
      [nowA mouseDown:ev(NSEventTypeLeftMouseDown, from)];
      BOOL eventDrag = [w.spaces indexOfObject:a] == n - 1;
      // A plain press on B's icon switches to B.
      NSButton *dotB = nil;
      for (NSButton *d in bar.subviews)
        if (d.tag == (NSInteger)[w.spaces indexOfObject:b])
          dotB = d;
      NSPoint pb =
          [bar convertPoint:NSMakePoint(NSMidX(dotB.frame), NSMidY(dotB.frame))
                     toView:nil];
      [NSApp postEvent:ev(NSEventTypeLeftMouseUp, pb) atStart:NO];
      [dotB mouseDown:ev(NSEventTypeLeftMouseDown, pb)];
      After(0.4, ^{
        BOOL click = w.currentSpace == b;
        std::printf("SELFTEST-SPACEREORDER isDot=%d live=%d follows=%d "
                    "moved=%d currentKept=%d eventDrag=%d click=%d\n",
                    isDot, live, follows, moved, currentKept, eventDrag, click);
        std::fflush(stdout);
        [w switchToSpace:start];
        [w deleteSpace:a];
        [w deleteSpace:b];
        done();
      });
    });
  });
}

// SELFTEST-PEEKLINKS (arc-parity 12, "Which links open in Peek"). Arc's own
// rules (its Links settings): "Open a Peek window when clicking on links to
// other sites. Note: This only affects Favorites and Pinned tabs" and "Open a
// Peek window when clicking on links with Shift held" (any tab). So: a Favorite
// or Pinned tab leaving its site peeks, the same site stays in the tab, a Today
// tab never peeks on its own; Shift-click peeks from any tab; each setting off
// turns its rule off (Shift-click then opens a tab).
static void RunPeekLinksCheck(MainWindowController *w, void (^done)(void)) {
  ArcSpace *sp = w.currentSpace;
  [w openInNewTab:@"https://example.com/peek-fav"];
  ArcItem *fav = [w shownItem];
  [w moveItemToFavorites:fav];
  [w openInNewTab:@"https://example.org/peek-pinned"];
  ArcItem *pin = [w shownItem];
  [w togglePin:nil];
  [w openInNewTab:@"https://example.net/peek-today"];
  ArcItem *today = [w shownItem];
  After(1.0, ^{
    NSString *other = @"https://en.wikipedia.org/wiki/Peek";
    BOOL isFav = [sp.favorites.children containsObject:fav];
    BOOL isPin = NO;
    for (ArcItem *i in sp.pinned.children)
      if (i == pin)
        isPin = YES;
    BOOL favOther = [w shouldPeekFromItem:fav toURL:other];
    BOOL favSame = ![w shouldPeekFromItem:fav
                                    toURL:@"https://www.example.com/elsewhere"];
    BOOL pinOther = [w shouldPeekFromItem:pin toURL:other];
    BOOL todayNo = ![w shouldPeekFromItem:today toURL:other];
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d setVolatileDomain:@{
      kSettingPeekPinnedLinks : @NO
    }
                 forName:NSArgumentDomain];
    BOOL pinOff = ![w shouldPeekFromItem:pin toURL:other] &&
                  ![w shouldPeekFromItem:fav toURL:other];
    [d setVolatileDomain:@{} forName:NSArgumentDomain];
    [w showItem:today];
    BOOL shiftHandled = [w handleOpenURL:@"https://example.net/peek-shift"
                             fromBrowser:today.browserId
                             disposition:CEF_WOD_NEW_WINDOW
                             userGesture:YES];
    After(0.6, ^{
      BOOL shiftPeeks = shiftHandled && [w isPeeking];
      [w closePeek];
      After(0.4, ^{
        [d setVolatileDomain:@{
          kSettingPeekShiftClick : @NO
        }
                     forName:NSArgumentDomain];
        NSUInteger tabs = sp.unpinned.children.count;
        BOOL h2 = [w handleOpenURL:@"https://example.net/peek-shift-off"
                       fromBrowser:today.browserId
                       disposition:CEF_WOD_NEW_WINDOW
                       userGesture:YES];
        [d setVolatileDomain:@{} forName:NSArgumentDomain];
        After(0.6, ^{
          BOOL shiftOff =
              h2 && ![w isPeeking] && sp.unpinned.children.count == tabs + 1;
          std::printf("SELFTEST-PEEKLINKS setup=%d favOther=%d favSame=%d "
                      "pinOther=%d todayNo=%d pinOff=%d "
                      "shiftPeeks=%d shiftOff=%d\n",
                      isFav && isPin, favOther, favSame, pinOther, todayNo,
                      pinOff, shiftPeeks, shiftOff);
          std::fflush(stdout);
          for (ArcItem *t in [sp.unpinned.children copy])
            if ([t.url hasPrefix:@"https://example.net/peek-shift"]) {
              [w showItem:t];
              [w closeCurrentTab];
            }
          [w removeItemFromFavorites:fav pinned:NO];
          [w showItem:pin];
          [w togglePin:nil]; // back to Today, then closed below
          for (ArcItem *t in @[ fav, pin, today ]) {
            [w showItem:t];
            if ([w shownItem] == t)
              [w closeCurrentTab];
          }
          done();
        });
      });
    });
  });
}

// SELFTEST-SPACESLIDE (arc-parity 4, "Space switch slide animation (keyboard,
// click, two-finger swipe)"). Arc (shots/arc/4/space-slide-ctrl{1,2}-*, frames
// at 0.1 s): the Space title and its tab list slide sideways together, an
// earlier Space comes in from the left and a later one from the right; the
// Favorites, the address pill and the Space icons at the bottom stay put. The
// same slide runs for Ctrl+number (the menu's key), a click on a Space icon and
// a two-finger swipe across the sidebar.
static void RunSpaceSlideCheck(MainWindowController *w, void (^done)(void)) {
  ArcSpace *start = w.currentSpace;
  ArcSpace *made = nil;
  if (w.spaces.count < 2)
    made = [w createSpaceNamed:@"Slide"];
  [w selectSpaceAtIndex:0];
  After(0.6, ^{
    BOOL reduce =
        NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    NSString *want1 = reduce ? @"none" : @"right",
             *want0 = reduce ? @"none" : @"left";
    // Keyboard: Ctrl+2 then Ctrl+1, through the menu items that own the keys.
    NSMenuItem *k2 = TabsMenuItemForKey(NSApp.mainMenu, @"2",
                                        NSEventModifierFlagControl),
               *k1 = TabsMenuItemForKey(NSApp.mainMenu, @"1",
                                        NSEventModifierFlagControl);
    BOOL keys = NO;
    if (k2 && k1) {
      [NSApp sendAction:k2.action to:w from:k2];
      BOOL fwd =
          w.currentSpace == w.spaces[1] && [w.lastSpaceSlide isEqual:want1];
      // Mid-slide, the header and the list carry the slide; Favorites and the
      // Space icons don't.
      NSView *fav = [w favoritesGridView], *icons = [w spaceIconsViewForTest];
      BOOL listMoves = reduce || [w.spaceSwitchMotion hasPrefix:@"push=1"];
      BOOL staysPut =
          (!fav.layer || ![fav.layer animationForKey:@"spaceSlide"]) &&
          (!icons.layer || ![icons.layer animationForKey:@"spaceSlide"]);
      [NSApp sendAction:k1.action to:w from:k1];
      BOOL back =
          w.currentSpace == w.spaces[0] && [w.lastSpaceSlide isEqual:want0];
      keys = fwd && back && listMoves && staysPut;
      if (!keys)
        std::printf("SELFTEST-SPACESLIDE-DEBUG fwd=%d back=%d list=%d put=%d\n",
                    fwd, back, listMoves, staysPut);
    }
    // Click: a Space icon.
    NSView *bar = [w spaceIconsViewForTest];
    NSButton *icon1 = nil, *icon0 = nil;
    for (NSButton *b in bar.subviews) {
      if (b.tag == 1)
        icon1 = b;
      if (b.tag == 0)
        icon0 = b;
    }
    [icon1 sendAction:icon1.action to:icon1.target];
    BOOL clickFwd =
        w.currentSpace == w.spaces[1] && [w.lastSpaceSlide isEqual:want1];
    [icon0 sendAction:icon0.action to:icon0.target];
    BOOL click = clickFwd && w.currentSpace == w.spaces[0] &&
                 [w.lastSpaceSlide isEqual:want0];
    // Two-finger swipe: fingers left go to the next Space, right to the
    // previous; no wraparound.
    BOOL swipeFwd = [w swipeSpacesBy:1] && [w.lastSpaceSlide isEqual:want1];
    BOOL swipeBack = [w swipeSpacesBy:-1] && [w.lastSpaceSlide isEqual:want0];
    BOOL endStop = ![w swipeSpacesBy:-1];
    BOOL swipe = swipeFwd && swipeBack && endStop;
    std::printf("SELFTEST-SPACESLIDE keys=%d click=%d swipe=%d\n", keys, click,
                swipe);
    std::fflush(stdout);
    if (made)
      [w deleteSpace:made];
    if ([w.spaces containsObject:start])
      [w switchToSpace:start];
    done();
  });
}

// SELFTEST-SPACEICON (arc-parity 4, "Space icon picker (emoji and icons)"). Arc
// (shots/arc/4/icon-picker-*): Change Space Icon opens a popover under the
// Space's icon with "Emoji" and "Icon" (the chosen one a blue capsule) and a
// trash button, over a 6-column grid of 31 pt cells; picking sets the Space's
// icon at once (title and switcher), the trash removes it, and it's saved.
static void RunSpaceIconCheck(MainWindowController *w, void (^done)(void)) {
  ArcSpace *start = w.currentSpace;
  NSMutableString *phase = [NSMutableString string];
  CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
  __block CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
  void (^mark)(NSString *) = ^(NSString *n) {
    CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();
    [phase appendFormat:@" %@=%.2f", n, t - t0];
    t0 = t;
  };
  ArcSpace *sp = [w createSpaceNamed:@"Icon Space"];
  [w switchToSpace:sp];
  mark(@"create");
  After(0.1, ^{
    mark(@"wait1");
    [w changeSpaceIcon:nil];
    mark(@"open");
    WhenReady(
        0.4,
        ^BOOL {
          return [w spaceIconPickerForTest]
              .contentViewController.view.window.isVisible;
        },
        ^{
          mark(@"wait2");
          NSPopover *pop = [w spaceIconPickerForTest];
          id picker = pop.contentViewController;
          BOOL shown =
              pop != nil &&
              [picker isKindOfClass:NSClassFromString(@"SpaceIconPicker")];
          NSButton *emojiB = shown ? [picker valueForKey:@"emojiButton"] : nil;
          NSButton *iconB = shown ? [picker valueForKey:@"iconButton"] : nil;
          NSButton *trash = shown ? [picker valueForKey:@"trashButton"] : nil;
          BOOL tabs = [emojiB.title isEqual:@"Emoji"] &&
                      [iconB.title isEqual:@"Icon"] && trash != nil &&
                      ![[picker valueForKey:@"emojiTab"]
                          boolValue]; // no icon yet: Arc opens on Icon
          NSArray<NSButton *> *cells =
              shown ? [picker valueForKey:@"cells"] : @[];
          NSMutableSet *xs = [NSMutableSet set];
          BOOL sized = cells.count >= 42;
          for (NSButton *c in cells) {
            [xs addObject:@(NSMinX(c.frame))];
            sized = sized && NSWidth(c.frame) == 31 && NSHeight(c.frame) == 31;
          }
          BOOL grid = xs.count == 6 && sized;
          // Under the Space's title, at its start.
          NSRect hdr = [w.window
              convertRectToScreen:[[w spaceHeaderViewForTest]
                                      convertRect:[w spaceHeaderViewForTest]
                                                      .bounds
                                           toView:nil]];
          NSRect pw = pop.contentViewController.view.window.frame;
          BOOL anchored = shown && NSMaxY(pw) <= NSMinY(hdr) + 2 &&
                          NSMinX(pw) < NSMinX(hdr) + 40;
          if (!anchored)
            std::printf("SELFTEST-SPACEICON-DEBUG header=%s popover=%s\n",
                        NSStringFromRect(hdr).UTF8String,
                        NSStringFromRect(pw).UTF8String);
          NSButton *heart = nil;
          for (NSButton *c in cells)
            if ([c.identifier isEqual:@"heart.fill"])
              heart = c;
          mark(@"look");
          [NSApp sendAction:heart.action to:heart.target from:heart];
          mark(@"pickSymbol");
          // The icon shows beside the Space's name (Arc 1.177: in the chevron's place, SPACETITLE).
          BOOL inTitle = [w spaceHeaderShowsIconForTest];
          NSButton *dot = nil;
          for (NSButton *d in [w spaceIconsViewForTest].subviews)
            if (d.tag == (NSInteger)[w.spaces indexOfObject:sp])
              dot = d;
          BOOL symbol = [sp.iconSymbol isEqual:@"heart.fill"] &&
                        !sp.iconEmoji && inTitle &&
                        [dot.cell.representedObject isEqual:@"heart.fill"] &&
                        dot.image != nil;
          mark(@"symbolCheck");
          [NSApp sendAction:emojiB.action to:emojiB.target from:emojiB];
          mark(@"emojiTab");
          NSArray<NSButton *> *ecells = [picker valueForKey:@"cells"];
          NSButton *rocket = nil;
          for (NSButton *c in ecells)
            if ([c.identifier isEqual:@"🚀"])
              rocket = c;
          [NSApp sendAction:rocket.action to:rocket.target from:rocket];
          mark(@"pickEmoji");
          BOOL emoji = [[picker valueForKey:@"emojiTab"] boolValue] &&
                       [sp.iconEmoji isEqual:@"🚀"] && !sp.iconSymbol &&
                       [[w spaceHeaderText] hasPrefix:@"🚀"];
          [NSApp sendAction:iconB.action to:iconB.target from:iconB];
          mark(@"iconTab");
          for (NSButton *c in [[picker valueForKey:@"cells"] copy])
            if ([c.identifier isEqual:@"star.fill"])
              [NSApp sendAction:c.action to:c.target from:c];
          NSString *tmp = [NSTemporaryDirectory()
              stringByAppendingPathComponent:@"notarc-spaceicon-test.json"];
          SidebarStoreSave(@[ sp ], sp.spaceID, tmp, nil);
          ArcSpace *back = SidebarStoreLoad(tmp, nil, nil).firstObject;
          [NSFileManager.defaultManager removeItemAtPath:tmp error:nil];
          mark(@"save");
          BOOL saved =
              [back.iconSymbol isEqual:@"star.fill"] && !back.iconEmoji;
          [NSApp sendAction:trash.action to:trash.target from:trash];
          BOOL removed = !sp.iconSymbol && !sp.iconEmoji &&
                         [[w spaceHeaderText] isEqual:@"Icon Space"];
          mark(@"trash");
          [pop close];
          mark(@"close");
          std::printf("SELFTEST-SPACEICON shown=%d tabs=%d grid=%d anchored=%d "
                      "symbol=%d emoji=%d saved=%d removed=%d\n",
                      shown, tabs, grid, anchored, symbol, emoji, saved,
                      removed);
          std::fflush(stdout);
          [w deleteSpace:sp];
          mark(@"delete");
          if ([w.spaces containsObject:start])
            [w switchToSpace:start];
          mark(@"back");
          if (CFAbsoluteTimeGetCurrent() - began >
              2) // slow (CI took 14.9 s once): where it went
            std::printf("SELFTEST-SPACEICON-DEBUG secs%s\n", phase.UTF8String);
          done();
        });
  });
}

// SELFTEST-THEMEEDITOR (arc-parity 4, "Theme editor (colors, gradient,
// intensity, light/dark)"). Arc's layout (shots/arc/4/theme-editor-*): a 356 x
// 506 popover; the dotted pad fills its top 8 pt in, with automatic / light /
// dark centred at the pad's top (the chosen one outlined), "Tap to pick a color
// for this space" while there's no colour, - and + centred at the pad's bottom;
// nine 24 pt swatches in a row under it between < and >; the intensity wave
// bottom-left and the grain dial bottom-right. What the controls do is
// SELFTEST-THEMEPICKER's.
static void RunThemeEditorCheck(MainWindowController *w, void (^done)(void)) {
  ArcSpace *sp = w.currentSpace;
  NSArray *ownColors = sp.themeColors;
  double ownIntensity = sp.themeIntensity;
  [w setTheme:nil intensity:0.5 forSpace:sp];
  [w editThemeColor:nil];
  WhenReady(
      0.4,
      ^BOOL {
        return w.themePickerForTest.view.window.isVisible;
      },
      ^{
        ThemePickerController *tp = w.themePickerForTest;
        NSDictionary *L = [tp respondsToSelector:@selector(layoutForTest)]
                              ? [tp layoutForTest]
                              : nil;
        NSSize sz = [L[@"size"] sizeValue];
        NSRect pad = [L[@"pad"] rectValue];
        NSArray<NSValue *> *modes = L[@"modes"];
        BOOL size = sz.width == 356 && sz.height == 506;
        BOOL padOK = NSMinX(pad) == 8 && NSMaxY(pad) == sz.height - 8 &&
                     NSWidth(pad) == 340 && NSHeight(pad) >= 330;
        BOOL modesOK = modes.count == 3 &&
                       fabs(NSMidX(modes[1].rectValue) - sz.width / 2) <= 1 &&
                       NSMinY(modes[0].rectValue) > NSMaxY(pad) - 70 &&
                       NSMaxY(modes[0].rectValue) < NSMaxY(pad) &&
                       [L[@"selectedMode"] integerValue] == 0 &&
                       [L[@"modeOutline"] doubleValue] > 0;
        BOOL hint = [L[@"hint"] boolValue];
        NSRect plus = [L[@"plus"] rectValue], minus = [L[@"minus"] rectValue];
        BOOL plusMinus =
            NSMidX(minus) < sz.width / 2 && NSMidX(plus) > sz.width / 2 &&
            fabs((NSMidX(minus) + NSMidX(plus)) / 2 - sz.width / 2) <= 1 &&
            NSMinY(plus) > NSMinY(pad) && NSMinY(plus) < NSMinY(pad) + 40;
        NSRect s0 = [L[@"swatch"] rectValue], s8 = [L[@"swatchLast"] rectValue];
        BOOL swatches = NSWidth(s0) == 24 && NSMaxY(s0) < NSMinY(pad) &&
                        NSMidX(s0) < 70 && NSMidX(s8) > 286 &&
                        fabs(NSMidY(s0) - NSMidY(s8)) < 1;
        NSRect wave = [L[@"wave"] rectValue], dial = [L[@"dial"] rectValue];
        BOOL bottom =
            NSMaxY(wave) < NSMinY(s0) && NSMaxY(dial) < NSMinY(s0) + 12 &&
            NSMaxX(wave) < NSMinX(dial) && NSMidX(dial) > sz.width * 0.75;
        // Arc opens on its single colours with < dimmed (first page) and the
        // wave greyed, no knob, until a colour is picked.
        BOOL firstPage = [L[@"page"] integerValue] == 0 &&
                         [L[@"firstSwatchColors"] integerValue] == 1 &&
                         ![L[@"prevEnabled"] boolValue] &&
                         [L[@"nextEnabled"] boolValue];
        BOOL waveIdle =
            ![L[@"waveKnob"] boolValue] && [L[@"minusVisible"] boolValue];
        [tp addDot];
        BOOL waveKnob = [[tp layoutForTest][@"waveKnob"] boolValue];
        BOOL hintGoes = ![[tp layoutForTest][@"hint"] boolValue];
        [tp chooseScheme:@"dark"];
        BOOL darkOutlined =
            [[tp layoutForTest][@"selectedMode"] integerValue] == 2;
        [tp chooseScheme:@"auto"];
        while (tp.colors.count)
          [tp removeDot];
        [w closeThemePicker];
        [w setTheme:ownColors intensity:ownIntensity forSpace:sp];
        std::printf("SELFTEST-THEMEEDITOR size=%d pad=%d modes=%d hint=%d "
                    "plusMinus=%d swatches=%d bottom=%d hintGoes=%d "
                    "darkOutlined=%d firstPage=%d waveIdle=%d waveKnob=%d\n",
                    size, padOK, modesOK, hint, plusMinus, swatches, bottom,
                    hintGoes, darkOutlined, firstPage, waveIdle, waveKnob);
        if (!(size && padOK && modesOK && plusMinus && swatches && bottom))
          std::printf("SELFTEST-THEMEEDITOR-DEBUG %s\n",
                      L.description.UTF8String);
        std::fflush(stdout);
        done();
      });
}

// SELFTEST-PROFILESETS (arc-parity 4, "Profiles: create, rename, assign Space;
// per-profile sign-ins"). Arc (shots/arc/4/set-profile-submenu-*): the Space
// menu's "Set Profile ▸" lists each profile with the Space's own ticked, a
// line, then New Profile…; picking a profile moves the Space onto it, and each
// profile keeps its own sign-ins (a cookie set in one isn't seen in another).
// Making and renaming profiles is SELFTEST-PROFILES.
static void RunProfileSetsCheck(MainWindowController *w, void (^done)(void)) {
  ArcSpace *start = w.currentSpace;
  NSString *home = start.profileDirectory;
  ArcSpace *sp = [w createSpaceNamed:@"Profile Space"];
  NSString *prof = [w createProfileNamed:@"Second Profile"];
  NSMenuItem *set = [w profileMenuItem];
  NSArray<NSMenuItem *> *items = set.submenu.itemArray;
  BOOL title = [set.title isEqual:@"Set Profile"] &&
               [w.spaceMenuTitles containsObject:@"Set Profile"];
  NSUInteger nprof = w.profileDirectories.count;
  BOOL rows = items.count == nprof + 2 && items[nprof].isSeparatorItem &&
              [items.lastObject.title isEqual:@"New Profile..."] &&
              items.lastObject.action == @selector(newProfileForSpace:);
  NSInteger ticked = 0;
  for (NSMenuItem *i in items)
    ticked += i.state == NSControlStateValueOn;
  BOOL tick = ticked == 1 &&
              [[items[[w.profileDirectories indexOfObject:home]]
                  valueForKey:@"state"] integerValue] == NSControlStateValueOn;
  NSMenuItem *pick = nil;
  for (NSMenuItem *i in items)
    if ([i.representedObject isEqual:prof])
      pick = i;
  [NSApp sendAction:pick.action to:pick.target from:pick];
  BOOL assigned = [sp.profileDirectory isEqual:prof];
  NSString *url = @"https://example.com/";
  NSString *name =
      [NSString stringWithFormat:@"notarc_profile_%u", arc4random()];
  // The new profile's cookie store starts with its first page; give it a
  // moment, then sign in on one.
  After(0.6, ^{
    [w testSetCookie:name
              forURL:url
             inSpace:sp
                done:^(BOOL ok) {
                  [w testCookieNamesForURL:url
                                   inSpace:sp
                                      done:^(NSArray<NSString *> *mine) {
                                        [w testCookieNamesForURL:url
                                                         inSpace:start
                                                            done:^(NSArray<
                                                                   NSString *>
                                                                       *other) {
                                                              BOOL own =
                                                                  ok &&
                                                                  [mine
                                                                      containsObject:
                                                                          name];
                                                              BOOL separate =
                                                                  own &&
                                                                  ![other
                                                                      containsObject:
                                                                          name];
                                                              std::printf(
                                                                  "SELFTEST-"
                                                                  "PROFILESETS "
                                                                  "title=%d "
                                                                  "rows=%d "
                                                                  "tick=%d "
                                                                  "assigned=%d "
                                                                  "own=%d "
                                                                  "separate=%"
                                                                  "d\n",
                                                                  title, rows,
                                                                  tick,
                                                                  assigned, own,
                                                                  separate);
                                                              std::fflush(
                                                                  stdout);
                                                              [w assignSpace:sp
                                                                   toProfile:
                                                                       home];
                                                              [w deleteSpace:
                                                                      sp];
                                                              if ([w.spaces
                                                                      containsObject:
                                                                          start])
                                                                [w switchToSpace:
                                                                        start];
                                                              done();
                                                            }];
                                      }];
                }];
  });
}

// SELFTEST-SPACEHEADER (arc-parity 4, "Space header show/hide"). Arc
// (shots/arc/4/space-header-hover-*, new-space-created-*): at rest the Space's
// name sits alone at the row's start; on hover the row tints (rounded), a
// chevron fades in at its start, the name moves right past it and "…" shows at
// the end. The chevron (and View > Collapse / Expand Pinned Section) hides and
// shows the Space's pinned tabs; each Space remembers it. View > Hide Space
// Header hides the row.
static NSMenuItem *SpaceHeaderMenuItem(NSMenu *menu, SEL action) {
  for (NSMenuItem *it in menu.itemArray) {
    if (it.action == action)
      return it;
    NSMenuItem *got =
        it.submenu ? SpaceHeaderMenuItem(it.submenu, action) : nil;
    if (got)
      return got;
  }
  return nil;
}
static void RunSpaceHeaderCheck(MainWindowController *w, void (^done)(void)) {
  ArcSpace *start = w.currentSpace;
  ArcSpace *sp = [w createSpaceNamed:@"Header Space"];
  [w switchToSpace:sp];
  [w openInNewTab:@"https://example.com/pinned-header"];
  ArcItem *pin = [w shownItem];
  [w togglePin:nil];
  After(0.5, ^{
    NSDictionary *rest = [w spaceHeaderStateForTest];
    [w setSpaceHeaderHoveredForTest:YES];
    After(0.4, ^{
      NSDictionary *hov = [w spaceHeaderStateForTest];
      BOOL restLook = ![rest[@"tint"] boolValue] &&
                      [rest[@"chevronAlpha"] doubleValue] < 0.05 &&
                      [rest[@"moreAlpha"] doubleValue] < 0.05 &&
                      [rest[@"nameX"] doubleValue] <= 10;
      BOOL hoverLook =
          [hov[@"tint"] boolValue] && [hov[@"tintRadius"] doubleValue] == 8 &&
          [hov[@"chevronAlpha"] doubleValue] > 0.95 &&
          [hov[@"moreAlpha"] doubleValue] > 0.95 &&
          [hov[@"nameX"] doubleValue] >= [rest[@"nameX"] doubleValue] + 24 &&
          [hov[@"chevronMidX"] doubleValue] < [hov[@"nameX"] doubleValue] &&
          [hov[@"chevronMidX"] doubleValue] > 10;
      NSOutlineView *ov = [w valueForKey:@"outline"];
      BOOL shownBefore = [ov rowForItem:pin] >= 0;
      [w clickSpaceHeaderChevronForTest];
      BOOL collapsed =
          sp.pinnedCollapsed && [ov rowForItem:pin] < 0 &&
          [[w spaceHeaderStateForTest][@"chevronDown"] boolValue] == NO;
      // Another Space keeps its own; coming back keeps this one collapsed.
      [w switchToSpace:start];
      BOOL otherOpen = !start.pinnedCollapsed;
      [w switchToSpace:sp];
      BOOL remembered = [ov rowForItem:pin] < 0;
      NSMenuItem *expand =
          SpaceHeaderMenuItem(NSApp.mainMenu, @selector(expandPinnedSection:));
      [NSApp sendAction:@selector(expandPinnedSection:) to:w from:nil];
      BOOL expanded = !sp.pinnedCollapsed && [ov rowForItem:pin] >= 0 &&
                      [[w spaceHeaderStateForTest][@"chevronDown"] boolValue];
      [NSApp sendAction:@selector(collapsePinnedSection:) to:w from:nil];
      BOOL menuCollapse = sp.pinnedCollapsed && [ov rowForItem:pin] < 0;
      [NSApp sendAction:@selector(expandPinnedSection:) to:w from:nil];
      BOOL menu = expand != nil &&
                  SpaceHeaderMenuItem(NSApp.mainMenu,
                                      @selector(collapsePinnedSection:)) != nil;
      [w setSpaceHeaderHoveredForTest:NO];
      BOOL wasShown = [w spaceHeaderShown];
      [NSApp sendAction:@selector(toggleSpaceHeader:) to:w from:nil];
      BOOL hides = wasShown && ![w spaceHeaderShown];
      [NSApp sendAction:@selector(toggleSpaceHeader:) to:w from:nil];
      BOOL shows = [w spaceHeaderShown];
      std::printf("SELFTEST-SPACEHEADER rest=%d hover=%d shown=%d collapsed=%d "
                  "otherOpen=%d remembered=%d expanded=%d "
                  "menuCollapse=%d menu=%d hides=%d shows=%d\n",
                  restLook, hoverLook, shownBefore, collapsed, otherOpen,
                  remembered, expanded, menuCollapse, menu, hides, shows);
      if (!(restLook && hoverLook))
        std::printf("SELFTEST-SPACEHEADER-DEBUG rest=%s hover=%s\n",
                    rest.description.UTF8String, hov.description.UTF8String);
      std::fflush(stdout);
      [w showItem:pin];
      [w togglePin:nil];
      [w deleteSpace:sp];
      if ([w.spaces containsObject:start])
        [w switchToSpace:start];
      done();
    });
  });
}

// SELFTEST-LITTLEDOCK (arc-parity 11, "Close/archive behaviour, Show / Close
// Little Windows"). Arc's Dock menu (its app delegate's strings): New Window,
// New Incognito Window, then, while Little Arc windows are open, Show Little
// Arc Windows ("Makes all Little Arc windows visible") and Close Little Arc
// Windows ("Closes all open Little Arc windows"). NotArc names them Little
// Windows, as its menu bar does. Closing a Little window archives its page
// (reason littleWindow); "Archive Little Arcs after" closes idle ones the same
// way (SELFTEST-SETTINGS).
static void RunLittleDockCheck(MainWindowController *w, void (^done)(void)) {
  [w closeAllLittleWindows:nil];
  id<NSApplicationDelegate> app = NSApp.delegate;
  NSArray * (^titles)(void) = ^NSArray * {
    NSMenu *m = [app respondsToSelector:@selector(applicationDockMenu:)]
                    ? [app applicationDockMenu:NSApp]
                    : nil;
    NSMutableArray *t = [NSMutableArray array];
    for (NSMenuItem *i in m.itemArray)
      [t addObject:i.isSeparatorItem ? @"---" : i.title];
    return t;
  };
  NSArray *none = titles();
  BOOL plain = [none isEqual:@[ @"New Window", @"New Incognito Window" ]];
  NSUInteger archivedBefore = [w archivedTabs].count;
  [w openLittleWindow:@"https://example.com/little-dock-one"];
  [w openLittleWindow:@"https://example.org/little-dock-two"];
  WhenReady(
      1.5,
      ^BOOL {
        return w.littleWindowCount == 2;
      },
      ^{
        NSArray *two = titles();
        BOOL withLittle = [two isEqual:@[
          @"New Window", @"New Incognito Window", @"---",
          @"Show Little Windows", @"Close Little Windows"
        ]];
        NSMenu *m = [app respondsToSelector:@selector(applicationDockMenu:)]
                        ? [app applicationDockMenu:NSApp]
                        : nil;
        NSMenuItem *show = [m itemWithTitle:@"Show Little Windows"],
                   *close = [m itemWithTitle:@"Close Little Windows"];
        BOOL actions =
            show.action == @selector(showAllLittleWindows:) &&
            close.action == @selector(closeAllLittleWindows:) &&
            [m itemWithTitle:@"New Window"].action == @selector(newWindow:) &&
            [m itemWithTitle:@"New Incognito Window"].action ==
                @selector(newIncognitoWindow:);
        [NSApp sendAction:close.action to:close.target from:close];
        WhenReady(
            0.8,
            ^BOOL {
              NSInteger n = 0;
              for (ArchivedTab *t in [w archivedTabs])
                n += [t.url containsString:@"little-dock-"];
              return w.littleWindowCount == 0 && n == 2;
            },
            ^{
              BOOL closed = w.littleWindowCount == 0;
              NSInteger archived = 0;
              for (ArchivedTab *t in [w archivedTabs])
                if ([t.url containsString:@"little-dock-"] &&
                    [t.reason isEqual:@"littleWindow"])
                  ++archived;
              BOOL archivedBoth =
                  archived == 2 && [w archivedTabs].count >= archivedBefore + 2;
              BOOL gone = [titles() isEqual:none];
              std::printf(
                  "SELFTEST-LITTLEDOCK plain=%d withLittle=%d actions=%d "
                  "closed=%d archived=%d gone=%d\n",
                  plain, withLittle, actions, closed, archivedBoth, gone);
              if (!(plain && withLittle))
                std::printf("SELFTEST-LITTLEDOCK-DEBUG none=%s two=%s\n",
                            [none componentsJoinedByString:@"|"].UTF8String,
                            [two componentsJoinedByString:@"|"].UTF8String);
              std::fflush(stdout);
              done();
            });
      });
}

// SELFTEST-LITTLEOPEN (arc-parity 11, "Opens for links from other apps,
// Cmd+Opt+N, from the command bar"). Arc's own strings: File > New Little Arc
// Window ⌥⌘N ("Open Little Arc window for quick searches."), Links settings
// "Open Little Arc when I press ⌥⌘N", "Links from other apps open in Little
// Arc" (Air Traffic Control's default), "Open Little Arc when clicking on links
// with ⌥⌘ held"; the command bar's Shift+Return opens the choice in Little Arc.
// ⌥⌘-click is SELFTEST-LITTLECLICK; the global key is never installed by a test
// run.
static NSMenuItem *LittleOpenMenuItem(NSMenu *menu, SEL action) {
  for (NSMenuItem *it in menu.itemArray) {
    if (it.action == action)
      return it;
    NSMenuItem *got = it.submenu ? LittleOpenMenuItem(it.submenu, action) : nil;
    if (got)
      return got;
  }
  return nil;
}
static void RunLittleOpenCheck(MainWindowController *w, void (^done)(void)) {
  [w closeAllLittleWindows:nil];
  NSMenuItem *mi =
      LittleOpenMenuItem(NSApp.mainMenu, @selector(newLittleWindow:));
  BOOL menu = mi && [mi.keyEquivalent isEqual:@"n"] &&
              mi.keyEquivalentModifierMask ==
                  (NSEventModifierFlagCommand | NSEventModifierFlagOption) &&
              [mi.menu.title isEqual:@"File"];
  // 1. ⌥⌘N: the command bar, for a Little window; a typed address opens there.
  [NSApp sendAction:@selector(newLittleWindow:) to:w from:mi];
  NSTextField *field = [w valueForKey:@"_commandField"];
  BOOL bar = [w commandBarWindow].isVisible;
  field.stringValue = @"https://example.com/little-open-key";
  [w commandBarHandleSelectorForTest:@selector(insertNewline:)];
  WhenReady(
      1.5,
      ^BOOL {
        return w.littleWindowCount == 1;
      },
      ^{
        BOOL fromKey =
            w.littleWindowCount == 1 && ![w commandBarWindow].isVisible;
        // 2. The command bar's empty list offers New Little Window.
        NSArray<NSDictionary *> *empty =
            [w performSelector:@selector(commandSuggestionsFor:)
                    withObject:@""];
        BOOL action = NO;
        for (NSDictionary *s in empty)
          action = action || ([s[@"kind"] isEqual:@"action"] &&
                              [s[@"title"] isEqual:@"New Little Window"]);
        {
          // 3. A link from another app, with Air Traffic Control's default
          // set to Little Arc.
          NSString *path = w.linkRoutingPath;
          NSData *saved = [NSData dataWithContentsOfFile:path];
          LinkRouting *little = [LinkRouting new];
          little.rules = @[];
          little.defaultDestination = @"little";
          [little saveTo:path];
          id migrated = SettingObject(kSettingLinksAsTabsMigrated);
          SettingSetObject(kSettingLinksAsTabsMigrated,
                           @YES); // a choice made in NotArc, kept
          NSUInteger before = w.littleWindowCount;
          [NSApp.delegate
              performSelector:@selector(openExternalURLs:source:)
                   withObject:@[
                     [NSURL
                         URLWithString:@"https://example.org/little-open-app"]
                   ]
                   withObject:@"com.apple.mail"];
          WhenReady(
              1.5,
              ^BOOL {
                return w.littleWindowCount == before + 1;
              },
              ^{
                BOOL fromApp = w.littleWindowCount == before + 1;
                if (saved)
                  [saved writeToFile:path atomically:YES];
                else
                  [[NSFileManager defaultManager] removeItemAtPath:path
                                                             error:nil];
                SettingSetObject(kSettingLinksAsTabsMigrated, migrated);
                BOOL setting =
                    SettingBool(kSettingLittleHotkey) &&
                    SettingBool(kSettingLittleModifierClick); // Arc: both on
                [w closeAllLittleWindows:nil];
                std::printf("SELFTEST-LITTLEOPEN menu=%d bar=%d fromKey=%d "
                            "action=%d fromApp=%d settings=%d\n",
                            menu, bar, fromKey, action, fromApp, setting);
                std::fflush(stdout);
                done();
              });
        }
      });
}

// SELFTEST-TABUNREAD (arc-parity 3, "Tab row: renamed tab title, unread badge"). Arc 1.177
// (shots/arc/3/tab-unread-title-*): a tab whose page title carries an unread
// count ("(3) Inbox") shows that title as is, with no badge on its row (Arc's
// count badges are for Favorites and pinned apps). title: the row reads
// "(3) Inbox"; noBadge: nothing but the icon, title and x is shown on it.
static void RunTabUnreadCheck(MainWindowController *w, void (^done)(void)) {
  BrowserClient::SetTestResponse(
      "https://unread.example/",
      "<html><head><title>(3) Inbox</title></head><body>u</body></html>");
  [w openInNewTab:@"https://unread.example/inbox"];
  ArcItem *t = [w shownItem];
  TabsWaitUntil(
      ^{
        return [t.liveTitle isEqualToString:@"(3) Inbox"];
      },
      120,
      ^{
        BOOL title = [[w sidebarRowFactsForItem:t][@"title"]
            isEqualToString:@"(3) Inbox"];
        NSUInteger badges = [w tabRowBadgesForTest:t];
        std::printf("SELFTEST-TABUNREAD title=%d noBadge=%d\n", title,
                    badges == 0);
        if (!title || badges)
          std::printf("SELFTEST-TABUNREAD-DEBUG title=%s badges=%lu\n",
                      [[w sidebarRowFactsForItem:t][@"title"] UTF8String],
                      (unsigned long)badges);
        std::fflush(stdout);
        [w closeCurrentTab];
        BrowserClient::SetTestResponse("https://unread.example/", "");
        done();
      });
}

typedef void (*TabsCheck)(MainWindowController *, void (^)(void));
static const struct {
  const char *name;
  TabsCheck run;
} kTabsChecks[] = {
    {"pinnedaway", RunPinnedAwayCheck},
    {"rowtips", RunRowTipsCheck},
    {"tabrename", RunTabRenameCheck},
    {"tabunread", RunTabUnreadCheck},
    {"foldersall", RunFoldersAllCheck},
    {"revealtab", RunRevealTabCheck},
    {"tabbasics", RunTabBasicsCheck},
    {"cmdtabactions", RunCmdTabActionsCheck},
    {"todaytidy", RunTodayTidyCheck},
    {"dragline", RunDragLineCheck},
    {"dragpin", RunDragPinCheck},
    {"dragfolder", RunDragFolderCheck},
    {"autoarchive", RunAutoArchiveCheck},
    {"newspaceflow", RunNewSpaceFlowCheck},
    {"spacekeys", RunSpaceKeysCheck},
    {"draglink", RunDragLinkCheck},
    {"multidrag", RunMultiDragCheck},
    {"spacedrop", RunSpaceDropCheck},
    {"favinto", RunFavIntoCheck},
    {"splitpreview", RunSplitPreviewCheck},
    {"fileonpage", RunFileOnPageCheck},
    {"tabout", RunTabOutCheck},
    {"splitgap", RunSplitGapCheck},
    {"panechrome", RunPaneChromeCheck},
    {"spaceedit", RunSpaceEditCheck},
    {"spacereorder", RunSpaceReorderCheck},
    {"peeklinks", RunPeekLinksCheck},
    {"spaceslide", RunSpaceSlideCheck},
    {"spaceicon", RunSpaceIconCheck},
    {"themeeditor", RunThemeEditorCheck},
    {"profilesets", RunProfileSetsCheck},
    {"spaceheader", RunSpaceHeaderCheck},
    {"littledock", RunLittleDockCheck},
    {"littleopen", RunLittleOpenCheck},
};

// Runs check i and the ones after it; prints how long each took
// (SELFTEST-TABSPARITY-DEBUG), so the suite's time budget stays visible as
// checks are added.
static void RunTabsChecksFrom(size_t i, size_t end, MainWindowController *w,
                              NSMutableString *times, void (^done)(void)) {
  if (i == end) {
    std::printf("SELFTEST-TABSPARITY-DEBUG secs%s\n", times.UTF8String);
    std::fflush(stdout);
    return done();
  }
  CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
  kTabsChecks[i].run(w, ^{
    [times appendFormat:@" %s=%.1f", kTabsChecks[i].name,
                        CFAbsoluteTimeGetCurrent() - t0];
    RunTabsChecksFrom(i + 1, end, w, times, done);
  });
}

void RunTabsParityChecks(MainWindowController *w, void (^done)(void)) {
  RunTabsChecksFrom(0, sizeof(kTabsChecks) / sizeof(kTabsChecks[0]), w,
                    [NSMutableString string], done);
}

static void RunTabsListFrom(NSArray<NSValue *> *runs, NSUInteger i,
                            MainWindowController *w, void (^done)(void)) {
  if (i >= runs.count) {
    done();
    return;
  }
  void (*run)(MainWindowController *, void (^)(void)) =
      (void (*)(MainWindowController *, void (^)(void)))runs[i].pointerValue;
  run(w, ^{
    RunTabsListFrom(runs, i + 1, w, done);
  });
}

BOOL RunTabsParitySelfTest(MainWindowController *window, NSString *only,
                           void (^done)(void)) {
  NSDictionary<NSString *, NSValue *> *table = @{
    @"tabsparity" : [NSValue valueWithPointer:(void *)RunTabsParityChecks],
    @"pinnedaway" : [NSValue valueWithPointer:(void *)RunPinnedAwayCheck],
    @"rowtips" : [NSValue valueWithPointer:(void *)RunRowTipsCheck],
    @"tabrename" : [NSValue valueWithPointer:(void *)RunTabRenameCheck],
    @"tabunread" : [NSValue valueWithPointer:(void *)RunTabUnreadCheck],
    @"foldersall" : [NSValue valueWithPointer:(void *)RunFoldersAllCheck],
    @"revealtab" : [NSValue valueWithPointer:(void *)RunRevealTabCheck],
    @"tabbasics" : [NSValue valueWithPointer:(void *)RunTabBasicsCheck],
    @"cmdtabactions" : [NSValue valueWithPointer:(void *)RunCmdTabActionsCheck],
    @"todaytidy" : [NSValue valueWithPointer:(void *)RunTodayTidyCheck],
    @"dragline" : [NSValue valueWithPointer:(void *)RunDragLineCheck],
    @"dragpin" : [NSValue valueWithPointer:(void *)RunDragPinCheck],
    @"dragfolder" : [NSValue valueWithPointer:(void *)RunDragFolderCheck],
    @"autoarchive" : [NSValue valueWithPointer:(void *)RunAutoArchiveCheck],
    @"newspaceflow" : [NSValue valueWithPointer:(void *)RunNewSpaceFlowCheck],
    @"spacekeys" : [NSValue valueWithPointer:(void *)RunSpaceKeysCheck],
    @"draglink" : [NSValue valueWithPointer:(void *)RunDragLinkCheck],
    @"multidrag" : [NSValue valueWithPointer:(void *)RunMultiDragCheck],
    @"spacedrop" : [NSValue valueWithPointer:(void *)RunSpaceDropCheck],
    @"favinto" : [NSValue valueWithPointer:(void *)RunFavIntoCheck],
    @"splitpreview" : [NSValue valueWithPointer:(void *)RunSplitPreviewCheck],
    @"fileonpage" : [NSValue valueWithPointer:(void *)RunFileOnPageCheck],
    @"tabout" : [NSValue valueWithPointer:(void *)RunTabOutCheck],
    @"splitgap" : [NSValue valueWithPointer:(void *)RunSplitGapCheck],
    @"panechrome" : [NSValue valueWithPointer:(void *)RunPaneChromeCheck],
    @"spaceedit" : [NSValue valueWithPointer:(void *)RunSpaceEditCheck],
    @"spacereorder" : [NSValue valueWithPointer:(void *)RunSpaceReorderCheck],
    @"peeklinks" : [NSValue valueWithPointer:(void *)RunPeekLinksCheck],
    @"spaceslide" : [NSValue valueWithPointer:(void *)RunSpaceSlideCheck],
    @"spaceicon" : [NSValue valueWithPointer:(void *)RunSpaceIconCheck],
    @"themeeditor" : [NSValue valueWithPointer:(void *)RunThemeEditorCheck],
    @"profilesets" : [NSValue valueWithPointer:(void *)RunProfileSetsCheck],
    @"spaceheader" : [NSValue valueWithPointer:(void *)RunSpaceHeaderCheck],
    @"littledock" : [NSValue valueWithPointer:(void *)RunLittleDockCheck],
    @"littleopen" : [NSValue valueWithPointer:(void *)RunLittleOpenCheck],
  };
  // NOTARC_SELFTEST_ONLY may list several of these, comma-separated; they run
  // one after another.
  NSMutableArray<NSValue *> *runs = [NSMutableArray array];
  for (NSString *name in [only ?: @"" componentsSeparatedByString:@","]) {
    NSValue *one = table[name];
    if (!one)
      return NO;
    [runs addObject:one];
  }
  After(3, ^{
    RunTabsListFrom(runs, 0, window, done);
  });
  return YES;
}
