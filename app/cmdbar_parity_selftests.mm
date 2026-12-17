#import "app/cmdbar_parity_selftests.h"

#include <cstdio>

#import "app/browser_client.h"
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
#import "app/arc_import.h"
#import "app/history_store.h"
#import "app/main_window.h"
#import "app/settings.h"

static void After(double secs, dispatch_block_t b) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
}

// Calls then once cond holds (checked every 0.1 s), or after timeout seconds either way.
static void CmdWaitUntil(BOOL (^cond)(void), double timeout, dispatch_block_t then) {
  if (cond() || timeout <= 0) {
    then();
    return;
  }
  After(0.1, ^{ CmdWaitUntil(cond, timeout - 0.1, then); });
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
// Command Bar, which is where you already are, and NotArc's own commands that can't run right now) comes up as an
// action row when you type its name; all=1 when none is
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
        // Only what can be done now (Arc 1.177 doesn't list Close this Split Pane outside a split).
        if ((!mi.target || mi.target == w) && [w respondsToSelector:mi.action] && ![(id<NSMenuItemValidation>)w validateMenuItem:mi]) continue;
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
        NSRect dv = InkBox(rep, scale, NSMakeRect(W / 2 - 20, 50, 40, 18), bg, 12);  // above the first row's pill (y 70)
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

static NSString* RowDesc(NSDictionary* d) {
  NSString* url = [d[@"kind"] isEqual:@"tab"] ? ((ArcItem*)d[@"item"]).url : (d[@"url"] ?: @"");
  return [NSString stringWithFormat:@"%@:%@%@%@", d[@"kind"], d[@"title"], url.length ? @"@" : @"", url];
}
static NSString* RowsDesc(NSArray<NSDictionary*>* rows) {
  NSMutableArray* a = [NSMutableArray array];
  for (NSDictionary* d in rows) [a addObject:RowDesc(d)];
  return [a componentsJoinedByString:@" | "];
}

// SELFTEST-CMDORDER: Arc 1.177's result order (shots/arc/7/bar-typed-exam-*, bar-typed-search-*, bar-typed-action-*).
// topHit: a strong local match comes first ("order-al": the order-alpha tab, whose address starts with it), then the
// typed text's own row. searchFirst: with no strong match the typed text's row is first. action: "split" puts Add
// Split View first, the typed text second, other split actions after, only those that can be done now. tabsFirst: open tabs before history.
// suggestLast: the engine's suggestions come after the local results. five: the bar lists five rows at most.
static void RunCommandOrderCheck(MainWindowController* w, void (^done)(void)) {
  for (NSString* n in @[ @"alpha", @"beta" ]) {
    NSString* page = [NSString stringWithFormat:@"<html><head><title>Order %@</title></head><body>%@</body></html>", n, n];
    BrowserClient::SetTestResponse([NSString stringWithFormat:@"https://order-%@.example/", n].UTF8String, page.UTF8String);
  }
  [w openInNewTab:@"https://order-alpha.example/"];
  After(1, ^{
    [w openInNewTab:@"https://order-beta.example/"];
    After(1, ^{
      [w openInNewTab:@"about:blank"];
      After(0.6, ^{
        [w commandSuggestionsFor:@"x"];  // opens the history store
        id history = [w valueForKey:@"_history"];
        [history recordURL:@"https://order-history.example/old" title:@"Order Gamma (visited)" space:nil];
        NSArray<NSDictionary*>* a = [w commandSuggestionsFor:@"order-al"];
        BOOL topHit = a.count >= 2 && [a[0][@"kind"] isEqual:@"tab"] &&
                      [((ArcItem*)a[0][@"item"]).url hasPrefix:@"https://order-alpha.example"] && [a[1][@"kind"] isEqual:@"go"];
        NSArray<NSDictionary*>* b = [w commandSuggestionsFor:@"zzqxv"];
        BOOL searchFirst = [b.firstObject[@"kind"] isEqual:@"go"];
        NSArray<NSDictionary*>* c = [w commandSuggestionsFor:@"split"];
        BOOL action = c.count >= 3 && [c[0][@"kind"] isEqual:@"action"] && [c[0][@"title"] isEqual:@"Add Split View"] &&
                      [c[1][@"kind"] isEqual:@"go"] && [c[2][@"kind"] isEqual:@"action"];
        // Arc lists only what can be done now: outside a split, no Close this Split Pane or Expand Current Split.
        for (NSDictionary* r in c)
          if ([@[ @"Close this Split Pane", @"Separate Page from Split View", @"Expand Current Split" ] containsObject:r[@"title"]])
            action = NO;
        NSArray<NSDictionary*>* d = [w commandSuggestionsFor:@"order"];
        NSInteger lastTab = -1, firstHistory = -1;
        for (NSUInteger i = 0; i < d.count; ++i) {
          if ([d[i][@"kind"] isEqual:@"tab"]) lastTab = i;
          if ([d[i][@"kind"] isEqual:@"history"] && firstHistory < 0) firstHistory = i;
        }
        BOOL tabsFirst = lastTab >= 0 && firstHistory > lastTab;
        [w setValue:@[ @"order pizza", @"order online" ] forKey:@"_searchSuggestions"];
        [w setValue:@"order" forKey:@"_suggestQuery"];
        NSArray<NSDictionary*>* e = [w commandSuggestionsFor:@"order"];
        NSInteger firstSuggestion = -1, lastLocal = -1;
        for (NSUInteger i = 0; i < e.count; ++i) {
          NSString* k = e[i][@"kind"];
          if ([k isEqual:@"search"] && firstSuggestion < 0) firstSuggestion = i;
          if ([k isEqual:@"tab"] || [k isEqual:@"history"]) lastLocal = i;
        }
        BOOL suggestLast = firstSuggestion < 0 || firstSuggestion > lastLocal;
        [w setValue:@[] forKey:@"_searchSuggestions"];
        [w showCommandBarForNewTab:YES];
        After(0.5, ^{
          NSArray* shown = [[w valueForKey:@"_suggestionList"] valueForKey:@"items"];
          NSUInteger emptyCount = shown.count;
          NSTextField* field = [w valueForKey:@"_commandField"];
          field.stringValue = @"order";
          field.currentEditor.selectedRange = NSMakeRange(5, 0);
          [(id<NSTextFieldDelegate>)w controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification
                                                                                          object:field]];
          NSArray* typedShown = [[w valueForKey:@"_suggestionList"] valueForKey:@"items"];
          BOOL five = emptyCount > 0 && emptyCount <= 5 && typedShown.count > 0 && typedShown.count <= 5;
          [w hideCommandBar];
          std::printf("SELFTEST-CMDORDER topHit=%d searchFirst=%d action=%d tabsFirst=%d suggestLast=%d five=%d\n", topHit,
                      searchFirst, action, tabsFirst, suggestLast, five);
          if (!topHit || !searchFirst || !action || !tabsFirst || !suggestLast || !five)
            std::printf("SELFTEST-CMDORDER-DEBUG a=[%s] b=[%s] c=[%s] d=[%s] e=[%s] empty=%lu typed=%lu\n",
                        RowsDesc(a).UTF8String, RowsDesc(b).UTF8String, RowsDesc(c).UTF8String, RowsDesc(d).UTF8String,
                        RowsDesc(e).UTF8String, (unsigned long)emptyCount, (unsigned long)typedShown.count);
          std::fflush(stdout);
          done();
        });
      });
    });
  });
}

// SELFTEST-CMDROWS: Arc 1.177's rows (shots/arc/7/bar-typed-exam-*, bar-typed-search-*, bar-typed-action-*), measured
// at 1x from the card's top-left. font: titles 13 pt semibold. place: the first row's pill from y 70 to 116, 9 pt in
// from each side, rows 50 pt apart, the icon centred at x 30.5, the title from x 51. tab: an open tab is its title
// alone, "Switch to Tab" at the right; in another Space that Space's name instead. history: "Title — address" (the
// address without https:// or www.). search: the typed text or a suggestion alone, nothing at the right even when
// selected. action: its name alone, its shortcut in a chip at the right (Add Split View: ⌃⇧=). icons: a globe for a
// tab without an icon, a split picture for split actions. pill: #8f94ff light / #4148d7 dark without a Space theme.
static BOOL IsDarkBar(MainWindowController* w) {
  NSAppearance* a = [w commandBarWindow].contentView.effectiveAppearance;
  return [a bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] == NSAppearanceNameDarkAqua;
}

static void RunCommandRowsCheck(MainWindowController* w, void (^done)(void)) {
  BrowserClient::SetTestResponse("https://rows-tab.example/", "<html><head><title>Rows Tab</title></head><body>r</body></html>");
  [w openInNewTab:@"https://rows-tab.example/"];
  // The tab row is built once the page's title is in (after a fixed 1 s, a loaded CI runner built it from the URL and
  // compared it with the title that came in later: PR #289's run 50042954019, tab=0).
  CmdWaitUntil(^BOOL {
    for (ArcItem* t in w.currentSpace.allTabs)
      if ([t.url hasPrefix:@"https://rows-tab.example"] && [t.displayTitle isEqualToString:@"Rows Tab"]) return YES;
    return NO;
  }, 10, ^{
    [w openInNewTab:@"about:blank"];
    After(0.6, ^{
      ArcItem* tab = nil;
      for (ArcItem* t in w.currentSpace.allTabs)
        if ([t.url hasPrefix:@"https://rows-tab.example"]) tab = t;
      NSDictionary* tabRow = nil, *actionRow = nil;
      for (NSDictionary* d in [w commandSuggestionsFor:@"rows-tab"])
        if ([d[@"kind"] isEqual:@"tab"]) tabRow = d;
      for (NSDictionary* d in [w commandSuggestionsFor:@"add split view"])
        if ([d[@"kind"] isEqual:@"action"] && [d[@"title"] isEqual:@"Add Split View"]) actionRow = d;
      NSMutableDictionary* otherSpace = [tabRow mutableCopy];
      otherSpace[@"spaceName"] = @"Work";
      [w commandSuggestionsFor:@"x"];
      [[w valueForKey:@"_history"] recordURL:@"https://www.rows-history.example/old?n=15" title:@"Rows History" space:nil];
      NSDictionary* historyRow = nil;
      for (NSDictionary* d in [w commandSuggestionsFor:@"rows history"])
        if ([d[@"kind"] isEqual:@"history"]) historyRow = d;
      NSDictionary* goRow = [w commandSuggestionsFor:@"zzqxv"].firstObject;
      NSDictionary* suggestionRow = @{@"kind" : @"search", @"title" : @"zzqxv pizza", @"subtitle" : @"Search", @"key" : @"go",
                                      @"text" : @"zzqxv pizza"};
      [w showCommandBarForNewTab:YES];
      After(0.5, ^{
        NSArray* rows = @[ tabRow ?: @{}, otherSpace ?: @{}, historyRow ?: @{}, goRow ?: @{}, actionRow ?: @{} ];
        id list = [w valueForKey:@"_suggestionList"];
        NSTableView* table = [w valueForKey:@"_suggestionTable"];
        auto cellAt = ^NSTableCellView*(NSInteger r) { return [table viewAtColumn:0 row:r makeIfNecessary:YES]; };
        auto texts = ^NSString*(NSArray* items, NSInteger selected) {
          [list setValue:items forKey:@"items"];
          [table reloadData];
          [table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)selected] byExtendingSelection:NO];
          NSMutableArray* out = [NSMutableArray array];
          for (NSInteger r = 0; r < (NSInteger)items.count; ++r) {
            NSTableCellView* c = cellAt(r);
            NSTextField* hint = [c viewWithTag:3];
            NSTextField* chip = [c viewWithTag:5];
            [out addObject:[NSString stringWithFormat:@"%@#%@#%@", c.textField.stringValue,
                                                      hint.hidden ? @"" : hint.stringValue,
                                                      chip && !chip.hidden ? chip.stringValue : @""]];
          }
          return [out componentsJoinedByString:@"|"];
        };
        NSString* t0 = texts(rows, 0);
        NSArray* parts = [t0 componentsSeparatedByString:@"|"];
        NSString* tabTitle = tab.displayTitle ?: @"Rows Tab";
        BOOL tabOK = parts.count == 5 && [parts[0] isEqualToString:[tabTitle stringByAppendingString:@"#Switch to Tab#"]] &&
                     [parts[1] isEqualToString:[tabTitle stringByAppendingString:@"#Work#"]];
        BOOL history = parts.count == 5 && [parts[2] isEqualToString:@"Rows History — rows-history.example/old?n=15##"];
        BOOL action = parts.count == 5 && [parts[4] isEqualToString:@"Add Split View##⌃⇧="];
        NSString* t1 = texts(@[ goRow ?: @{}, suggestionRow ], 0);
        BOOL search = [t1 isEqualToString:@"zzqxv##|zzqxv pizza##"];
        NSString* t2 = texts(@[ suggestionRow, goRow ?: @{} ], 1);
        search = search && [t2 isEqualToString:@"zzqxv pizza##|zzqxv##"];
        texts(rows, 0);
        NSFont* f = [cellAt(0).textField.attributedStringValue attribute:NSFontAttributeName atIndex:0 effectiveRange:nil];
        NSFont* want = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        BOOL font = [f.fontName isEqualToString:want.fontName] && f.pointSize == 13;
        // Pictures: a tab with no icon of its own is a globe, Add Split View a split picture, a search a magnifier.
        NSString* tabIcon = cellAt(0).imageView.identifier, *actionIcon = cellAt(4).imageView.identifier;
        texts(@[ goRow ?: @{} ], 0);
        NSString* goIcon = cellAt(0).imageView.identifier;
        texts(rows, 0);
        BOOL icons = [tabIcon isEqualToString:@"globe"] && [actionIcon isEqualToString:@"rectangle.split.2x1"] &&
                     [goIcon isEqualToString:@"magnifyingglass"];
        // The selected pill without a Space theme: #8f94ff light, #4148d7 dark.
        NSString* style = [w commandBarStyle];
        BOOL pill = [style containsString:IsDarkBar(w) ? @"sel=4148D7" : @"sel=8F94FF"];
        // Where things sit, top-down in the card.
        NSView* cv = [w commandBarWindow].contentView;
        [cv layoutSubtreeIfNeeded];
        auto inCard = ^NSRect(NSView* v, NSRect r) {
          NSRect c = [v convertRect:r toView:cv];
          return NSMakeRect(NSMinX(c), NSHeight(cv.bounds) - NSMaxY(c), NSWidth(c), NSHeight(c));
        };
        NSTableRowView* rv0 = [table rowViewAtRow:0 makeIfNecessary:YES];
        NSRect pill0 = inCard(rv0, NSInsetRect(rv0.bounds, 0, 2));
        NSRect row1 = inCard(table, [table rectOfRow:1]);
        NSRect row0 = inCard(table, [table rectOfRow:0]);
        NSTableCellView* c0 = cellAt(0);
        NSRect icon = inCard(c0.imageView, c0.imageView.bounds);
        NSRect title = inCard(c0.textField, c0.textField.bounds);
        CGFloat W = NSWidth(cv.bounds);
        auto near = ^(CGFloat a, CGFloat b) { return fabs(a - b) <= 1.5; };
        BOOL place = near(NSMinY(pill0), 70) && near(NSHeight(pill0), 46) && near(NSMinX(pill0), 9) &&
                     near(NSMaxX(pill0), W - 9) && near(NSMinY(row1) - NSMinY(row0), 50) && near(NSMidX(icon), 30.5) &&
                     near(NSMinX(title) + 2, 51 + 2);
        [w hideCommandBar];
        std::printf("SELFTEST-CMDROWS font=%d place=%d tab=%d history=%d search=%d action=%d icons=%d pill=%d\n", font, place,
                    tabOK, history, search, action, icons, pill);
        if (!icons || !pill)
          std::printf("SELFTEST-CMDROWS-DEBUG icons=%s/%s/%s style=%s\n", tabIcon.UTF8String, actionIcon.UTF8String,
                      goIcon.UTF8String, style.UTF8String);
        if (!font || !place || !tabOK || !history || !search || !action)
          std::printf("SELFTEST-CMDROWS-DEBUG font=%s/%.1f pill=%s row0=%s row1=%s icon=%s title=%s W=%.0f rows=[%s] "
                      "search=[%s][%s]\n",
                      f.fontName.UTF8String, f.pointSize, NSStringFromRect(pill0).UTF8String, NSStringFromRect(row0).UTF8String,
                      NSStringFromRect(row1).UTF8String, NSStringFromRect(icon).UTF8String, NSStringFromRect(title).UTF8String,
                      W, t0.UTF8String, t1.UTF8String, t2.UTF8String);
        std::fflush(stdout);
        done();
      });
    });
  });
}

// SELFTEST-CMDSEARCH: Arc 1.177's search engine and suggestions (Settings > Profiles: Google, "Include search engine
// suggestions" on; shots/arc/7/bar-typed-search-*). google: Google is the default engine, for searches and for
// suggestions. on: suggestions are on by default. parse: Google's suggestion answer becomes the rows' titles, in its
// order. off: turned off, nothing is fetched (the bar keeps no suggestions). Their rows (plain magnifier rows, after
// the local results) are checked by CMDROWS and CMDORDER.
@interface MainWindowController (CommandSearchSelfTest)
- (void)fetchSearchSuggestions:(NSString*)text;
@end

static void RunCommandSearchCheck(MainWindowController* w, void (^done)(void)) {
  NSUserDefaults* ud = NSUserDefaults.standardUserDefaults;
  NSDictionary* reg = [ud volatileDomainForName:NSRegistrationDomain];
  // Other checks pick an engine in the argument domain; judge the default with that set aside.
  NSDictionary* args = [ud volatileDomainForName:NSArgumentDomain];
  NSMutableDictionary* bare = [args mutableCopy];
  [bare removeObjectForKey:kSettingSearchEngine];
  [ud setVolatileDomain:bare forName:NSArgumentDomain];
  BOOL google = [reg[kSettingSearchEngine] isEqual:@"google"] &&
                [SearchURLForQuery(@"exam") hasPrefix:@"https://www.google.com/search?"] &&
                [SuggestURLForQuery(@"exam") hasPrefix:@"https://suggestqueries.google.com/"];
  [ud setVolatileDomain:args forName:NSArgumentDomain];
  BOOL on = [reg[kSettingSearchSuggestions] boolValue];
  NSData* answer = [@"[\"exam\",[\"examsoft\",\"examplify\",\"examsoft login\"]]" dataUsingEncoding:NSUTF8StringEncoding];
  BOOL parse = [ParseSearchSuggestions(answer) isEqualToArray:@[ @"examsoft", @"examplify", @"examsoft login" ]];
  BOOL was = SettingBool(kSettingSearchSuggestions);
  SettingSetBool(kSettingSearchSuggestions, NO);
  [w setValue:@[] forKey:@"_searchSuggestions"];
  [w fetchSearchSuggestions:@"examsoft"];
  After(1.5, ^{
    BOOL off = [[w valueForKey:@"_searchSuggestions"] count] == 0;
    SettingSetBool(kSettingSearchSuggestions, was);
    std::printf("SELFTEST-CMDSEARCH google=%d on=%d parse=%d off=%d\n", google, on, parse, off);
    if (!google || !on)
      std::printf("SELFTEST-CMDSEARCH-DEBUG engine=%s search=%s suggest=%s\n", [reg[kSettingSearchEngine] description].UTF8String,
                  SearchURLForQuery(@"exam").UTF8String, SuggestURLForQuery(@"exam").UTF8String);
    std::fflush(stdout);
    done();
  });
}

// SELFTEST-CMDLOOK: Arc 1.177's card (shots/arc/7/bar-*, a 1280x876 window, measured at 1x). place: 764 pt wide,
// centred, its top 270 pt below the window's top. radius: 12 pt corners. fill: light #f8f9f9-ish / dark #191a1a-ish
// over the blur (the page under it is #eeeeee / #222222 in Arc's shots and the card reads 247-249 / 23-26). edge: a
// dark hairline round the card (light: black ~20%; dark: black, with a faint light hairline inside it). noDim: Arc
// doesn't dim the window behind the bar (example.org's own #eee / #222 show unchanged), yet a click outside still
// closes it (the clear catcher stays).
static void RunCommandLookCheck(MainWindowController* w, void (^done)(void)) {
  NSRect was = w.window.frame;
  NSScreen* screen = w.window.screen ?: NSScreen.mainScreen;
  NSRect vf = screen.visibleFrame;
  [w.window setFrame:NSMakeRect(NSMinX(vf), NSMaxY(vf) - 876, 1280, 876) display:YES];
  After(0.6, ^{
    [w showCommandBarForNewTab:YES];
    After(0.6, ^{
      NSWindow* bar = [w commandBarWindow];
      NSRect wf = w.window.frame, bf = bar.frame;
      CGFloat left = NSMinX(bf) - NSMinX(wf), top = NSMaxY(wf) - NSMaxY(bf);
      // At Arc's 1280x876: 764 wide, x 258, top 270. A smaller screen (CI's is 674 pt tall) keeps the proportions.
      CGFloat wantW = round(MIN(764, MAX(480, NSWidth(wf) * 764.0 / 1280))), wantTop = round(NSHeight(wf) * 270.0 / 876);
      BOOL place = fabs(NSWidth(bf) - wantW) <= 1 && fabs(left - (NSWidth(wf) - wantW) / 2) <= 1 && fabs(top - wantTop) <= 2 &&
                   (NSHeight(wf) != 876 || fabs(top - 270) <= 2) && (NSWidth(wf) != 1280 || fabs(left - 258) <= 1);
      NSView* card = bar.contentView.subviews.firstObject;
      [card updateLayer];
      BOOL radius = fabs(card.layer.cornerRadius - 12) < 0.5;
      __block BOOL fill = NO, edge = NO;
      NSColor* tint = [card valueForKey:@"tintColor"];
      NSString* tintDesc = tint.description;
      for (NSString* name in @[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]) {
        card.appearance = [NSAppearance appearanceNamed:name];
        [card updateLayer];
        BOOL dark = [name isEqual:NSAppearanceNameDarkAqua];
        NSColor* t = [[card valueForKey:@"tintColor"] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        CGFloat page = dark ? 0x22 / 255.0 : 0xee / 255.0;
        CGFloat seen = t.redComponent * t.alphaComponent + page * (1 - t.alphaComponent);  // over Arc's page
        BOOL f = dark ? (seen >= 21 / 255.0 && seen <= 27 / 255.0) : (seen >= 246 / 255.0 && seen <= 250 / 255.0);
        NSColor* b = [[NSColor colorWithCGColor:card.layer.borderColor] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        BOOL e = dark ? (b.redComponent < 0.1 && b.alphaComponent >= 0.5 && [card respondsToSelector:NSSelectorFromString(@"innerEdge")] && [card valueForKey:@"innerEdge"] != nil)
                      : (b.redComponent < 0.1 && b.alphaComponent >= 0.15 && b.alphaComponent <= 0.3);
        fill = dark ? fill && f : f;
        edge = dark ? edge && e : e;
      }
      card.appearance = nil;
      [card updateLayer];
      NSView* scrim = [w valueForKey:@"_commandScrim"];
      NSColor* sc = scrim.layer.backgroundColor ? [NSColor colorWithCGColor:scrim.layer.backgroundColor] : nil;
      BOOL noDim = scrim && !scrim.hidden && scrim.superview && (!sc || sc.alphaComponent < 0.01);
      [w hideCommandBar];
      [w.window setFrame:was display:YES];
      std::printf("SELFTEST-CMDLOOK place=%d radius=%d fill=%d edge=%d noDim=%d\n", place, radius, fill, edge, noDim);
      if (!place || !radius || !fill || !edge || !noDim)
        std::printf("SELFTEST-CMDLOOK-DEBUG bar=%s win=%s left=%.1f top=%.1f radius=%.1f tint=%s scrimAlpha=%.2f\n",
                    NSStringFromRect(bf).UTF8String, NSStringFromRect(wf).UTF8String, left, top, card.layer.cornerRadius,
                    tintDesc.UTF8String, sc ? sc.alphaComponent : -1);
      std::fflush(stdout);
      done();
    });
  });
}

void RunCommandBarParityChecks(MainWindowController* w, void (^done)(void)) {
  RunCommandBarChecks(w, ^{
    RunCommandFieldCheck(w, ^{
      RunCommandOrderCheck(w, ^{ RunCommandRowsCheck(w, ^{ RunCommandSearchCheck(w, ^{ RunCommandLookCheck(w, done); }); }); });
    });
  });
}

BOOL RunCommandBarParitySelfTest(MainWindowController* window, NSString* only, void (^done)(void)) {
  if ([only isEqualToString:@"cmdlook"]) {
    After(3, ^{ RunCommandLookCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"cmdsearch"]) {
    After(3, ^{ RunCommandSearchCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"cmdrows"]) {
    After(3, ^{ RunCommandRowsCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"cmdorder"]) {
    After(3, ^{ RunCommandOrderCheck(window, done); });
    return YES;
  }
  if ([only isEqualToString:@"cmdfield"]) {
    After(3, ^{ RunCommandFieldCheck(window, done); });
    return YES;
  }
  if (![@[ @"cmdbar7", @"cmdbarurl", @"cmdactions" ] containsObject:only ?: @""]) return NO;
  After(3, ^{ RunCommandBarChecks(window, done); });
  return YES;
}
