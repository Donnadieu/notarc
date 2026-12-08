#import "app/chrome_page.h"

#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>

#include "include/views/cef_browser_view.h"
#include "include/views/cef_window.h"

BOOL ChromePagesEnabled(void) {
  // NOTARC_CHROME_PAGES=1 turns it on for a --selftest run (the shared test runner passes no extra arguments).
  // Test and render runs never read the person's saved setting: this runs before test isolation hides real
  // preferences, and Omar's own "chromePages" (on since Nov 11) put every test run into Chrome-style pages.
  NSArray<NSString*>* args = NSProcessInfo.processInfo.arguments;
  static BOOL on = ^BOOL {
    BOOL testRun = NO;
    for (NSString* a in args)
      if ([a isEqual:@"--selftest"] || [a isEqual:@"--selftest-reload"] || [a hasPrefix:@"--visual-shots="] ||
          [a hasPrefix:@"--sidebar-snapshot="])
        testRun = YES;
    if (testRun) return [args containsObject:@"--chrome-pages"] || [NSProcessInfo.processInfo.environment[@"NOTARC_CHROME_PAGES"] isEqualToString:@"1"];
    return [NSUserDefaults.standardUserDefaults boolForKey:@"chromePages"] || [args containsObject:@"--chrome-pages"];
  }();
  return on;
}

// Each Chrome-style page is a Chrome browser window to Chromium (one per CEF window), so Chromium's session service
// saves them all in the profile's Sessions folder. When NotArc didn't quit cleanly (a crash, a force quit, the Mac
// shutting down), Chromium restored that session at the next start: every open tab came back as a window of its own,
// beside NotArc's own window and sidebar (Omar, Dec 8 2026: "The tabs open like new windows."). NotArc restores tabs
// itself (the sidebar's open tabs), so Chromium's copy is dropped before the profile starts. On a clean quit the pages
// close one by one first, so Chromium's session was already empty and nothing came back.
void ForgetChromeSessions(NSString* profilePath) {
  if (!profilePath.length) return;
  [[NSFileManager defaultManager] removeItemAtPath:[profilePath stringByAppendingPathComponent:@"Sessions"] error:nil];
}

namespace {

class PageViewDelegate : public CefBrowserViewDelegate {
 public:
  cef_runtime_style_t GetBrowserRuntimeStyle() override { return CEF_RUNTIME_STYLE_CHROME; }
  ChromeToolbarType GetChromeToolbarType(CefRefPtr<CefBrowserView>) override { return CEF_CTT_NONE; }
  IMPLEMENT_REFCOUNTING(PageViewDelegate);
};

class PageWindowDelegate : public CefWindowDelegate {
 public:
  explicit PageWindowDelegate(CefRefPtr<CefBrowserView> view, CefRect bounds) : view_(view), bounds_(bounds) {}
  void OnWindowCreated(CefRefPtr<CefWindow> window) override {
    window_ = window;
    window->AddChildView(view_);
  }
  void OnWindowDestroyed(CefRefPtr<CefWindow>) override {
    view_ = nullptr;
    window_ = nullptr;
  }
  cef_runtime_style_t GetWindowRuntimeStyle() override { return CEF_RUNTIME_STYLE_CHROME; }
  CefRect GetInitialBounds(CefRefPtr<CefWindow>) override { return bounds_; }
  bool IsFrameless(CefRefPtr<CefWindow>) override { return true; }
  bool CanClose(CefRefPtr<CefWindow>) override { return true; }
  bool CanResize(CefRefPtr<CefWindow>) override { return false; }
  bool CanMinimize(CefRefPtr<CefWindow>) override { return false; }
  bool CanMaximize(CefRefPtr<CefWindow>) override { return false; }
  CefRefPtr<CefWindow> window() { return window_; }

 private:
  CefRefPtr<CefBrowserView> view_;
  CefRefPtr<CefWindow> window_;
  CefRect bounds_;
  IMPLEMENT_REFCOUNTING(PageWindowDelegate);
};

}  // namespace

// A page's own full screen (a video's button) takes NotArc's whole window into full screen, as in Arc
// (MainWindowController browser:pageFullscreen:). Chromium would also put the page's own window into macOS full screen,
// in a Space of its own apart from NotArc's window; a page window ignores that ask. The page still fills its card,
// which fills the screen.
static NSUInteger gPageWindowFullScreenAsks = 0;
static const void* kPageWindowKey = &kPageWindowKey;
NSUInteger PageWindowFullScreenAsksForTest() { return gPageWindowFullScreenAsks; }
static void KeepPageWindowOutOfFullScreen(NSWindow* w) {
  if (!w) return;
  objc_setAssociatedObject(w, kPageWindowKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  // Once per window class ([w class], not a KVO subclass): page windows skip toggleFullScreen:, others keep it.
  static NSMutableSet<NSString*>* done = [NSMutableSet set];
  Class cls = [w class];
  NSString* key = NSStringFromClass(cls);
  if ([done containsObject:key]) return;
  [done addObject:key];
  Method m = class_getInstanceMethod(cls, @selector(toggleFullScreen:));
  if (!m) return;
  __block IMP original = method_getImplementation(m);
  IMP replacement = imp_implementationWithBlock(^(NSWindow* me, id sender) {
    if ([objc_getAssociatedObject(me, kPageWindowKey) boolValue]) {
      // Tell Chromium the transition happened (it waits for it, and a page that never finished entering full
      // screen kept NotArc from quitting), without the window leaving NotArc's.
      ++gPageWindowFullScreenAsks;
      BOOL entering = ![objc_getAssociatedObject(me, &gPageWindowFullScreenAsks) boolValue];
      objc_setAssociatedObject(me, &gPageWindowFullScreenAsks, @(entering), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
      id<NSWindowDelegate> d = me.delegate;
      NSNotification* will = [NSNotification notificationWithName:entering ? NSWindowWillEnterFullScreenNotification
                                                                          : NSWindowWillExitFullScreenNotification
                                                           object:me];
      NSNotification* did = [NSNotification notificationWithName:entering ? NSWindowDidEnterFullScreenNotification
                                                                         : NSWindowDidExitFullScreenNotification
                                                          object:me];
      SEL willSel = entering ? @selector(windowWillEnterFullScreen:) : @selector(windowWillExitFullScreen:);
      SEL didSel = entering ? @selector(windowDidEnterFullScreen:) : @selector(windowDidExitFullScreen:);
      if ([d respondsToSelector:willSel]) ((void (*)(id, SEL, id))objc_msgSend)(d, willSel, will);
      dispatch_async(dispatch_get_main_queue(), ^{
        if ([d respondsToSelector:didSel]) ((void (*)(id, SEL, id))objc_msgSend)(d, didSel, did);
      });
      return;
    }
    ((void (*)(id, SEL, id))original)(me, @selector(toggleFullScreen:), sender);
  });
  // Add on the class itself when it inherits the method, so its superclass (NSWindow) is untouched.
  if (!class_addMethod(cls, @selector(toggleFullScreen:), replacement, method_getTypeEncoding(m)))
    original = method_setImplementation(m, replacement);
}

// The placeholder reports every move/resize/visibility change, including ones from its ancestors.
@interface ChromePagePlaceholder : NSView
@property(nonatomic, weak) ChromePageHost* host;
@end

@implementation ChromePagePlaceholder
- (void)setFrame:(NSRect)frame {
  [super setFrame:frame];
  [self.host syncFrame];
}
- (void)setHidden:(BOOL)hidden {
  [super setHidden:hidden];
  [self.host syncFrame];
}
- (void)viewDidMoveToWindow { [self.host syncFrame]; }
- (void)viewDidUnhide { [self.host syncFrame]; }
- (void)viewDidHide { [self.host syncFrame]; }
- (void)resizeWithOldSuperviewSize:(NSSize)size {
  [super resizeWithOldSuperviewSize:size];
  [self.host syncFrame];
}
@end

// NotArc's own windows over the page card (the floating video with its controls) stay in front of the pages. A
// page is attached as the window's newest child each time its tab is shown, which put it in front of every earlier
// child: the floating video, already over the sidebar, went under the new tab's page (Omar, Dec 15 2026). Each
// other child goes back on top, in its order; pages keep theirs.
static void KeepOverlaysAbovePages(NSWindow* main) {
  for (NSWindow* child in [main.childWindows copy]) {
    if ([objc_getAssociatedObject(child, kPageWindowKey) boolValue]) continue;
    [main removeChildWindow:child];
    [main addChildWindow:child ordered:NSWindowAbove];
  }
}

@implementation ChromePageHost {
  CefRefPtr<CefBrowserView> _view;
  CefRefPtr<PageWindowDelegate> _delegate;
  ChromePagePlaceholder* _placeholder;
  NSWindow* _attachedTo;
  id _moveObserver;
  id _pageMoveObserver;
}

- (instancetype)initWithClient:(CefRefPtr<CefClient>)client
                           url:(NSString*)url
                       context:(CefRefPtr<CefRequestContext>)context
                     hostView:(NSView*)hostView {
  if (!(self = [super init])) return nil;
  _placeholder = [[ChromePagePlaceholder alloc] initWithFrame:hostView.bounds];
  _placeholder.host = self;
  _placeholder.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [hostView addSubview:_placeholder];
  CefBrowserSettings settings;
  _view = CefBrowserView::CreateBrowserView(client, url.UTF8String, settings, nullptr, context, new PageViewDelegate);
  if (!_view) return self;
  NSRect s = [self screenRect];
  // Created off screen; syncFrame puts it on the card once it's attached.
  _delegate = new PageWindowDelegate(_view, CefRect(-10000, -10000, MAX(1, (int)s.size.width), MAX(1, (int)s.size.height)));
  CefWindow::CreateTopLevelWindow(_delegate);
  NSWindow* w = [self pageWindow];
  w.opaque = NO;
  w.backgroundColor = NSColor.clearColor;
  w.hasShadow = NO;
  w.collectionBehavior |= NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorTransient;
  KeepPageWindowOutOfFullScreen(w);
  // The page is part of the NotArc window, never a window of its own (Omar, Dec 15 2026: a press and drag on a page
  // pulled it out of NotArc as a loose window). Chromium turns a press that reaches a page window's frame into a
  // window drag whenever that window is movable (NativeWidgetMacNSWindowTitledFrame), so it isn't; a move that
  // happens anyway puts it straight back on the card. NotArc's own window still moves, and takes its pages along.
  w.movable = NO;
  w.movableByWindowBackground = NO;
  if (w) {
    __weak ChromePageHost* weakSelf = self;
    _pageMoveObserver = [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidMoveNotification
                                                                        object:w
                                                                         queue:nil
                                                                    usingBlock:^(NSNotification*) { [weakSelf pageWindowMoved]; }];
  }
  [self syncFrame];
  return self;
}

- (NSView*)placeholder { return _placeholder; }

- (NSWindow*)pageWindow {
  CefRefPtr<CefWindow> w = _delegate ? _delegate->window() : nullptr;
  if (!w) return nil;
  NSView* v = (__bridge NSView*)w->GetWindowHandle();
  return [v isKindOfClass:NSWindow.class] ? (NSWindow*)v : v.window;
}

- (CefRefPtr<CefBrowser>)browser { return _view ? _view->GetBrowser() : nullptr; }

- (void)pageWindowMoved {
  NSWindow* page = [self pageWindow];
  if (page.parentWindow && !NSEqualRects(page.frame, [self screenRect])) [self syncFrame];
}

- (NSRect)screenRect {
  NSWindow* main = _placeholder.window;
  if (!main) return _placeholder.bounds;
  return [main convertRectToScreen:[_placeholder convertRect:_placeholder.bounds toView:nil]];
}

- (void)syncFrame {
  NSWindow* page = [self pageWindow];
  if (!page) return;
  NSWindow* main = _placeholder.window;
  BOOL visible = main && !_placeholder.isHiddenOrHasHiddenAncestor && _placeholder.bounds.size.width > 1;
  if (_attachedTo != main) {
    if (_attachedTo) [_attachedTo removeChildWindow:page];
    if (_moveObserver) [NSNotificationCenter.defaultCenter removeObserver:_moveObserver];
    _moveObserver = nil;
    _attachedTo = main;
    if (main) {
      __weak ChromePageHost* weakSelf = self;
      _moveObserver = [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidResizeNotification
                                                                      object:main
                                                                       queue:nil
                                                                  usingBlock:^(NSNotification*) { [weakSelf syncFrame]; }];
    }
  }
  if (!visible) {
    if (page.parentWindow) [page.parentWindow removeChildWindow:page];
    [page orderOut:nil];
    return;
  }
  if (page.movable) page.movable = NO;
  [page setFrame:[self screenRect] display:YES];
  if (page.parentWindow != main) {
    [main addChildWindow:page ordered:NSWindowAbove];
    KeepOverlaysAbovePages(main);
  }
  // The page card's corners: the card's own radius, square when the card is (sidebar hidden, focus mode); a rounded
  // page on a square card left the window background showing in its corners.
  NSView* content = page.contentView;
  content.wantsLayer = YES;
  CALayer* card = _placeholder.superview.layer;
  content.layer.cornerRadius = card ? card.cornerRadius : 10;
  if (card) content.layer.maskedCorners = card.maskedCorners;  // with the toolbar on top, only the bottom ones
  content.layer.cornerCurve = kCACornerCurveContinuous;
  content.layer.masksToBounds = YES;
}

- (void)close {
  if (_moveObserver) [NSNotificationCenter.defaultCenter removeObserver:_moveObserver];
  _moveObserver = nil;
  if (_pageMoveObserver) [NSNotificationCenter.defaultCenter removeObserver:_pageMoveObserver];
  _pageMoveObserver = nil;
  NSWindow* page = [self pageWindow];
  if (page.parentWindow) [page.parentWindow removeChildWindow:page];
  CefRefPtr<CefBrowser> b = [self browser];
  if (b) b->GetHost()->CloseBrowser(true);
  CefRefPtr<CefWindow> w = _delegate ? _delegate->window() : nullptr;
  if (w) w->Close();
  [_placeholder removeFromSuperview];
  _placeholder.host = nil;
  _view = nullptr;
}

- (void)dealloc {
  if (_moveObserver) [NSNotificationCenter.defaultCenter removeObserver:_moveObserver];
  if (_pageMoveObserver) [NSNotificationCenter.defaultCenter removeObserver:_pageMoveObserver];
}
@end
