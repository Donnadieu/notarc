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


// Ink box (top-down points, in the bar's own coordinates) of what's drawn in `r` that differs from the card colour
// sampled at `bg`: Arc's measurements are in the same units (its 1x shots, card origin at 0,0).
static NSRect InkBox(NSBitmapImageRep* rep, CGFloat scale, NSRect r, NSPoint bg, int thr) {
  auto px = ^(NSInteger x, NSInteger y) {
    NSColor* c = [[rep colorAtX:x y:y] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    return (c.redComponent + c.greenComponent + c.blueComponent) * 255.0 / 3;
  };
  double base = px((NSInteger)(bg.x * scale), (NSInteger)(bg.y * scale));
  NSInteger x0 = NSIntegerMax, y0 = NSIntegerMax, x1 = -1, y1 = -1;
  for (NSInteger y = (NSInteger)(NSMinY(r) * scale); y < (NSInteger)(NSMaxY(r) * scale) && y < rep.pixelsHigh; ++y)
    for (NSInteger x = (NSInteger)(NSMinX(r) * scale); x < (NSInteger)(NSMaxX(r) * scale) && x < rep.pixelsWide; ++x)
      if (fabs(px(x, y) - base) > thr) {
        x0 = MIN(x0, x), y0 = MIN(y0, y), x1 = MAX(x1, x), y1 = MAX(y1, y);
      }
  if (x1 < 0) return NSZeroRect;
  return NSMakeRect(x0 / scale, y0 / scale, (x1 - x0 + 1) / scale, (y1 - y0 + 1) / scale);
}

static NSView* ViewWithIdentifier(NSView* v, NSString* ident) {
  if ([v.identifier isEqualToString:ident]) return v;
  for (NSView* sub in v.subviews)
    if (NSView* f = ViewWithIdentifier(sub, ident)) return f;
  return nil;
}

static void TextsUnder(NSView* v, NSMutableArray<NSString*>* out) {
  if ([v isKindOfClass:NSTextField.class] && ((NSTextField*)v).stringValue.length) [out addObject:((NSTextField*)v).stringValue];
  if ([v isKindOfClass:NSButton.class] && ((NSButton*)v).title.length) [out addObject:((NSButton*)v).title];
  for (NSView* sub in v.subviews) TextsUnder(sub, out);
}

// Types `text` into the bar's field as a key press does: the field editor's text, the caret at its end, then the
// field's text-changed notification.
static void TypeInBar(MainWindowController* w, NSString* text) {
  NSTextField* field = [w valueForKey:@"_commandField"];
  field.stringValue = text;
  NSText* ed = [field currentEditor];
  ed.selectedRange = NSMakeRange(text.length, 0);
  [(id<NSTextFieldDelegate>)w controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification
                                                                                  object:field]];
}

// SELFTEST-CMDFIELD: Arc 1.177's command bar field (shots/arc/7/bar-new-tab-empty-*, bar-typed-exam-*,
// bar-info-click-light). Measured at 1x from the card's top-left. font: 18 pt medium. icon: a black magnifier, its
// glyph about (25,25)-(36,36). placeholder: "Search or Enter URL..." drawn from x 54, cap top at y 23. divider: a 1 pt
// line at y 63 (#dfe0e0 light). info: an (i) button, glyph about (W-41,24)-(W-26,38); a click shows a footer "We talk
// to your search engine to help us suggest results." with Search Settings… and Dismiss, and Dismiss hides it.
// complete: typing the start of an open tab's address fills in the rest, selected ("compl" + "ete-me.example");
// typing on keeps completing; Backspace takes the completion away and doesn't bring it back.
static void RunCommandFieldCheck(MainWindowController* w, void (^done)(void)) {
  BrowserClient::SetTestResponse("https://complete-me.example/",
                                 "<html><head><title>Complete Me</title></head><body>complete</body></html>");
  [w openInNewTab:@"https://complete-me.example/"];
  After(1.2, ^{
    [w openInNewTab:@"about:blank"];
    After(0.8, ^{
      [w showCommandBarForNewTab:YES];
      After(0.6, ^{
        NSWindow* bar = [w commandBarWindow];
        NSView* cv = bar.contentView;
        NSTextField* field = [w valueForKey:@"_commandField"];
        NSImageView* icon = [w valueForKey:@"_commandIcon"];
        NSFont* want = [NSFont systemFontOfSize:18 weight:NSFontWeightMedium];
        BOOL font = [field.font.fontName isEqualToString:want.fontName] && field.font.pointSize == 18;
        CGFloat W = NSWidth(cv.bounds), H = NSHeight(cv.bounds);
        [cv layoutSubtreeIfNeeded];
        // The blinking caret sits just left of the placeholder; keep it out of the measured ink.
        NSTextView* caretView = [field.currentEditor isKindOfClass:NSTextView.class] ? (NSTextView*)field.currentEditor : nil;
        NSColor* caretColor = caretView.insertionPointColor;
        caretView.insertionPointColor = NSColor.clearColor;
        NSBitmapImageRep* rep = [cv bitmapImageRepForCachingDisplayInRect:cv.bounds];
        [cv cacheDisplayInRect:cv.bounds toBitmapImageRep:rep];
        if (caretColor) caretView.insertionPointColor = caretColor;
        CGFloat scale = rep.pixelsWide / W;
        (void)H;
        NSPoint bg = NSMakePoint(W / 2, 8);
        NSRect ic = InkBox(rep, scale, NSMakeRect(8, 8, 40, 46), bg, 60);
        NSRect ph = InkBox(rep, scale, NSMakeRect(48, 8, 300, 46), bg, 40);
        NSRect ib = InkBox(rep, scale, NSMakeRect(W - 70, 8, 62, 46), bg, 40);
        NSRect dv = InkBox(rep, scale, NSMakeRect(W / 2 - 20, 50, 40, 24), bg, 12);
        NSColor* iconInk = [[rep colorAtX:(NSInteger)(NSMidX(ic) * scale) y:(NSInteger)(NSMidY(ic) * scale)]
            colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        auto near = ^(CGFloat a, CGFloat b) { return fabs(a - b) <= 2.5; };
        BOOL iconOK = [icon.image.accessibilityDescription ?: @"" length] >= 0 && NSWidth(ic) > 9 && NSWidth(ic) < 16 &&
                      near(NSMidX(ic), 30.5) && near(NSMidY(ic), 31);
        (void)iconInk;
        BOOL placeholder = [field.placeholderAttributedString.string ?: field.placeholderString isEqualToString:@"Search or Enter URL..."] && near(NSMinX(ph), 54) &&
                           near(NSMinY(ph), 23);
        BOOL divider = near(NSMinY(dv), 63) && NSHeight(dv) <= 1.6;
        NSButton* infoButton = (NSButton*)ViewWithIdentifier(cv, @"commandInfoButton");
        BOOL infoAt = infoButton && !infoButton.hidden && near(NSMidX(ib), W - 33.5) && near(NSMidY(ib), 31.5);
        [infoButton performClick:nil];
        NSView* footer = ViewWithIdentifier(cv, @"commandInfoFooter");
        NSMutableArray<NSString*>* texts = [NSMutableArray array];
        TextsUnder(footer, texts);
        BOOL footerShown = footer && !footer.isHiddenOrHasHiddenAncestor && NSHeight(footer.frame) >= 50 &&
                           [texts containsObject:@"We talk to your search engine to help us suggest results."] &&
                           [texts containsObject:@"Search Settings…"] && [texts containsObject:@"Dismiss"];
        NSButton* dismiss = nil;
        for (NSView* v in footer.subviews)
          if ([v isKindOfClass:NSButton.class] && [((NSButton*)v).title isEqualToString:@"Dismiss"]) dismiss = (NSButton*)v;
        [dismiss performClick:nil];
        BOOL info = infoAt && footerShown && footer.isHiddenOrHasHiddenAncestor;
        TypeInBar(w, @"compl");
        NSText* ed = [field currentEditor];
        NSString* s1 = field.stringValue;
        NSRange r1 = ed.selectedRange;
        TypeInBar(w, @"comple");
        NSString* s2 = field.stringValue;
        NSRange r2 = ed.selectedRange;
        TypeInBar(w, @"comple");  // Backspace: the selected completion is gone, the typed text stays
        NSString* s3 = field.stringValue;
        BOOL complete = [s1 isEqualToString:@"complete-me.example"] && NSEqualRanges(r1, NSMakeRange(5, 14)) &&
                        [s2 isEqualToString:@"complete-me.example"] && NSEqualRanges(r2, NSMakeRange(6, 13)) &&
                        [s3 isEqualToString:@"comple"];
        std::printf("SELFTEST-CMDFIELD font=%d icon=%d placeholder=%d divider=%d info=%d complete=%d\n", font, iconOK,
                    placeholder, divider, info, complete);
        if (!font || !iconOK || !placeholder || !divider || !info || !complete)
          std::printf("SELFTEST-CMDFIELD-DEBUG font=%s/%.1f W=%.0f icon=%s ph=%s i=%s div=%s infoButton=%d footer=%d "
                      "texts=%s s1=%s %s s2=%s %s s3=%s\n",
                      field.font.fontName.UTF8String, field.font.pointSize, W, NSStringFromRect(ic).UTF8String,
                      NSStringFromRect(ph).UTF8String, NSStringFromRect(ib).UTF8String, NSStringFromRect(dv).UTF8String,
                      infoButton != nil, footer != nil, [texts componentsJoinedByString:@"|"].UTF8String, s1.UTF8String,
                      NSStringFromRange(r1).UTF8String, s2.UTF8String, NSStringFromRange(r2).UTF8String, s3.UTF8String);
        std::fflush(stdout);
        [w hideCommandBar];
        done();
      });
    });
  });
}

void RunCommandBarParityChecks(MainWindowController* w, void (^done)(void)) {
  RunCommandBarChecks(w, ^{ RunCommandFieldCheck(w, done); });
}

BOOL RunCommandBarParitySelfTest(MainWindowController* window, NSString* only, void (^done)(void)) {
  if ([only isEqualToString:@"cmdfield"]) {
    After(3, ^{ RunCommandFieldCheck(window, done); });
    return YES;
  }
  if (![@[ @"cmdbar7", @"cmdbarurl", @"cmdactions" ] containsObject:only ?: @""]) return NO;
  After(3, ^{ RunCommandBarChecks(window, done); });
  return YES;
}
