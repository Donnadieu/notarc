// The menu bar in Arc's order: Arc's menus, items, titles and keys (Arc 1.177's MainMenu.nib, as its live menu shows
// them), with NotArc's own commands placed next to the Arc commands they belong with.
#pragma once
#import <Cocoa/Cocoa.h>

// Rearranges the menu bar built by -[AppDelegate buildMenu] (call it before ApplyShortcutOverrides). A user's saved
// shortcut for a command that moved follows it to its new menu path.
void ArrangeMenuBarLikeArc(NSMenu* bar);

// For the MENUBAR self-test: Arc's commands NotArc doesn't have yet, and NotArc commands the layout forgot.
NSArray<NSString*>* ArcMenuItemsNotBuilt(void);
NSArray<NSString*>* MenuItemsLeftOver(void);
