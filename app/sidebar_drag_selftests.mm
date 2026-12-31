// SELFTEST-SIDEBARDRAGEND (Dec 30 2026, NotArc 0.30.25 crashed at the end of every drag in the sidebar). AppKit
// ends a drag over the tab list by sending the list (a SidebarOutlineView) concludeDragOperation: after a drop,
// draggingExited: when the pointer leaves it, and draggingEnded: every time, dropped or cancelled. Its draggingEnded:
// called super, and NSOutlineView has no draggingEnded:, so each drag ended in an uncaught "unrecognized selector"
// exception and macOS closed NotArc (EXC_BREAKPOINT in -[SidebarOutlineView draggingEnded:]). The other checks end a
// drag with endSidebarDropForTest and never reached that method. This one sends the list the same end messages AppKit
// does, for a drop onto a folder, a reorder in Today, a drag that leaves the window and a cancelled (Esc) drag, and
// checks that none of them throws, the drops land and the drop line or lit row is gone afterwards.
// folderNoThrow / folderDropped / reorderNoThrow / reordered / outsideNoThrow / outsideKept / cancelNoThrow /
// cancelKept / cleared.
#import "app/sidebar_drag_selftests.h"

#include <cstdio>

#import "app/main_window.h"
#import "app/sidebar_store.h"

@interface SidebarDragEndInfo : NSObject <NSDraggingInfo>
@property(nonatomic) NSPoint loc;
@property(nonatomic, strong) NSPasteboard* pasteboard;
@property(nonatomic, weak) NSWindow* window;
@end
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-implementations"
@implementation SidebarDragEndInfo
@synthesize draggingFormation, animatesToDestination, numberOfValidItemsForDrop;
- (NSWindow*)draggingDestinationWindow {
  return self.window;
}
- (NSDragOperation)draggingSourceOperationMask {
  return NSDragOperationMove;
}
- (NSPoint)draggingLocation {
  return self.loc;
}
- (NSPoint)draggedImageLocation {
  return self.loc;
}
- (NSImage*)draggedImage {
  return nil;
}
- (NSPasteboard*)draggingPasteboard {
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
- (NSArray<NSString*>*)namesOfPromisedFilesDroppedAtDestination:(NSURL*)u {
  return @[];
}
- (void)enumerateDraggingItemsWithOptions:(NSDraggingItemEnumerationOptions)o
                                  forView:(NSView*)v
                                  classes:(NSArray*)c
                            searchOptions:(NSDictionary*)s
                               usingBlock:(void (^)(NSDraggingItem*, NSInteger, BOOL*))b {
}
- (NSSpringLoadingHighlight)springLoadingHighlight {
  return NSSpringLoadingHighlightNone;
}
- (void)resetSpringLoading {
}
@end
#pragma clang diagnostic pop

static SidebarDragEndInfo* DragEndInfoOf(ArcItem* item, NSWindow* win) {
  SidebarDragEndInfo* d = [SidebarDragEndInfo new];
  d.pasteboard = [NSPasteboard pasteboardWithName:@"io.github.donnadieu.notarc.selftest.dragend"];
  [d.pasteboard clearContents];
  [d.pasteboard setString:item.itemID ?: @"" forType:@"io.github.donnadieu.notarc.sidebar-item"];
  d.window = win;
  return d;
}

// The tab list: the window's SidebarOutlineView.
static NSView* SidebarListIn(NSView* v) {
  if ([NSStringFromClass(v.class) isEqualToString:@"SidebarOutlineView"]) return v;
  for (NSView* s in v.subviews) {
    NSView* found = SidebarListIn(s);
    if (found) return found;
  }
  return nil;
}

// Sends the list one end-of-drag message the way AppKit does; returns NO (and keeps the reason) if it threw.
static BOOL SendsCleanly(NSView* list, SEL sel, id<NSDraggingInfo> info, NSMutableArray<NSString*>* thrown) {
  if (![list respondsToSelector:sel]) return YES;  // AppKit only sends what the view answers to
  @try {
    ((void (*)(id, SEL, id))[list methodForSelector:sel])(list, sel, info);
    return YES;
  } @catch (NSException* e) {
    [thrown addObject:[NSString stringWithFormat:@"%@: %@ %@", NSStringFromSelector(sel), e.name, e.reason]];
    return NO;
  }
}

static BOOL FeedbackCleared(MainWindowController* w) {
  NSDictionary* f = [w sidebarDropFactsForTest];
  return ![f[@"line"] boolValue] && [f[@"dropOnRow"] integerValue] == -1 && ![f[@"targetRowLit"] boolValue];
}

void RunSidebarDragEndCheck(MainWindowController* w, void (^done)(void)) {
  ArcSpace* sp = w.currentSpace;
  [w openInNewTab:@"https://example.com/drag-end-a"];
  ArcItem* a = [w shownItem];
  [w openInNewTab:@"https://example.com/drag-end-b"];
  ArcItem* b = [w shownItem];
  [w openInNewTab:@"https://example.com/drag-end-c"];
  ArcItem* c = [w shownItem];
  ArcItem* folder = [w createFolderNamed:@"Drag end"];
  if (![w folderExpanded:folder]) [w toggleFolder:folder];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    NSView* list = SidebarListIn(w.window.contentView);
    NSMutableArray<NSString*>* thrown = [NSMutableArray array];
    BOOL cleared = list != nil;
    // 1. A tab dropped onto a folder: concludeDragOperation:, then draggingEnded:.
    SidebarDragEndInfo* f = DragEndInfoOf(a, w.window);
    BOOL folderDropped = [w sidebarDropForTest:f parent:folder index:0] && folder.children.firstObject == a;
    BOOL folderOK = list && SendsCleanly(list, @selector(concludeDragOperation:), f, thrown) &&
                    SendsCleanly(list, @selector(draggingEnded:), f, thrown);
    cleared = cleared && FeedbackCleared(w);
    // 2. A reorder in Today: c (the top) dropped below b.
    NSInteger bi = (NSInteger)[sp.unpinned.children indexOfObject:b];
    SidebarDragEndInfo* r = DragEndInfoOf(c, w.window);
    BOOL dropped = bi != NSNotFound && [w sidebarDropForTest:r parent:sp.unpinned index:bi + 1];
    NSUInteger ci = [sp.unpinned.children indexOfObject:c], bi2 = [sp.unpinned.children indexOfObject:b];
    BOOL reordered = dropped && ci != NSNotFound && bi2 != NSNotFound && ci == bi2 + 1;
    BOOL reorderOK = list && SendsCleanly(list, @selector(concludeDragOperation:), r, thrown) &&
                     SendsCleanly(list, @selector(draggingEnded:), r, thrown);
    cleared = cleared && FeedbackCleared(w);
    // 3. A tab dragged out of the window: the drop line showed, the pointer left the list, the drag ended elsewhere.
    NSArray* before = [sp.unpinned.children copy];
    SidebarDragEndInfo* o = DragEndInfoOf(b, w.window);
    [w validateSidebarDropForTest:o parent:sp.unpinned index:0];
    BOOL outsideOK = list && SendsCleanly(list, @selector(draggingExited:), o, thrown) &&
                     SendsCleanly(list, @selector(draggingEnded:), o, thrown);
    BOOL outsideKept = [sp.unpinned.children isEqual:before];
    cleared = cleared && FeedbackCleared(w);
    // 4. A cancelled drag (Esc) while still over the list: only draggingEnded:, and nothing moves.
    SidebarDragEndInfo* x = DragEndInfoOf(b, w.window);
    [w validateSidebarDropForTest:x parent:folder index:0];
    BOOL cancelOK = list && SendsCleanly(list, @selector(draggingEnded:), x, thrown);
    BOOL cancelKept = [sp.unpinned.children isEqual:before] && folder.children.count == 1;
    cleared = cleared && FeedbackCleared(w);
    std::printf("SELFTEST-SIDEBARDRAGEND folderNoThrow=%d folderDropped=%d reorderNoThrow=%d reordered=%d "
                "outsideNoThrow=%d outsideKept=%d cancelNoThrow=%d cancelKept=%d cleared=%d\n",
                folderOK, folderDropped, reorderOK, reordered, outsideOK, outsideKept, cancelOK, cancelKept, cleared);
    if (!list || thrown.count)
      std::printf("SELFTEST-SIDEBARDRAGEND-DEBUG list=%s thrown=[%s]\n", list ? "found" : "missing",
                  [thrown componentsJoinedByString:@" | "].UTF8String);
    std::fflush(stdout);
    [[NSPasteboard pasteboardWithName:@"io.github.donnadieu.notarc.selftest.dragend"] releaseGlobally];
    [w deleteSidebarItem:folder];
    for (ArcItem* t in @[ b, c ])
      if ([sp.unpinned.children containsObject:t]) {
        [w showItem:t];
        [w closeCurrentTab];
      }
    done();
  });
}

BOOL RunSidebarDragSelfTest(MainWindowController* window, NSString* only, void (^done)(void)) {
  if (![only isEqualToString:@"sidebardragend"]) return NO;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(),
                 ^{ RunSidebarDragEndCheck(window, done); });
  return YES;
}
