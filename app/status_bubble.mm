#import "app/status_bubble.h"

#import <QuartzCore/QuartzCore.h>

// Chromium's status bubble formats the link the way it elides URLs: the default "http://" goes, "https://" stays, and
// a bare host loses its trailing "/".
NSString* StatusBubbleText(NSString* url) {
  NSString* t = url ?: @"";
  if ([t.lowercaseString hasPrefix:@"http://"]) t = [t substringFromIndex:7];
  NSRange slash = [t rangeOfString:@"/" options:0 range:NSMakeRange(0, t.length)];
  if ([t hasPrefix:@"https://"]) slash = [t rangeOfString:@"/" options:0 range:NSMakeRange(8, t.length - 8)];
  if (slash.location != NSNotFound && slash.location == t.length - 1) t = [t substringToIndex:t.length - 1];
  return t;
}

// Sizes from Chromium's status bubble: a third of the page wide at most, a 12 pt label.
static const CGFloat kBubbleHeight = 22, kBubbleInset = 4, kBubblePad = 8, kBubbleRadius = 6;
static const double kHideDelay = 0.25;  // Chromium waits before hiding, so moving between links doesn't flicker

@interface StatusBubbleView : NSView
@property(nonatomic, strong) NSTextField* label;
@end
@implementation StatusBubbleView
- (instancetype)initWithFrame:(NSRect)r {
  if ((self = [super initWithFrame:r])) {
    self.wantsLayer = YES;
    self.layer.cornerRadius = kBubbleRadius;
    self.layer.borderWidth = 1;
    _label = [NSTextField labelWithString:@""];
    _label.font = [NSFont systemFontOfSize:12];
    _label.lineBreakMode = NSLineBreakByTruncatingTail;
    _label.maximumNumberOfLines = 1;
    [self addSubview:_label];
  }
  return self;
}
- (BOOL)isFlipped { return NO; }
- (NSView*)hitTest:(NSPoint)p { return nil; }
- (void)updateLayer {
  [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
    BOOL dark = [[self.effectiveAppearance bestMatchFromAppearancesWithNames:@[
      NSAppearanceNameAqua, NSAppearanceNameDarkAqua
    ]] isEqualToString:NSAppearanceNameDarkAqua];
    self.layer.backgroundColor = (dark ? [NSColor colorWithSRGBRed:0.17 green:0.165 blue:0.19 alpha:0.97]
                                       : [NSColor colorWithWhite:0.98 alpha:0.97]).CGColor;
    self.layer.borderColor = (dark ? [NSColor colorWithWhite:1 alpha:0.10] : [NSColor colorWithWhite:0 alpha:0.12]).CGColor;
    self.label.textColor = dark ? [NSColor colorWithWhite:1 alpha:0.85] : [NSColor colorWithWhite:0 alpha:0.75];
  }];
}
- (BOOL)wantsUpdateLayer { return YES; }
- (void)viewDidChangeEffectiveAppearance { self.needsDisplay = YES; }
- (void)layout {
  [super layout];
  NSSize s = self.bounds.size;
  CGFloat h = ceil(self.label.intrinsicContentSize.height);
  self.label.frame = NSMakeRect(kBubblePad, floor((s.height - h) / 2), s.width - 2 * kBubblePad, h);
}
@end

@implementation StatusBubble {
  NSPanel* _window;
  StatusBubbleView* _view;
  NSString* _text;
  BOOL _shown;
  NSUInteger _hideToken;
}
- (NSPanel*)window { return _window; }
- (BOOL)shown { return _shown; }
- (NSString*)text { return _text; }

- (void)makeWindow {
  _window = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 200, kBubbleHeight)
                                       styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                         backing:NSBackingStoreBuffered
                                           defer:NO];
  _window.opaque = NO;
  _window.backgroundColor = NSColor.clearColor;
  _window.hasShadow = YES;
  _window.ignoresMouseEvents = YES;
  _window.releasedWhenClosed = NO;
  _window.becomesKeyOnlyIfNeeded = YES;
  _window.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorTransient;
  _view = [[StatusBubbleView alloc] initWithFrame:NSMakeRect(0, 0, 200, kBubbleHeight)];
  _view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  _window.contentView = _view;
}

- (void)showURL:(NSString*)url inCard:(NSRect)card parent:(NSWindow*)parent {
  NSString* t = StatusBubbleText(url);
  ++_hideToken;
  if (!t.length || !parent || NSIsEmptyRect(card)) {
    if (!_shown) return;
    NSUInteger token = _hideToken;
    __weak StatusBubble* weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kHideDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      StatusBubble* me = weakSelf;
      if (me && me->_hideToken == token) [me hideNow];
    });
    return;
  }
  if (!_window) [self makeWindow];
  _text = t;
  _view.label.stringValue = t;
  _window.appearance = parent.effectiveAppearance;
  CGFloat want = ceil([t sizeWithAttributes:@{NSFontAttributeName : _view.label.font}].width) + 2 * kBubblePad + 4;
  CGFloat w = MIN(want, MAX(80, floor(card.size.width / 3)));
  [_window setFrame:NSMakeRect(NSMinX(card) + kBubbleInset, NSMinY(card) + kBubbleInset, w, kBubbleHeight) display:NO];
  _window.alphaValue = parent.alphaValue;  // hidden test windows stay hidden
  // Above everything else on the window, Chrome-style pages included (they're child windows too, added on tab switch).
  if (_window.parentWindow != parent || parent.childWindows.lastObject != _window) {
    [_window.parentWindow removeChildWindow:_window];
    [parent addChildWindow:_window ordered:NSWindowAbove];
  }
  [_window orderFront:nil];
  _view.needsDisplay = YES;
  _view.needsLayout = YES;
  _shown = YES;
}

- (void)hideNow {
  ++_hideToken;
  if (!_window) return;
  _shown = NO;
  [_window.parentWindow removeChildWindow:_window];
  [_window orderOut:nil];
}
@end
