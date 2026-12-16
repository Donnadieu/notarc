// View > Spaces > Manage Spaces… (Arc: toggleSpaceManager:, SpaceManagementView): every Space side by side over the
// window, each with its icon, name and its Pinned and Today tabs and folders. Drag a Space's handle to put it
// somewhere else in the row; drag a tab or folder into another Space (or another place in the same one); click a
// Space's name to go to it. A last column adds a Space. Esc, Done or the menu item again closes it.
#pragma once
#import <Cocoa/Cocoa.h>

@class MainWindowController, ArcSpace, ArcItem;

@interface SpaceManagerView : NSView
- (instancetype)initWithWindow:(MainWindowController*)window;
- (void)dismiss;
- (void)reload;
// Tests (and the drags call these)
@property(nonatomic, readonly) NSUInteger columnCount;           // one per Space, not counting "New Space"
- (NSArray<NSString*>*)columnTitles;                             // the Spaces' names, left to right
- (NSArray<ArcItem*>*)rowsOfColumn:(NSUInteger)column pinned:(BOOL)pinned;  // top-level items of that part
- (void)moveColumn:(NSUInteger)from to:(NSUInteger)to;           // a Space's handle dropped at `to`
- (BOOL)dropItem:(ArcItem*)item onColumn:(NSUInteger)column pinned:(BOOL)pinned index:(NSInteger)index;
- (void)chooseColumn:(NSUInteger)column;                         // a click on a Space's name: go there, close
@end
