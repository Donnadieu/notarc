// Help > Restore Data, as in Arc (presentRestoreDataFlow:, RestoreSidebarDataFlow): NotArc keeps dated copies of
// its sidebar (Arc keeps StorableSidebar.<date>.json next to StorableSidebar.json), lists them in a window with what
// each holds, and puts the chosen one back. The sidebar as it is now is kept as one more copy first, and NotArc
// relaunches with the chosen one (the next launch moves it into place before the sidebar loads).
#pragma once
#import <Cocoa/Cocoa.h>

// "Sidebar.2026-12-15-20-41-28-123.json" next to the store (`storePath` is Sidebar.json or the self-test's file).
// Takes a copy when there's a store and the newest copy is older than `minAge` seconds (0 = always). Keeps the
// newest 20. Returns the new copy's path, or nil when none was taken.
NSString* SidebarBackupTake(NSString* storePath, NSTimeInterval minAge);
// Every copy, newest first: @{path, date (NSDate), spaces, tabs (NSNumber), ok (NSNumber BOOL: it can be restored)}.
NSArray<NSDictionary*>* SidebarBackupList(NSString* storePath);
// Asks for `backupPath` to be the sidebar at the next launch. NO when it can't be restored.
BOOL SidebarRestoreRequest(NSString* storePath, NSString* backupPath);
// At launch, before the sidebar loads: a requested copy goes into place (the store before it is kept as a copy).
// Returns YES when it put one back.
BOOL SidebarRestoreApplyPending(NSString* storePath);

@interface RestoreDataWindowController : NSWindowController
+ (instancetype)shared;
- (void)showForStore:(NSString*)storePath relaunch:(void (^)(void))relaunch;
// A self-test run: the window is shown at 1% opacity, off screen.
@property(nonatomic) BOOL testMode;
// Tests
@property(nonatomic, readonly) NSArray<NSDictionary*>* rows;
@property(nonatomic, readonly) NSButton* restoreButton;
- (void)selectRow:(NSInteger)row;
- (void)restoreWithoutAsking;  // the Restore button after the confirmation's yes
@end
