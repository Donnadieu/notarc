// Arc's hidden tab keys (Tabs menu): Tab Switcher (backward) on Ctrl+Shift+Tab, and Cycle Tab Backward / Forward on
// Ctrl+Cmd+Left / Right, which walk back and forth through the tabs visited, like Back and Forward for tabs.
#import <objc/runtime.h>

#import "app/arc_import.h"
#import "app/main_window.h"

// Per window: the tabs visited, oldest first (weak: closed tabs drop out), and where Cycle Tab is in that list.
@interface TabVisits : NSObject
@property(nonatomic, strong) NSPointerArray* items;
@property(nonatomic) NSInteger cursor;
@property(nonatomic) BOOL cycling;  // a Cycle Tab move is showing a tab: it isn't a new visit
@end
@implementation TabVisits
@end

static const NSUInteger kMaxVisits = 100;

@interface MainWindowController (TabCycleUses)
- (void)menuRename:(NSMenuItem*)sender;  // the sidebar menu's Rename
@end

@implementation MainWindowController (TabCycle)

- (TabVisits*)tabVisits {
  static char key;
  TabVisits* v = objc_getAssociatedObject(self, &key);
  if (!v) {
    v = [TabVisits new];
    v.items = [NSPointerArray weakObjectsPointerArray];
    v.cursor = -1;
    objc_setAssociatedObject(self, &key, v, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  return v;
}

- (void)noteTabVisit:(ArcItem*)item {
  TabVisits* v = [self tabVisits];
  if (v.cycling || !item) return;
  [v.items compact];
  if (v.cursor >= (NSInteger)v.items.count) v.cursor = (NSInteger)v.items.count - 1;
  // A visit after going back drops the tabs ahead, as a page's history does.
  while ((NSInteger)v.items.count > v.cursor + 1) [v.items removePointerAtIndex:v.items.count - 1];
  if (v.items.count && [v.items pointerAtIndex:v.items.count - 1] == (__bridge void*)item) return;
  [v.items addPointer:(__bridge void*)item];
  while (v.items.count > kMaxVisits) [v.items removePointerAtIndex:0];
  v.cursor = (NSInteger)v.items.count - 1;
}

- (void)cycleTabBy:(NSInteger)step {
  TabVisits* v = [self tabVisits];
  NSArray<ArcItem*>* open = self.currentSpace.allTabs;
  for (NSInteger i = v.cursor + step; i >= 0 && i < (NSInteger)v.items.count; i += step) {
    ArcItem* t = (__bridge ArcItem*)[v.items pointerAtIndex:i];
    if (!t || t == self.shownItem || ![open containsObject:t]) continue;  // closed, or in another Space
    v.cursor = i;
    v.cycling = YES;
    [self showItem:t];
    v.cycling = NO;
    return;
  }
}

// Tabs > Cycle Tab Backward (Ctrl+Cmd+Left), as in Arc: the tab visited before this one.
- (IBAction)cycleTabBackward:(id)sender { [self cycleTabBy:-1]; }
// Tabs > Cycle Tab Forward (Ctrl+Cmd+Right): back to the tab visited after it.
- (IBAction)cycleTabForward:(id)sender { [self cycleTabBy:1]; }

// Tabs > Tab Switcher (backward) (Ctrl+Shift+Tab), as in Arc: the switcher starting from its far end, the tab used
// longest ago. Held, the switcher stays up and each Tab steps further back; a quick press goes straight there.
- (IBAction)switchToRecentTabBackward:(id)sender {
  NSEvent* e = NSApp.currentEvent;
  NSEventModifierFlags held =
      e.type == NSEventTypeKeyDown ? e.modifierFlags & (NSEventModifierFlagControl | NSEventModifierFlagCommand | NSEventModifierFlagOption) : 0;
  if (sender && held && (NSEvent.modifierFlags & held) == held) {
    [self openTabSwitcherHolding:held];
    [self stepTabSwitcher:-2];  // it opens on the second tile (the last tab used); one more back wraps to the far end
    return;
  }
  ArcItem* oldest = nil;
  for (ArcItem* t in self.currentSpace.allTabs) {
    if (t == self.shownItem || !t.lastActiveAt) continue;
    if (!oldest || [t.lastActiveAt compare:oldest.lastActiveAt] == NSOrderedAscending) oldest = t;
  }
  if (oldest) [self showItem:oldest];
}
// Tabs > Duplicate (hidden, as in Arc: a key can be given to it in Settings > Shortcuts): the shown tab, copied.
- (IBAction)duplicateCurrentItem:(id)sender {
  if (self.shownItem) [self duplicateItem:self.shownItem];
}
// Tabs > Rename Current Item (hidden, as in Arc): renames the shown tab, as its sidebar menu's Rename does.
- (IBAction)renameCurrentItem:(id)sender {
  if (!self.shownItem) return;
  NSMenuItem* m = [NSMenuItem new];
  m.representedObject = self.shownItem;
  [self menuRename:m];
}
@end
