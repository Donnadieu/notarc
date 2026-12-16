#import "app/parity_menus_selftests.h"

#include <cstdio>

#import "app/browser_client.h"
#import "app/chrome_page.h"
#import "app/main_window.h"
#import "app/shortcuts.h"

// Self-tests for the Arc parity of menus, shortcuts, context menus, Settings, Find and New Tab (checklist sections
// 14-19). One at a time: NOTARC_SELFTEST_ONLY=exitcmd (and the others below); NOTARC_SELFTEST_ONLY=parity runs them
// all after the other parity checks.

static void MenusPollTitle(ArcItem* t, NSString* prefix, int tries, void (^got)(NSString*)) {
  NSString* title = t.liveTitle ?: @"";
  if ([title hasPrefix:prefix] || tries <= 0) return got(title);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    MenusPollTitle(t, prefix, tries - 1, got);
  });
}

static void MenusWaitUntil(BOOL (^cond)(void), int tries, void (^then)(void)) {
  if (cond() || tries <= 0) return then();
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    MenusWaitUntil(cond, tries - 1, then);
  });
}

static BOOL Enabled(id target, NSMenuItem* it) {
  return [target respondsToSelector:it.action] &&
         (![target respondsToSelector:@selector(validateMenuItem:)] || [target validateMenuItem:it]);
}

// SELFTEST-EXITCMD: View > Exit (Esc), as in Arc (exit:): Esc leaves the context the window is in, and only then; with
// nothing to leave the item is off, so Esc goes to the page as in any browser. item: the item is there with Arc's key
// (Esc, no modifier) on exit:; idle: with nothing to leave it's off; peek: with a Peek open it's on, and choosing it
// closes the Peek; peekOwn: the Peek's own window takes it too (a Peek is key while it's open); focus: in focus mode
// it's on and leaves focus mode; field: while the Command Bar's field is being typed in it's off (Esc closes the bar
// there); page: while a page is in its own full screen it's on and the page leaves full screen.
static void RunExitCommandCheck(MainWindowController* w, void (^done)(void)) {
  NSMenuItem* it = MenuItemAtPath(NSApp.mainMenu, @"View/Exit");
  BOOL item = it && [it.keyEquivalent isEqualToString:@"\e"] &&
              (it.keyEquivalentModifierMask & NSEventModifierFlagDeviceIndependentFlagsMask) == 0 &&
              it.action == NSSelectorFromString(@"exit:");
  if (!item) {
    std::printf("SELFTEST-EXITCMD item=0 idle=0 peek=0 peekOwn=0 focus=0 field=0 page=0\n");
    std::fflush(stdout);
    return done();
  }
  BrowserClient::SetTestResponse("https://exit.example/",
      "<html><head><title>ex</title><style>html,body{margin:0;height:100%}#b{position:fixed;left:0;top:0;width:200px;"
      "height:200px}#v{background:#123;width:320px;height:180px;margin-top:220px}</style></head><body>"
      "<button id=b onclick=\"document.getElementById('v').requestFullscreen()\">full</button><div id=v></div>"
      "<script>document.addEventListener('fullscreenchange',()=>{document.title='ex|'+(document.fullscreenElement?1:0);});"
      "</script></body></html>");
  [w openInNewTab:@"https://exit.example/page"];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    ArcItem* t = [w shownItem];
    BOOL idle = !Enabled(w, it);
    // Peek
    [w openPeek:@"https://exit.example/peeked"];
    BOOL peekOn = [w isPeeking] && Enabled(w, it);
    id peekCtl = nil;
    for (NSWindow* x in NSApp.windows)
      if (x.parentWindow == w.window && [NSStringFromClass([x.delegate class]) isEqualToString:@"LittleWindowController"])
        peekCtl = x.delegate;
    BOOL peekOwn = peekCtl && Enabled(peekCtl, it);
    if (peekOn) [NSApp sendAction:it.action to:w from:it];
    MenusWaitUntil(^{ return (BOOL)![w isPeeking]; }, 12, ^{
      BOOL peek = peekOn && ![w isPeeking] && !Enabled(w, it);
      // Focus mode
      if (!w.focusMode) [w toggleFocusMode:nil];
      BOOL focusOn = w.focusMode && Enabled(w, it);
      if (focusOn) [NSApp sendAction:it.action to:w from:it];
      BOOL focus = focusOn && !w.focusMode;
      if (w.focusMode) [w toggleFocusMode:nil];
      // The Command Bar's field
      [w openLocation:nil];
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 600 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        BOOL barShown = w.commandBarWindow.isVisible;
        BOOL field = barShown && !Enabled(w, it);
        if (barShown) [w openLocation:nil];  // toggles it closed
        if (w.commandBarWindow.isVisible) [w.commandBarWindow orderOut:nil];
        // A page in its own full screen
        [w showItem:t];
        [w clickPageForTest:t x:60 y:60];
        MenusPollTitle(t, @"ex|1", 12, ^(NSString*) {
          BOOL pageOn = w.pageFullscreen && Enabled(w, it);
          if (pageOn) [NSApp sendAction:it.action to:w from:it];
          MenusPollTitle(t, @"ex|0", 12, ^(NSString* after) {
            BOOL page = pageOn && !w.pageFullscreen && [after hasPrefix:@"ex|0"];
            std::printf("SELFTEST-EXITCMD item=%d idle=%d peek=%d peekOwn=%d focus=%d field=%d page=%d\n", item, idle, peek,
                        peekOwn, focus, field, page);
            if (!peek || !page || !field)
              std::printf("SELFTEST-EXITCMD-DEBUG peekOn=%d barShown=%d pageOn=%d after=%s\n", peekOn, barShown, pageOn,
                          after.UTF8String);
            std::fflush(stdout);
            if (w.pageFullscreen) [w browser:0 pageFullscreen:NO];
            BrowserClient::SetTestResponse("https://exit.example/", "");
            done();
          });
        });
      });
    });
  });
}

void RunMenusParityChecks(MainWindowController* w, void (^done)(void)) {
  RunExitCommandCheck(w, done);
}

BOOL RunMenusParitySelfTest(MainWindowController* w, NSString* only, void (^done)(void)) {
  void (*run)(MainWindowController*, void (^)(void)) = nullptr;
  if ([only isEqualToString:@"exitcmd"]) run = RunExitCommandCheck;
  if ([only isEqualToString:@"menusparity"]) run = RunMenusParityChecks;
  if (!run) return NO;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    run(w, done);
  });
  return YES;
}
