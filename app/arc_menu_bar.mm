#import "app/arc_menu_bar.h"

#import "app/settings.h"
#import "app/shortcuts.h"

// The layout, one line per menu item, top to bottom:
//   "# Title"                a menu in the bar ("# " is the app menu)
//   "> Title" ... "<"        a submenu
//   "---"                    a separator
//   "Title | sel:#tag | keys" an Arc command: its title and keys (none when blank), on NotArc's command `sel`
//   "+sel:#tag" / "+@Title"  a NotArc-only command (or submenu) kept as it is, next to the Arc commands it goes with
//   "+Title | sel | keys"    the same, with a new title or keys (a key Arc gives to another command)
//   "~..."                   hidden, its keys still work (Arc hides these too)
// Keys: ⇤ is Shift+Tab's own character (Arc's Tab Switcher (backward) is ⌃⇧ and it).
//   "@..."                   an alternate (shown while the extra modifier is held)
//   "!Title | keys"          an Arc command NotArc doesn't have yet (the MENUBAR check lists these)
//   "=Services"              macOS's Services submenu
//   "-@Title"                a NotArc submenu whose commands moved elsewhere
// Arc's account and company items (Share Arc, Sign Out, Privacy Policy, Send to Dia, Contact the Team, Visit Help
// Center) have no NotArc counterpart and aren't listed.
static NSString* const kLayout = @R"(
# 
About NotArc | orderFrontStandardAboutPanel:
---
Settings… | showSettings: | ⌘,
+showPasswords:
Set as Default Browser | setAsDefaultBrowser:
---
Import from Another Browser… | importEverythingFromArcMenu:
+importBookmarksFromMenu:
+importHistoryFromMenu:
+importPasswordsFromMenu:
+importArcHistoryFromMenu:
Check for Updates… | checkForUpdates:
---
=Services
---
Hide NotArc | hide: | ⌘H
Hide Other Windows | hideOtherApplications: | ⌥⌘H
Show All | unhideAllApplications:
---
Quit NotArc | terminate: | ⌘Q
# File
New Tab… | newTab: | ⌘T
New Window | newWindow: | ⌘N
Blank Window | newBlankWindow: | ⌃⌘N
New Incognito Window | newIncognitoWindow: | ⇧⌘N
New Little Window | newLittleWindow: | ⌥⌘N
Restore Last Closed Tab | reopenLastArchived: | ⇧⌘T
+undoCloseTab:
+showAllLittleWindows:
+closeAllLittleWindows:
+reopenClosedPeek:
+peekEmail:
---
Open Command Bar | openLocation: | ⌘L
---
New Profile | newProfileForSpace:
New Note | newNote: | ⌃⇧N
New Easel | newEasel: | ⌃⇧E
+exportNoteAsMarkdown:
+copyNoteAsMarkdown:
+addEaselText:
+Capture to Easel | captureToEasel: |
+captureAreaToEasel:
+captureFullPageToEasel:
+liveClipToEasel:
+refreshLiveClipsFromMenu:
---
Close Window | performClose: | ⇧⌘W
Archive Tab | closeTab: | ⌘W
---
Share… | sharePage:
Capture… | captureArea: | ⇧⌘2
Capture Full Page | captureFullPage:
Capture in Portrait Mode | capturePortrait:
+captureVisiblePage:
-@Capture
Save Page As | savePageAs: | ⇧⌘S
Print | printPage: | ⌘P
# Edit
Undo | undo: | ⌘Z
Redo | redo: | ⇧⌘Z
---
Cut | cut: | ⌘X
Copy | copy: | ⌘C
Copy URL | copyCurrentURL: | ⇧⌘C
Copy URL as Markdown | copyCurrentURLAsMarkdown: | ⌥⇧⌘C
Copy URL as Quote | copyCurrentURLAsQuote: | ⌃⇧⌘C
+copyCleanLink:
+copyPageAsMarkdown:
Paste | paste: | ⌘V
Paste and Match Style | pasteAsPlainText: | ⇧⌘V
+pasteAndGo:
Delete | delete:
Select All | selectAll: | ⌘A
---
+@AutoFill
---
> Find
Find… | findInPage: | ⌘F
Find and Replace | performFindPanelAction:#12 | ⌥⌘F
Find Next | findNext: | ⌘G
Find Previous | findPrevious: | ⇧⌘G
Use Selection to Find | useSelectionToFind:
Jump to Selection | jumpToSelection: | ⌘J
<
> Spelling and Grammar
Show Spelling and Grammar | showGuessPanel: | ⌘:
Check Document Now | checkSpelling: | ⌘;
---
Check Spelling While Typing | toggleContinuousSpellChecking:
Check Grammar With Spelling | toggleGrammarChecking:
Correct Spelling Automatically | toggleAutomaticSpellingCorrection:
<
> Substitutions
Show Substitutions | orderFrontSubstitutionsPanel:
---
Smart Copy/Paste | toggleSmartInsertDelete:
Smart Quotes | toggleAutomaticQuoteSubstitution:
Smart Dashes | toggleAutomaticDashSubstitution:
Smart Links | toggleAutomaticLinkDetection:
Data Detectors | toggleAutomaticDataDetection:
Text Replacement | toggleAutomaticTextReplacement:
<
> Transformations
Make Upper Case | uppercaseWord:
Make Lower Case | lowercaseWord:
Capitalize | capitalizeWord:
<
> Speech
Start Speaking | startSpeaking:
Stop Speaking | stopSpeaking:
<
> Format
> Font
Bold | addFontTrait:#2 | ⌘B
Italic | addFontTrait:#1 | ⌘I
Underline | underline: | ⌘U
---
+modifyFont:#3
+modifyFont:#4
+orderFrontFontPanel:
<
---
+noteToggleStrikethrough:
+noteFormatBlock:#0
+noteFormatBlock:#1
+noteFormatBlock:#2
+noteFormatBlock:#3
+noteToggleBulletList:
+noteToggleNumberedList:
+noteToggleChecklist:
+noteAddLink:
<
# View
> Appearance
Websites, Easels, and Notes will use: | webAppearanceLabel:
Automatic | setWebAppearance:#0
Light | setWebAppearance:#1
Dark | setWebAppearance:#2
<
---
Show/Hide Sidebar | toggleSidebar: | ⌘S
~Show/Hide Toolbar | toggleToolbar: | ⇧⌘D
~Expand Pinned Section | expandPinnedSection:
~Collapse Pinned Section | collapsePinnedSection:
+toggleSpaceHeader:
---
Stop Loading | stopLoadingPage: | ⌘.
Refresh the Page | reloadPage: | ⌘R
@Force Refresh the Page | hardReload: | ⇧⌘R
Clear Cookies and Refresh | clearCookiesAndRefresh:
Clear Cache and Refresh | clearCacheAndRefresh:
---
Add Split View | addVerticalSplit: | ⌃⇧=
Close this Split Pane | closeSplitPane: | ⌃⇧-
Separate Page from Split View | separatePageFromSplit:
Expand Current Split | toggleMaximizePane:
+addHorizontalSplit:
+addLeftSplit:
+addTopSplit:
+flipSplitLayout:
+newNoteInSplitView:
+focusNextPane:
+focusPreviousPane:
+focusPaneFromMenu:#0
+focusPaneFromMenu:#1
+focusPaneFromMenu:#2
+focusPaneFromMenu:#3
+shareSplitView:
---
Zoom to Actual Size | actualSize: | ⌘0
Zoom In | zoomIn: | ⌘+
~Zoom In | zoomIn: | ⌘=
Zoom Out | zoomOut: | ⌘-
---
Cast | castPage:
---
> Developer
View Source | viewPageSource: | ⌥⌘U
Developer Tools | toggleDevTools: | ⌥⌘I
Inspect Elements | inspectElements: | ⌥⌘C
JavaScript Console | showJavaScriptConsole: | ⌥⌘J
Network Inspector | networkInspector:
Allow JavaScript from Apple Events | toggleJavaScriptFromAppleEvents:
Toggle Developer Mode | toggleDeveloperMode: | ⌃D
+resetDeveloperModeSites:
<
---
Enter/Exit Full Screen | toggleFullScreen: | ⌃⌘F
+toggleFocusMode:
Exit | exit: | ⎋
---
+translatePage:
+toggleCalendar:
+showAskOnPage:
+summarizePage:
+tidyTabTitle:
+showSiteSettings:
+resetSitePermissions:
+toggleMuteCurrentTab:
---
+editBoost:
+zapElements:
+toggleBoost:
# Spaces
New Space… | newSpace:
Edit Theme… | editThemeColor:
Rename Space | renameCurrentSpace:
Change Profile | changeProfileForCurrentSpace:
+changeSpaceIcon:
+deleteCurrentSpace:
---
Next Space | nextSpace: | ⌥⌘→
Previous Space | previousSpace: | ⌥⌘←
+moveSpaceUp:
+moveSpaceDown:
---
+selectSpaceFromMenu:#0
+selectSpaceFromMenu:#1
+selectSpaceFromMenu:#2
+selectSpaceFromMenu:#3
+selectSpaceFromMenu:#4
+selectSpaceFromMenu:#5
+selectSpaceFromMenu:#6
+selectSpaceFromMenu:#7
+selectSpaceFromMenu:#8
---
Manage Spaces… | toggleSpaceManager:
# Tabs
New Tab… | newTab: | ⌘T
Pin/Unpin Tab | togglePin: | ⌘D
+toggleFavorite:
Open Little Window or Peek in… | openInMainWindow: | ⌘O
New Folder… | newFolder:
~Duplicate | duplicateCurrentItem:
~Rename Current Item | renameCurrentItem:
---
Next Tab | nextTab: | ⌥⌘↓
Previous Tab | previousTab: | ⌥⌘↑
~Tab Switcher (forward) | switchToRecentTab: | ⌃⇥
~Tab Switcher (backward) | switchToRecentTabBackward: | ⌃⇧⇤
~Cycle Tab Forward | cycleTabForward: | ⌃⌘→
~Cycle Tab Backward | cycleTabBackward: | ⌃⌘←
~+selectTabFromMenu:#0
~+selectTabFromMenu:#1
~+selectTabFromMenu:#2
~+selectTabFromMenu:#3
~+selectTabFromMenu:#4
~+selectTabFromMenu:#5
~+selectTabFromMenu:#6
~+selectTabFromMenu:#7
~+selectTabFromMenu:#8
Reveal Tab in Sidebar | revealCurrentTabInSidebar:
---
Clear Unpinned Tabs | clearToday: | ⇧⌘K
Reset all tabs in this Space | resetAllPinnedTabs:
+resetPinnedTab:
+replacePinnedURL:
+tidyTodayTabs:
# Archive
Go Back | goBack: | ⌘[
~Go Back | goBack: | ⌘←
Go Forward | goForward: | ⌘]
~Go Forward | goForward: | ⌘→
---
View History | showHistory: | ⌘Y
View Archive | showArchive:
Clear Archive | clearArchive:
+clearHistory:
+clearBrowsingData:
# Extensions
Add Extension… | openChromeWebStore:
Manage Extensions… | manageExtensions:
+installExtension:
+importArcExtensionsFromMenu:
# Window
Minimize Window | performMiniaturize: | ⌘M
@Minimize All | miniaturizeAll: | ⌥⌘M
Zoom | performZoom:
---
View Library | showLibrary: | ⇧⌘L
View Downloads | showDownloads: | ⇧⌘J
View Easels & Notes | showEaselsAndNotes:
View Media | showMediaLibrary:
View Boosts | showBoostsLibrary:
---
Bring All to Front | arrangeInFront:
# Help
Getting Started | showGettingStarted:
Essential Keyboard Shortcuts | showKeyboardShortcuts:
Release Notes | showReleaseNotes:
Restore Data | restoreData:
Export Notes | exportAllNotes:
---
> Troubleshooting
Open Task Manager | openTaskManager:
---
Reveal NotArc Data | revealAppData:
Copy NotArc Info | copyAppInfo:
<
)";

static NSMutableArray<NSString*>* gNotBuilt;
static NSMutableArray<NSString*>* gLeftOver;
NSArray<NSString*>* ArcMenuItemsNotBuilt(void) { return gNotBuilt ?: @[]; }
NSArray<NSString*>* MenuItemsLeftOver(void) { return gLeftOver ?: @[]; }

static NSString* PoolKey(NSMenuItem* i) {
  if (i.submenu || !i.action) return [@"@" stringByAppendingString:i.title];  // AppKit gives submenus submenuAction:
  return [NSString stringWithFormat:@"%@#%ld", NSStringFromSelector(i.action), (long)i.tag];
}

static NSString* Trim(NSString* s) {
  return [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
}

// "⌥⇧⌘C" -> key and modifiers. A shifted letter is stored upper-case (as the rest of NotArc's menu does), except on
// an alternate, which must share its key with the item it stands in for.
static void ParseKeys(NSString* keys, BOOL alternate, NSString** key, NSEventModifierFlags* mods) {
  NSEventModifierFlags m = 0;
  NSUInteger i = 0;
  for (; i < keys.length; ++i) {
    unichar c = [keys characterAtIndex:i];
    if (c == 0x2303) m |= NSEventModifierFlagControl;       // ⌃
    else if (c == 0x2325) m |= NSEventModifierFlagOption;   // ⌥
    else if (c == 0x21E7) m |= NSEventModifierFlagShift;    // ⇧
    else if (c == 0x2318) m |= NSEventModifierFlagCommand;  // ⌘
    else break;
  }
  NSString* rest = [keys substringFromIndex:i];
  NSDictionary* names = @{@"←" : @(NSLeftArrowFunctionKey), @"→" : @(NSRightArrowFunctionKey),
                          @"↑" : @(NSUpArrowFunctionKey), @"↓" : @(NSDownArrowFunctionKey), @"⇥" : @('\t'), @"⇤" : @(0x19),
                          @"↩" : @('\r'), @"⌫" : @(0x08), @"⎋" : @(0x1b)};
  NSString* k = rest.lowercaseString;
  if (names[rest]) {
    unichar c = (unichar)[names[rest] unsignedShortValue];
    k = [NSString stringWithCharacters:&c length:1];
  }
  NSCharacterSet* letters = NSCharacterSet.lowercaseLetterCharacterSet;
  if (!alternate && (m & NSEventModifierFlagShift) && k.length == 1 && [letters characterIsMember:[k characterAtIndex:0]]) {
    k = k.uppercaseString;
    m &= ~NSEventModifierFlagShift;
  }
  *key = k;
  *mods = k.length ? m : 0;
}

static void TidySeparators(NSMenu* menu) {
  BOOL lastWasSeparator = YES;  // drops leading ones
  for (NSMenuItem* i in [menu.itemArray copy]) {
    if (i.isSeparatorItem && lastWasSeparator) [menu removeItem:i];
    else if (!i.isHidden) lastWasSeparator = i.isSeparatorItem;
    if (i.submenu) {
      TidySeparators(i.submenu);
      // A submenu whose every command is still to be built goes; macOS's Services menu is empty until macOS fills it.
      if (!i.submenu.numberOfItems && i.menu && i.submenu != NSApp.servicesMenu) [menu removeItem:i];
    }
  }
  while (menu.itemArray.lastObject.isSeparatorItem) [menu removeItem:menu.itemArray.lastObject];
}

static void Collect(NSMenu* menu, NSMutableDictionary<NSString*, NSMutableArray*>* pool, NSMapTable* oldPaths) {
  for (NSMenuItem* i in menu.itemArray) {
    if (i.isSeparatorItem) continue;
    NSString* k = PoolKey(i);
    if (!pool[k]) pool[k] = [NSMutableArray array];
    [pool[k] addObject:i];
    if (i.action) [oldPaths setObject:ShortcutPath(i) forKey:i];
    if (i.submenu) Collect(i.submenu, pool, oldPaths);
  }
}

static BOOL Within(NSMenuItem* i, NSSet* placed) {
  for (NSMenuItem* p = i; p; p = p.menu.supermenu ? [p.menu.supermenu itemAtIndex:[p.menu.supermenu indexOfItemWithSubmenu:p.menu]] : nil)
    if ([placed containsObject:p]) return YES;
  return NO;
}

void ArrangeMenuBarLikeArc(NSMenu* bar) {
  NSMutableDictionary<NSString*, NSMutableArray*>* pool = [NSMutableDictionary dictionary];
  NSMapTable* oldPaths = [NSMapTable strongToStrongObjectsMapTable];
  for (NSMenuItem* top in bar.itemArray)
    if (top.submenu) Collect(top.submenu, pool, oldPaths);
  NSMutableDictionary<NSString*, NSMenuItem*>* used = [NSMutableDictionary dictionary];
  NSMutableSet* placed = [NSMutableSet set];
  NSMutableSet* dropped = [NSMutableSet set];
  gNotBuilt = [NSMutableArray array];

  NSMenu* newBar = [NSMenu new];
  NSMutableArray<NSMenu*>* stack = [NSMutableArray array];
  for (NSString* raw in [kLayout componentsSeparatedByString:@"\n"]) {
    NSString* line = [raw stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
    if (!Trim(line).length) continue;
    if ([line hasPrefix:@"# "] || [line isEqualToString:@"#"]) {
      NSString* title = line.length > 2 ? [line substringFromIndex:2] : @"";
      NSMenuItem* top = [NSMenuItem new];
      top.title = title;
      top.submenu = [[NSMenu alloc] initWithTitle:title];
      [newBar addItem:top];
      [stack removeAllObjects];
      [stack addObject:top.submenu];
      continue;
    }
    NSMenu* menu = stack.lastObject;
    if ([line isEqualToString:@"---"]) { [menu addItem:NSMenuItem.separatorItem]; continue; }
    if ([line isEqualToString:@"<"]) { [stack removeLastObject]; continue; }
    if ([line hasPrefix:@"> "]) {
      NSString* title = [line substringFromIndex:2];
      NSMenuItem* parent = [menu addItemWithTitle:title action:nil keyEquivalent:@""];
      parent.submenu = [[NSMenu alloc] initWithTitle:title];
      [stack addObject:parent.submenu];
      continue;
    }
    if ([line isEqualToString:@"=Services"]) {
      NSMenuItem* s = [menu addItemWithTitle:@"Services" action:nil keyEquivalent:@""];
      s.submenu = [[NSMenu alloc] initWithTitle:@"Services"];
      NSApp.servicesMenu = s.submenu;
      continue;
    }
    if ([line hasPrefix:@"-@"]) {
      for (NSMenuItem* i in pool[[line substringFromIndex:1]]) [dropped addObject:i];
      continue;
    }
    if ([line hasPrefix:@"!"]) {
      NSString* title = Trim([line substringFromIndex:1]);
      NSRange bar = [title rangeOfString:@"|"];
      if (bar.location != NSNotFound) title = Trim([title substringToIndex:bar.location]);
      [gNotBuilt addObject:[NSString stringWithFormat:@"%@/%@", menu.title, title]];
      continue;
    }
    BOOL hidden = [line hasPrefix:@"~"];
    if (hidden) line = [line substringFromIndex:1];
    BOOL alternate = [line hasPrefix:@"@"] && ![line hasPrefix:@"@@"];
    if (alternate) line = [line substringFromIndex:1];
    BOOL extra = [line hasPrefix:@"+"];
    if (extra) line = [line substringFromIndex:1];
    NSArray* f = [line componentsSeparatedByString:@"|"];
    NSString* title = f.count > 1 ? Trim(f[0]) : nil;
    NSString* sel = Trim(f.count > 1 ? f[1] : f[0]);
    NSString* keys = f.count > 2 ? Trim(f[2]) : nil;
    NSString* poolKey = [sel hasPrefix:@"@"] || [sel containsString:@"#"] ? sel : [sel stringByAppendingString:@"#0"];
    NSMenuItem* item = nil;
    for (NSMenuItem* candidate in pool[poolKey])
      if (![placed containsObject:candidate]) { item = candidate; break; }
    if (item) {
      [item.menu removeItem:item];
    } else if (used[poolKey]) {
      item = [used[poolKey] copy];  // the same command in a second menu (New Tab… in File and Tabs)
    } else {
      NSArray* parts = [sel componentsSeparatedByString:@"#"];
      item = [[NSMenuItem alloc] initWithTitle:title ?: sel action:NSSelectorFromString(parts[0]) keyEquivalent:@""];
      if (parts.count > 1) item.tag = [parts[1] integerValue];
    }
    [placed addObject:item];
    if (!used[poolKey]) used[poolKey] = item;
    if (title) item.title = title;
    if (title || keys) {  // Arc's keys, or none when Arc has none
      NSString* key;
      NSEventModifierFlags mods;
      ParseKeys(keys ?: @"", alternate, &key, &mods);
      item.keyEquivalent = key;
      item.keyEquivalentModifierMask = mods;
    }
    if (alternate) item.alternate = YES;
    if (hidden) {
      item.hidden = YES;
      if (@available(macOS 12.0, *)) item.allowsKeyEquivalentWhenHidden = YES;
    }
    [menu addItem:item];
  }

  gLeftOver = [NSMutableArray array];
  for (NSString* k in pool)
    for (NSMenuItem* i in pool[k])
      if (![placed containsObject:i] && ![dropped containsObject:i] && !Within(i, placed) && !Within(i, dropped))
        [gLeftOver addObject:[NSString stringWithFormat:@"%@ (%@)", i.title, k]];

  for (NSMenuItem* top in newBar.itemArray) TidySeparators(top.submenu);
  for (NSMenuItem* top in newBar.itemArray) TidySeparators(top.submenu);  // again, for a submenu that went
  NSMenu* windowMenu = [newBar itemWithTitle:@"Window"].submenu;
  NSMenu* helpMenu = [newBar itemWithTitle:@"Help"].submenu;
  [bar removeAllItems];
  for (NSMenuItem* top in [newBar.itemArray copy]) {
    [newBar removeItem:top];
    [bar addItem:top];
  }
  NSApp.windowsMenu = windowMenu;
  NSApp.helpMenu = helpMenu;

  // A shortcut the person set on a command that moved stays with the command.
  NSDictionary* overrides = SettingObject(@"shortcutOverrides");
  if ([overrides isKindOfClass:NSDictionary.class] && overrides.count) {
    NSMutableDictionary* moved = [overrides mutableCopy];
    BOOL changed = NO;
    for (NSMenuItem* i in oldPaths) {
      NSString *was = [oldPaths objectForKey:i], *now = ShortcutPath(i);
      if (![was isEqualToString:now] && overrides[was] && !overrides[now]) {
        moved[now] = overrides[was];
        [moved removeObjectForKey:was];
        changed = YES;
      }
    }
    if (changed) SettingSetObject(@"shortcutOverrides", moved);
  }
}
