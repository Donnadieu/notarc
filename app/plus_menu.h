// Arc's sidebar "+" menu: a panel over the sidebar with a tail pointing at the + button (app/plus_menu.mm). Kept out of
// main_window.h so a change here rebuilds only the files that use it.
#pragma once

#import "app/main_window.h"

@interface MainWindowController (PlusMenu)
- (void)showPlusMenuFrom:(NSButton*)plus;
- (void)closePlusMenu;
// tests
- (NSButton*)plusButtonForTest;
- (NSArray<NSString*>*)plusMenuRowsForTest;  // "Title|keys|hasIcon" per row, "-" per line
- (NSWindow*)plusMenuPanel;
- (NSString*)plusMenuSelectedTitle;
- (NSString*)plusMenuRowTitleAt:(NSUInteger)index;
- (CGFloat)plusMenuTailXForTest;
- (CGFloat)plusMenuBodyHeightForTest;
- (CGFloat)plusMenuRowHeightForTest;
- (NSString*)plusMenuColorsForTest;
- (void)plusMenuKeyForTest:(unichar)key;
- (void)plusMenuOptionForTest:(BOOL)down;
@end
