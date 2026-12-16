#import "app/split_parity_selftests.h"

#include <cstdio>
#include <objc/message.h>

#import "app/browser_client.h"
#import "app/main_window.h"

static void After(double secs, dispatch_block_t b) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
}

static void FindItems(NSMenu* menu, SEL action, NSMutableArray<NSMenuItem*>* out) {
  for (NSMenuItem* mi in menu.itemArray) {
    if (mi.submenu) FindItems(mi.submenu, action, out);
    else if (mi.action == action) [out addObject:mi];
  }
}

// SELFTEST-SPLITFOCUS: Arc's Focus Split View Pane 1-4 picks panes by where they sit on screen, left to right, the
// way the numbers read. menu: the menu bar has the four commands (tags 0-3). byPlace: each of 1-3 shows that pane,
// counted from the left, even after a page was added on the left (Add Split View to the Left). noFourth: Focus pane 4
// with three panes leaves the shown pane alone. nextPrev: next and previous step through the panes in that same order,
// wrapping around.
static void RunSplitFocusCheck(MainWindowController* w, void (^done)(void)) {
  for (NSString* n in @[ @"one", @"two", @"three" ]) {
    NSString* page = [NSString stringWithFormat:@"<html><head><title>Split %@</title></head><body>%@</body></html>", n, n];
    BrowserClient::SetTestResponse([NSString stringWithFormat:@"https://split-%@.example/", n].UTF8String, page.UTF8String);
  }
  [w openInNewTab:@"https://split-one.example/p"];
  After(1, ^{
    [w openInSplit:@"https://split-two.example/p" horizontal:NO];
    After(1, ^{
      [w openInSplit:@"https://split-three.example/p" horizontal:NO before:YES];  // to the left of the shown pane
      After(1.5, ^{
        NSArray<ArcItem*>* panes = [w visiblePanesForTest];
        NSArray<NSValue*>* frames = [w paneFrames];
        NSMutableArray* order = [NSMutableArray array];  // panes, left to right on screen
        if (panes.count == frames.count)
          for (NSUInteger i = 0; i < panes.count; i++) [order addObject:@[ @(NSMinX(frames[i].rectValue)), panes[i] ]];
        [order sortUsingComparator:^NSComparisonResult(NSArray* a, NSArray* b) { return [a[0] compare:b[0]]; }];
        NSMutableArray<ArcItem*>* left = [NSMutableArray array];
        for (NSArray* o in order) [left addObject:o[1]];

        NSMutableArray<NSMenuItem*>* items = [NSMutableArray array];
        FindItems(NSApp.mainMenu, @selector(focusPaneFromMenu:), items);
        NSMenuItem* byTag[4] = {nil, nil, nil, nil};
        for (NSMenuItem* mi in items)
          if (mi.tag >= 0 && mi.tag < 4) byTag[mi.tag] = mi;
        BOOL menu = byTag[0] && byTag[1] && byTag[2] && byTag[3];
        BOOL byPlace = left.count == 3;
        NSMutableString* got = [NSMutableString string];
        for (NSInteger i = 0; i < 3 && menu; i++) {
          [w focusPaneFromMenu:byTag[i]];
          [got appendFormat:@"%@,", w.shownItem.url];
          if (w.shownItem != left[i]) byPlace = NO;
        }
        ArcItem* before = w.shownItem;
        if (menu) [w focusPaneFromMenu:byTag[3]];
        BOOL noFourth = menu && w.shownItem == before;
        BOOL nextPrev = left.count == 3;
        if (menu) [w focusPaneFromMenu:byTag[0]];
        [w focusNextPane:nil];
        nextPrev = nextPrev && w.shownItem == left[1];
        [w focusPreviousPane:nil];
        [w focusPreviousPane:nil];
        nextPrev = nextPrev && w.shownItem == left[2];
        std::printf("SELFTEST-SPLITFOCUS menu=%d byPlace=%d noFourth=%d nextPrev=%d\n", menu, byPlace, noFourth, nextPrev);
        if (!menu || !byPlace || !noFourth || !nextPrev) {
          NSMutableString* l = [NSMutableString string];
          for (ArcItem* p in left) [l appendFormat:@"%@,", p.url];
          NSMutableString* model = [NSMutableString string];
          for (ArcItem* p in panes) [model appendFormat:@"%@,", p.url];
          std::printf("SELFTEST-SPLITFOCUS-DEBUG items=%lu left=%s panes=%s got=%s\n", (unsigned long)items.count, l.UTF8String,
                      model.UTF8String, got.UTF8String);
        }
        std::fflush(stdout);
        for (NSString* n in @[ @"one", @"two", @"three" ])
          BrowserClient::SetTestResponse([NSString stringWithFormat:@"https://split-%@.example/", n].UTF8String, "");
        done();
      });
    });
  });
}


// Adds a pane to the shown tab through the command bar, as a person does: the menu command opens the bar, the address
// is typed and Return pressed. Then `then` with the panes, left to right / top to bottom as the model has them.
static void AddPane(MainWindowController* w, SEL action, NSString* url, void (^then)(BOOL barOpened)) {
  NSWindow* bar = [w commandBarWindow];
  BOOL wasOpen = bar.isVisible;
  ((void (*)(id, SEL, id))objc_msgSend)(w, action, nil);
  BOOL opened = !wasOpen && [w commandBarWindow].isVisible;
  if (opened) {  // typed only into an open bar (with four panes it doesn't open)
    NSTextField* field = [w valueForKey:@"_commandField"];
    field.stringValue = url;
    [(id<NSTextFieldDelegate>)w controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification
                                                                                    object:field]];  // as typing does
    [w commandBarHandleSelectorForTest:@selector(insertNewline:)];
  }
  After(1.2, ^{ then(opened); });
}

static NSRect FrameOf(MainWindowController* w, ArcItem* item) {
  NSArray<ArcItem*>* panes = [w visiblePanesForTest];
  NSArray<NSValue*>* frames = [w paneFrames];
  NSUInteger i = [panes indexOfObject:item];
  return i != NSNotFound && i < frames.count ? frames[i].rectValue : NSZeroRect;
}

// SELFTEST-SPLITADD: Arc's Add Split View (^Shift=, "new right split view") and its bottom twin ("new bottom split
// view"). keys: the menu's Add Split View is ^Shift=. bar: each opens the command bar for the new pane's page.
// right: the page typed there opens as a pane to the right of the tab, and is the one shown. bottom: the horizontal
// command puts it below. four: a split holds at most four panes, like Arc; a
// fifth Add Split View changes nothing.
static void RunSplitAddCheck(MainWindowController* w, void (^done)(void)) {
  for (NSString* n in @[ @"a1", @"a2", @"b1", @"b2", @"c3", @"c4", @"c5" ]) {
    NSString* page = [NSString stringWithFormat:@"<html><head><title>Add %@</title></head><body>%@</body></html>", n, n];
    BrowserClient::SetTestResponse([NSString stringWithFormat:@"https://add-%@.example/", n].UTF8String, page.UTF8String);
  }
  NSMutableArray<NSMenuItem*>* addItems = [NSMutableArray array];
  FindItems(NSApp.mainMenu, @selector(addVerticalSplit:), addItems);
  NSMenuItem* add = addItems.firstObject;
  BOOL keys = add && [add.keyEquivalent isEqualToString:@"="] &&
              (add.keyEquivalentModifierMask & (NSEventModifierFlagControl | NSEventModifierFlagShift | NSEventModifierFlagCommand |
                                                NSEventModifierFlagOption)) ==
                  (NSEventModifierFlagControl | NSEventModifierFlagShift);
  [w openInNewTab:@"https://add-a1.example/p"];
  After(1, ^{
    ArcItem* a1 = w.shownItem;
    AddPane(w, @selector(addVerticalSplit:), @"https://add-a2.example/p", ^(BOOL bar1) {
      ArcItem* a2 = w.shownItem;
      NSRect f1 = FrameOf(w, a1), f2 = FrameOf(w, a2);
      NSString* dbgA = [NSString stringWithFormat:@"shown=%@ same=%d panes=%lu", a2.url, a2 == a1,
                                                  (unsigned long)[w visiblePanesForTest].count];
      BOOL right = a2 != a1 && [a2.url hasPrefix:@"https://add-a2.example/"] && [w visiblePanesForTest].count == 2 &&
                   NSMinX(f2) >= NSMaxX(f1) - 2 && fabs(NSMinY(f1) - NSMinY(f2)) < 2;
      [w openInNewTab:@"https://add-b1.example/p"];
      After(1, ^{
        ArcItem* b1 = w.shownItem;
        AddPane(w, @selector(addHorizontalSplit:), @"https://add-b2.example/p", ^(BOOL bar2) {
          ArcItem* b2 = w.shownItem;
          NSRect g1 = FrameOf(w, b1), g2 = FrameOf(w, b2);
          // Pane frames are bottom-up (SPLIT2's topStacked reads them the same way): below = its top under pane 1's bottom.
          NSString* dbgB = [NSString stringWithFormat:@"shown=%@ same=%d", b2.url, b2 == b1];
          BOOL below = b2 != b1 && [b2.url hasPrefix:@"https://add-b2.example/"] && fabs(NSMinX(g1) - NSMinX(g2)) < 2 &&
                       NSWidth(g2) > 0 && NSMaxY(g2) <= NSMinY(g1) + 2;
          // Four panes, then a fifth Add Split View does nothing.
          AddPane(w, @selector(addVerticalSplit:), @"https://add-c3.example/p", ^(BOOL) {
            AddPane(w, @selector(addVerticalSplit:), @"https://add-c4.example/p", ^(BOOL) {
              NSUInteger count4 = [w visiblePanesForTest].count;
              ArcItem* shown4 = w.shownItem;
              AddPane(w, @selector(addVerticalSplit:), @"https://add-c5.example/p", ^(BOOL bar5) {
                BOOL four = count4 == 4 && [w visiblePanesForTest].count == 4 && w.shownItem == shown4 && !bar5 &&
                            ![w tabWithURLPrefix:@"https://add-c5.example/"];
                BOOL bar = bar1 && bar2;
                std::printf("SELFTEST-SPLITADD keys=%d bar=%d right=%d below=%d four=%d\n", keys, bar, right, below, four);
                if (!keys || !bar || !right || !below || !four)
                  std::printf("SELFTEST-SPLITADD-DEBUG key=%s mods=%lu bar=%d,%d f1=%s f2=%s g1=%s g2=%s count4=%lu now=%lu a=%s b=%s\n",
                              add.keyEquivalent.UTF8String ?: "-", (unsigned long)add.keyEquivalentModifierMask, bar1, bar2,
                              NSStringFromRect(f1).UTF8String, NSStringFromRect(f2).UTF8String,
                              NSStringFromRect(g1).UTF8String, NSStringFromRect(g2).UTF8String, (unsigned long)count4,
                              (unsigned long)[w visiblePanesForTest].count, dbgA.UTF8String, dbgB.UTF8String);
                std::fflush(stdout);
                if ([w commandBarWindow].isVisible) [w commandBarHandleSelectorForTest:@selector(cancelOperation:)];
                done();
              });
            });
          });
        });
      });
    });
  });
}

// SELFTEST-SPLITCLOSE: Arc's Close this Split Pane (^Shift-) and Separate Page from Split View. Arc's own words: Close
// "Closes the Split View page that's currently in focus"; Separate "removes the child item from its split view and opens
// it in a separate tab". keys: the menu's Close this Split Pane is ^Shift-. closed: closing the focused pane of three
// closes that page: it leaves the sidebar and goes to the Archive like any closed Today tab. rest: the other two stay a
// split, one of them shown. separate: Separate Page takes the shown page out as its own Today tab, shown, and keeps the
// other page too (a split of one is just that tab).
static void RunSplitCloseCheck(MainWindowController* w, void (^done)(void)) {
  for (NSString* n in @[ @"x1", @"x2", @"x3" ]) {
    NSString* page = [NSString stringWithFormat:@"<html><head><title>Close %@</title></head><body>%@</body></html>", n, n];
    BrowserClient::SetTestResponse([NSString stringWithFormat:@"https://close-%@.example/", n].UTF8String, page.UTF8String);
  }
  NSMutableArray<NSMenuItem*>* closeItems = [NSMutableArray array];
  FindItems(NSApp.mainMenu, @selector(closeSplitPane:), closeItems);
  NSMenuItem* close = closeItems.firstObject;
  BOOL keys = close && [close.keyEquivalent isEqualToString:@"-"] &&
              (close.keyEquivalentModifierMask & (NSEventModifierFlagControl | NSEventModifierFlagShift |
                                                  NSEventModifierFlagCommand | NSEventModifierFlagOption)) ==
                  (NSEventModifierFlagControl | NSEventModifierFlagShift);
  [w openInNewTab:@"https://close-x1.example/p"];
  After(1, ^{
    [w openInSplit:@"https://close-x2.example/p" horizontal:NO];
    After(1, ^{
      [w openInSplit:@"https://close-x3.example/p" horizontal:NO];
      After(1.2, ^{
        ArcItem* x1 = [w tabWithURLPrefix:@"https://close-x1.example/"];
        ArcItem* x2 = [w tabWithURLPrefix:@"https://close-x2.example/"];
        ArcItem* x3 = [w tabWithURLPrefix:@"https://close-x3.example/"];
        [w showItem:x2];
        // The Archive is shared with whatever else the window does meanwhile, so the check looks for the entries this
        // close added, by identity, not at the Archive's length or its last entry (PR #273's run 49880706872:
        // gone=1 archived=0, every other field 1).
        NSArray* archiveBefore = [[w archivedTabs] copy];
        [w closeSplitPane:close];
        After(0.6, ^{
          BOOL gone = ![w.currentSpace.allTabs containsObject:x2];
          NSMutableArray<NSString*>* added = [NSMutableArray array];
          NSUInteger x2Entries = 0;
          for (id e in [w archivedTabs]) {
            if ([archiveBefore indexOfObjectIdenticalTo:e] != NSNotFound) continue;
            NSString* u = [e valueForKey:@"url"] ?: @"-";
            [added addObject:u];
            if ([u hasPrefix:@"https://close-x2.example/"]) ++x2Entries;
          }
          BOOL archived = x2Entries == 1;
          BOOL closed = x2 && gone && archived;
          ArcItem* group = [w splitGroupOfShown];
          BOOL rest = group.isSplit && group.children.count == 2 && [group.children containsObject:x1] &&
                      [group.children containsObject:x3] && (w.shownItem == x1 || w.shownItem == x3);
          ArcItem* page = w.shownItem;
          ArcItem* other = page == x1 ? x3 : x1;
          [w separatePageFromSplit:nil];
          After(0.6, ^{
            NSArray* today = w.currentSpace.unpinned.children;
            BOOL separate = w.shownItem == page && [today containsObject:page] && [today containsObject:other] &&
                            ![w splitGroupOfShown] && [w.currentSpace.allTabs containsObject:other];
            std::printf("SELFTEST-SPLITCLOSE keys=%d closed=%d rest=%d separate=%d\n", keys, closed, rest, separate);
            if (!keys || !closed || !rest || !separate)
              std::printf("SELFTEST-SPLITCLOSE-DEBUG key=%s mods=%lu gone=%d archived=%d group=%lu shown=%s added=%s "
                          "archive=%lu->%lu\n",
                          close.keyEquivalent.UTF8String ?: "-", (unsigned long)close.keyEquivalentModifierMask, gone,
                          archived, (unsigned long)group.children.count, w.shownItem.url.UTF8String ?: "-",
                          [added componentsJoinedByString:@","].UTF8String, (unsigned long)archiveBefore.count,
                          (unsigned long)[w archivedTabs].count);
            std::fflush(stdout);
            done();
          });
        });
      });
    });
  });
}

// Drags the divider found under the middle of the gap between panes 0 and 1 to `to` (window coordinates), as the
// pointer would: hit-test the window there, then mouseDown/mouseDragged/mouseUp on what's hit. Returns the hit view.
static NSView* DragDivider(MainWindowController* w, NSPoint to) {
  NSArray<NSView*>* dividers = [w valueForKey:@"_dividers"];
  NSView* d = dividers.firstObject;
  if (!d) return nil;
  NSWindow* win = d.window;
  NSPoint mid = [d convertPoint:NSMakePoint(NSMidX(d.bounds), NSMidY(d.bounds)) toView:nil];
  NSView* hit = [win.contentView.superview hitTest:mid];
  auto ev = ^NSEvent*(NSEventType t, NSPoint at) {
    return [NSEvent mouseEventWithType:t location:at modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                          windowNumber:win.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
  };
  [hit mouseDown:ev(NSEventTypeLeftMouseDown, mid)];
  [hit mouseDragged:ev(NSEventTypeLeftMouseDragged, to)];
  [hit mouseUp:ev(NSEventTypeLeftMouseUp, to)];
  return hit;
}

// SELFTEST-SPLITDIVIDER: Arc's split divider (SplitViewDraggerHandleView / SplitViewBottomDraggerHandleView). grab: the
// pointer over the gap between two panes is on the divider, not a page. cursor: Arc's only resize cursors, left-right
// for side-by-side panes and up-down for stacked ones. drag: dragging it to 30% of the width (or height) moves the
// boundary there and the panes follow. stacked: the same for panes one above the other.
static void RunSplitDividerCheck(MainWindowController* w, void (^done)(void)) {
  for (NSString* n in @[ @"d1", @"d2", @"e1", @"e2" ]) {
    NSString* page = [NSString stringWithFormat:@"<html><head><title>Divider %@</title></head><body>%@</body></html>", n, n];
    BrowserClient::SetTestResponse([NSString stringWithFormat:@"https://divider-%@.example/", n].UTF8String, page.UTF8String);
  }
  Class dividerClass = NSClassFromString(@"SplitDividerView");
  [w openInNewTab:@"https://divider-d1.example/p"];
  After(1, ^{
    [w openInSplit:@"https://divider-d2.example/p" horizontal:NO];
    After(1.2, ^{
      NSArray<NSView*>* dv = [w valueForKey:@"_dividers"];
      NSView* d = dv.firstObject;
      NSView* content = d.superview;
      BOOL cursorLR = [[d valueForKey:@"cursor"] isEqual:NSCursor.resizeLeftRightCursor];
      NSPoint to = [content convertPoint:NSMakePoint(NSWidth(content.bounds) * 0.3, NSMidY(content.bounds)) toView:nil];
      NSView* hit = DragDivider(w, to);
      BOOL grab = d && NSWidth(d.frame) >= 4 && [hit isKindOfClass:dividerClass];
      NSArray<NSValue*>* f = [w paneFrames];
      CGFloat total = f.count == 2 ? NSMaxX(f[1].rectValue) - NSMinX(f[0].rectValue) : 1;
      double frac = f.count == 2 ? NSWidth(f[0].rectValue) / total : 0;
      BOOL drag = grab && fabs(frac - 0.3) < 0.04;
      [w openInNewTab:@"https://divider-e1.example/p"];
      After(1, ^{
        [w openInSplit:@"https://divider-e2.example/p" horizontal:YES];
        After(1.2, ^{
          NSArray<NSView*>* dv2 = [w valueForKey:@"_dividers"];
          NSView* d2 = dv2.firstObject;
          NSView* content2 = d2.superview;
          BOOL cursorUD = [[d2 valueForKey:@"cursor"] isEqual:NSCursor.resizeUpDownCursor];
          // 30% from the top: AppKit's y grows upwards.
          NSPoint to2 = [content2 convertPoint:NSMakePoint(NSMidX(content2.bounds), NSHeight(content2.bounds) * 0.7)
                                        toView:nil];
          NSView* hit2 = DragDivider(w, to2);
          NSArray<NSValue*>* g = [w paneFrames];
          CGFloat totalH = g.count == 2 ? NSMaxY(g[0].rectValue) - NSMinY(g[1].rectValue) : 1;
          double fracTop = g.count == 2 ? NSHeight(g[0].rectValue) / totalH : 0;
          BOOL stacked = d2 && NSHeight(d2.frame) >= 4 && [hit2 isKindOfClass:dividerClass] && fabs(fracTop - 0.3) < 0.04;
          BOOL cursor = cursorLR && cursorUD;
          std::printf("SELFTEST-SPLITDIVIDER grab=%d cursor=%d drag=%d stacked=%d\n", grab, cursor, drag, stacked);
          if (!grab || !cursor || !drag || !stacked)
            std::printf("SELFTEST-SPLITDIVIDER-DEBUG d=%s hit=%s lr=%d ud=%d frac=%.3f d2=%s hit2=%s fracTop=%.3f\n",
                        NSStringFromRect(d.frame).UTF8String, NSStringFromClass(hit.class).UTF8String, cursorLR,
                        cursorUD, frac, NSStringFromRect(d2.frame).UTF8String, NSStringFromClass(hit2.class).UTF8String,
                        fracTop);
          std::fflush(stdout);
          done();
        });
      });
    });
  });
}

void RunSplitParityChecks(MainWindowController* w, void (^done)(void)) {
  RunSplitFocusCheck(w, ^{
    RunSplitAddCheck(w, ^{ RunSplitCloseCheck(w, ^{ RunSplitDividerCheck(w, done); }); });
  });
}

BOOL RunSplitParitySelfTest(MainWindowController* window, NSString* only, void (^done)(void)) {
  if ([only isEqualToString:@"splitdivider"]) {
    After(3, ^{ RunSplitDividerCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"splitclose"]) {
    After(3, ^{ RunSplitCloseCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"splitadd"]) {
    After(3, ^{ RunSplitAddCheck(window, done); });
    return YES;
  }
  if (![@[ @"split10", @"splitfocus" ] containsObject:only ?: @""]) return NO;
  After(3, ^{ RunSplitParityChecks(window, done); });
  return YES;
}
