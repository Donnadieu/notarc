#import "app/split_parity_selftests.h"

#include <cstdio>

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

void RunSplitParityChecks(MainWindowController* w, void (^done)(void)) { RunSplitFocusCheck(w, done); }

BOOL RunSplitParitySelfTest(MainWindowController* window, NSString* only, void (^done)(void)) {
  if (![@[ @"split10", @"splitfocus" ] containsObject:only ?: @""]) return NO;
  After(3, ^{ RunSplitFocusCheck(window, done); });
  return YES;
}
