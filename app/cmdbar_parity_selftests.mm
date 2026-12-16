#import "app/cmdbar_parity_selftests.h"

#include <cstdio>

#import "app/browser_client.h"
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
#import "app/main_window.h"

static void After(double secs, dispatch_block_t b) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
}

// Every leaf command of the menu bar: title and action, the way a person sees them.
static void LeafCommands(NSMenu* menu, NSMutableArray<NSMenuItem*>* out) {
  for (NSMenuItem* mi in menu.itemArray) {
    if (mi.submenu) {
      LeafCommands(mi.submenu, out);
      continue;
    }
    if (mi.isSeparatorItem || !mi.action || !mi.title.length || mi.hidden) continue;
    [out addObject:mi];
  }
}

// SELFTEST-CMDBARURL: Cmd+L (File > Open Command Bar) edits the shown tab's address, as in Arc: the bar opens on the
// address pill (compact), its field holds the tab's full URL (url) and all of it is selected (selected), so typing
// replaces it. noCopyButton: Arc's bar has no copy button (Copy URL lives in the address pill and Shift+Cmd+C);
// copies: Cmd+C in the bar copies that selected URL (Copy is enabled and the selection is the whole URL).
// SELFTEST-CMDACTIONS: Arc's command bar finds its menu commands by name. Every menu bar command (but New Tab and Open
// Command Bar, which is where you already are) comes up as an action row when you type its name; all=1 when none is
// missing (missing=N names them in the debug line).
// Every button under `v` whose title, tooltip or accessibility label mentions copying.
static void CopyButtons(NSView* v, NSMutableArray<NSButton*>* out) {
  if ([v isKindOfClass:NSButton.class]) {
    NSButton* b = (NSButton*)v;
    NSString* words = [NSString stringWithFormat:@"%@ %@ %@ %@", b.title ?: @"", b.toolTip ?: @"",
                                                 b.accessibilityLabel ?: @"", NSStringFromSelector(b.action) ?: @""];
    if ([words.lowercaseString containsString:@"copy"]) [out addObject:b];
  }
  for (NSView* sub in v.subviews) CopyButtons(sub, out);
}

static void RunCommandBarChecks(MainWindowController* w, void (^done)(void)) {
  BrowserClient::SetTestResponse("https://cmdbar-url.example/",
                                 "<html><head><title>Cmd Bar URL</title></head><body>u</body></html>");
  [w openInNewTab:@"https://cmdbar-url.example/page?q=1"];
  After(2, ^{
    NSString* tabURL = [w currentURL];
    // The menu bar's Cmd+L item, sent to the window as the key window's responder chain would (hidden test windows
    // aren't key).
    NSMutableArray<NSMenuItem*>* all = [NSMutableArray array];
    LeafCommands(NSApp.mainMenu, all);
    NSMenuItem* cmdL = nil;
    for (NSMenuItem* mi in all)
      if ([mi.keyEquivalent isEqualToString:@"l"] && mi.keyEquivalentModifierMask == NSEventModifierFlagCommand) cmdL = mi;
    if (cmdL) [w performSelector:cmdL.action withObject:cmdL];
    After(0.5, ^{
      NSTextField* field = [w valueForKey:@"_commandField"];
      NSText* editor = field.currentEditor;
      NSString* geo = w.commandBarGeometry;
      BOOL compact = [geo hasPrefix:@"compact=1 onPill=1"];
      BOOL url = tabURL.length && [field.stringValue isEqualToString:tabURL];
      BOOL selected = editor && editor.selectedRange.location == 0 && editor.selectedRange.length == field.stringValue.length &&
                      field.stringValue.length > 0;
      NSMutableArray<NSButton*>* copyButtons = [NSMutableArray array];
      CopyButtons([w commandBarWindow].contentView, copyButtons);
      BOOL noCopyButton = [w commandBarWindow].isVisible && copyButtons.count == 0;
      // Cmd+C there: the Edit menu's Copy is enabled in the bar's field and the selection it copies is the whole URL
      // (the real pasteboard is left alone in tests).
      NSMenuItem* copyItem = [[NSMenuItem alloc] initWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
      BOOL copyEnabled = [editor respondsToSelector:@selector(validateMenuItem:)] &&
                         [(id<NSMenuItemValidation>)editor validateMenuItem:copyItem];
      NSString* selectedText = editor && NSMaxRange(editor.selectedRange) <= editor.string.length
                                   ? [editor.string substringWithRange:editor.selectedRange]
                                   : @"";
      BOOL copies = copyEnabled && [selectedText isEqualToString:tabURL];
      [w hideCommandBar];
      std::printf("SELFTEST-CMDBARURL cmdL=%d compact=%d url=%d selected=%d noCopyButton=%d copies=%d\n",
                  cmdL.action == @selector(openLocation:), compact, url, selected, noCopyButton, copies);
      if (!noCopyButton || !copies)
        std::printf("SELFTEST-CMDBARURL-DEBUG copyButtons=%lu copyEnabled=%d selected=%s\n",
                    (unsigned long)copyButtons.count, copyEnabled, selectedText.UTF8String);
      if (!compact || !url || !selected)
        std::printf("SELFTEST-CMDBARURL-DEBUG tab=%s field=%s sel=%lu+%lu geo=%s\n", tabURL.UTF8String ?: "-",
                    field.stringValue.UTF8String, (unsigned long)editor.selectedRange.location,
                    (unsigned long)editor.selectedRange.length, geo.UTF8String);

      NSMutableArray<NSMenuItem*>* leaves = [NSMutableArray array];
      LeafCommands(NSApp.mainMenu, leaves);
      NSMutableArray* missing = [NSMutableArray array];
      NSUInteger checked = 0;
      for (NSMenuItem* mi in leaves) {
        if (mi.action == @selector(newTab:) || mi.action == @selector(openLocation:)) continue;
        if ([mi.menu.title isEqualToString:@"Services"] || [mi.menu.title isEqualToString:@"Open Recent"]) continue;
        ++checked;
        BOOL found = NO;
        for (NSDictionary* d in [w commandSuggestionsFor:mi.title])
          if ([d[@"kind"] isEqual:@"action"] && [d[@"title"] isEqualToString:mi.title]) found = YES;
        if (!found) [missing addObject:[NSString stringWithFormat:@"%@/%@", mi.menu.title, mi.title]];
      }
      std::printf("SELFTEST-CMDACTIONS all=%d checked=%d\n", missing.count == 0 && checked > 50, (int)checked);
      if (missing.count)
        std::printf("SELFTEST-CMDACTIONS-DEBUG missing=%lu %s\n", (unsigned long)missing.count,
                    [missing componentsJoinedByString:@"; "].UTF8String);
      std::fflush(stdout);
      BrowserClient::SetTestResponse("https://cmdbar-url.example/", "");
      done();
    });
  });
}

void RunCommandBarParityChecks(MainWindowController* w, void (^done)(void)) { RunCommandBarChecks(w, done); }

BOOL RunCommandBarParitySelfTest(MainWindowController* window, NSString* only, void (^done)(void)) {
  if (![@[ @"cmdbar7", @"cmdbarurl", @"cmdactions" ] containsObject:only ?: @""]) return NO;
  After(3, ^{ RunCommandBarChecks(window, done); });
  return YES;
}
