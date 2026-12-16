#import "app/theme_picker.h"

static NSColor* RGB(double r, double g, double b) { return [NSColor colorWithSRGBRed:r green:g blue:b alpha:1]; }
static BOOL PickerDark(NSView* v) {
  return [[v.effectiveAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]]
      isEqualToString:NSAppearanceNameDarkAqua];
}
static NSString* Hex(NSColor* c) {
  NSColor* s = [c colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
  if (!s) return nil;
  return [NSString stringWithFormat:@"#%02X%02X%02X", (int)lround(MAX(0, MIN(1, s.redComponent)) * 255),
                                    (int)lround(MAX(0, MIN(1, s.greenComponent)) * 255), (int)lround(MAX(0, MIN(1, s.blueComponent)) * 255)];
}
static NSColor* FromHex(NSString* hex) {
  NSString* h = [hex hasPrefix:@"#"] ? [hex substringFromIndex:1] : hex;
  if (h.length != 6) return nil;
  unsigned v = 0;
  if (![[NSScanner scannerWithString:h] scanHexInt:&v]) return nil;
  return RGB(((v >> 16) & 0xFF) / 255.0, ((v >> 8) & 0xFF) / 255.0, (v & 0xFF) / 255.0);
}

NSColor* ThemePadColor(NSPoint u) {
  CGFloat x = MAX(0, MIN(1, u.x)), y = MAX(0, MIN(1, u.y));
  return [NSColor colorWithHue:x saturation:0.88 - 0.62 * y brightness:0.52 + 0.46 * y alpha:1];
}
NSPoint ThemePadPointForColor(NSColor* color) {
  NSColor* c = [color colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
  if (!c) return NSMakePoint(0.5, 0.5);
  CGFloat h = 0, s = 0, b = 0, a = 0;
  [c getHue:&h saturation:&s brightness:&b alpha:&a];
  return NSMakePoint(h, MAX(0, MIN(1, (b - 0.52) / 0.46)));
}

// Preset pages: Arc opens on its single colours (shots/arc/4/theme-editor-*), then the softer and greyer kinds. Single colours are Arc 1.169's own swatch values (ColorPicker* assets);
// the gradient page is NotArc's own mix of them.
static NSArray<NSArray<NSArray<NSString*>*>*>* PresetPages() {
  static NSArray* pages;
  if (!pages) {
    NSArray* (^one)(NSArray*) = ^NSArray*(NSArray* rgb) {
      NSMutableArray* out = [NSMutableArray array];
      for (NSArray* c in rgb) [out addObject:@[ Hex(RGB([c[0] doubleValue], [c[1] doubleValue], [c[2] doubleValue])) ]];
      return out;
    };
    NSArray* brand = one(@[ @[ @0.95, @0.918, @0.894 ], @[ @0.95, @0.608, @0.733 ], @[ @0.651, @0.447, @0.616 ],
                            @[ @0.949, @0.369, @0.42 ], @[ @1, @0.235, @0.097 ], @[ @0.95, @0.84, @0.428 ],
                            @[ @0.451, @0.897, @0.612 ], @[ @0.496, @0.721, @0.838 ], @[ @0.401, @0.404, @0.527 ] ]);
    NSArray* pastel = one(@[ @[ @0.994, @0.984, @0.981 ], @[ @0.985, @0.917, @0.951 ], @[ @0.924, @0.825, @0.918 ],
                             @[ @0.968, @0.804, @0.822 ], @[ @0.98, @0.882, @0.834 ], @[ @0.996, @0.977, @0.906 ],
                             @[ @0.894, @0.988, @0.926 ], @[ @0.88, @0.95, @0.984 ], @[ @0.774, @0.776, @0.888 ] ]);
    NSArray* drab = one(@[ @[ @0.294, @0.231, @0.345 ], @[ @0.384, @0.22, @0.337 ], @[ @0.522, @0.267, @0.267 ],
                           @[ @0.655, @0.439, @0.282 ], @[ @0.82, @0.706, @0.416 ], @[ @0.804, @0.8, @0.659 ],
                           @[ @0.518, @0.659, @0.522 ], @[ @0.204, @0.376, @0.294 ], @[ @0.176, @0.267, @0.408 ] ]);
    NSArray* grey = one(@[ @[ @1, @1, @1 ], @[ @0.9, @0.9, @0.9 ], @[ @0.8, @0.8, @0.8 ], @[ @0.7, @0.7, @0.7 ],
                           @[ @0.5, @0.5, @0.5 ], @[ @0.4, @0.4, @0.4 ], @[ @0.2, @0.2, @0.2 ], @[ @0.1, @0.1, @0.1 ],
                           @[ @0, @0, @0 ] ]);
    NSMutableArray* b = [NSMutableArray array];
    for (NSArray* c in brand) [b addObject:c.firstObject];
    NSArray* gradients = @[ @[ b[1], b[2] ], @[ b[3], b[5] ], @[ b[4], b[5] ], @[ b[6], b[7] ], @[ b[7], b[8] ],
                            @[ b[1], b[7] ], @[ b[2], b[8] ], @[ b[3], b[1], b[5] ], @[ b[7], b[2], b[3] ] ];
    pages = @[ brand, pastel, drab, grey, gradients ];
  }
  return pages;
}

#pragma mark Views

@class ThemePickerController;
@interface ThemePickerController ()
- (void)padDidChange;
- (NSMutableArray<NSValue*>*)dots;
@end

// The dotted pad; every grid dot shows the colour it would give, and the theme's dots sit on top with a white ring.
@interface ThemePadView : NSView
@property(nonatomic, weak) ThemePickerController* owner;
@property(nonatomic) NSInteger dragging;
@end
@implementation ThemePadView
- (BOOL)isFlipped { return NO; }
- (NSRect)field { return NSInsetRect(self.bounds, 14, 14); }
- (NSPoint)unitFor:(NSPoint)p {
  NSRect f = self.field;
  return NSMakePoint(MAX(0, MIN(1, (p.x - NSMinX(f)) / NSWidth(f))), MAX(0, MIN(1, (p.y - NSMinY(f)) / NSHeight(f))));
}
- (NSPoint)pointFor:(NSPoint)u {
  NSRect f = self.field;
  return NSMakePoint(NSMinX(f) + u.x * NSWidth(f), NSMinY(f) + u.y * NSHeight(f));
}
- (void)drawRect:(NSRect)dirty {
  BOOL dark = PickerDark(self);
  NSBezierPath* bg = [NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:12 yRadius:12];
  [(dark ? [NSColor colorWithWhite:1 alpha:0.06] : [NSColor colorWithWhite:0 alpha:0.04]) setFill];
  [bg fill];
  NSRect f = self.field;
  if (!self.owner.dots.count) {  // Arc: a fine grey dot grid until a colour is picked
    [[NSColor colorWithWhite:dark ? 1 : 0 alpha:dark ? 0.14 : 0.11] setFill];
    for (CGFloat x = NSMinX(self.bounds) + 2; x < NSMaxX(self.bounds); x += 4)
      for (CGFloat y = NSMinY(self.bounds) + 2; y < NSMaxY(self.bounds); y += 4)
        NSRectFill(NSMakeRect(x, y, 1.5, 1.5));
    return;
  }
  const int cols = 17, rows = 17;
  for (int i = 0; i < cols; ++i)
    for (int j = 0; j < rows; ++j) {
      NSPoint u = NSMakePoint(i / (double)(cols - 1), j / (double)(rows - 1));
      NSPoint c = NSMakePoint(NSMinX(f) + u.x * NSWidth(f), NSMinY(f) + u.y * NSHeight(f));
      [[ThemePadColor(u) colorWithAlphaComponent:dark ? 0.8 : 0.85] setFill];
      [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(c.x - 2, c.y - 2, 4, 4)] fill];
    }
  NSArray<NSValue*>* dots = self.owner.dots;
  if (dots.count > 1) {  // a thin line through the dots shows the gradient's order
    NSBezierPath* line = [NSBezierPath bezierPath];
    for (NSUInteger i = 0; i < dots.count; ++i) {
      NSPoint p = [self pointFor:dots[i].pointValue];
      if (i) [line lineToPoint:p]; else [line moveToPoint:p];
    }
    [[NSColor colorWithWhite:1 alpha:0.6] setStroke];
    line.lineWidth = 1.5;
    [line stroke];
  }
  for (NSValue* v in dots) {
    NSPoint p = [self pointFor:v.pointValue];
    NSRect r = NSMakeRect(p.x - 11, p.y - 11, 22, 22);
    [NSGraphicsContext saveGraphicsState];
    NSShadow* sh = [NSShadow new];
    sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.35];
    sh.shadowBlurRadius = 4;
    sh.shadowOffset = NSMakeSize(0, -1);
    [sh set];
    [NSColor.whiteColor setFill];
    [[NSBezierPath bezierPathWithOvalInRect:r] fill];
    [NSGraphicsContext restoreGraphicsState];
    [ThemePadColor(v.pointValue) setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(r, 3, 3)] fill];
  }
}
- (void)mouseDown:(NSEvent*)e {
  NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
  NSMutableArray<NSValue*>* dots = self.owner.dots;
  self.dragging = -1;
  for (NSInteger i = (NSInteger)dots.count - 1; i >= 0; --i) {
    NSPoint d = [self pointFor:dots[(NSUInteger)i].pointValue];
    if (hypot(d.x - p.x, d.y - p.y) <= 14) { self.dragging = i; break; }
  }
  if (self.dragging < 0) {  // a click on the pad moves the last dot there (or adds the first one)
    if (!dots.count) [dots addObject:[NSValue valueWithPoint:[self unitFor:p]]];
    self.dragging = (NSInteger)dots.count - 1;
  }
  [self mouseDragged:e];
}
- (void)mouseDragged:(NSEvent*)e {
  if (self.dragging < 0) return;
  NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
  [self.owner moveDot:(NSUInteger)self.dragging toUnitPoint:[self unitFor:p]];
}
- (void)mouseUp:(NSEvent*)e { self.dragging = -1; }
- (void)viewDidChangeEffectiveAppearance { self.needsDisplay = YES; }
@end

// Intensity as a wave: the further right, the tighter the wave (Arc draws its transparency control this way).
@interface ThemeWaveSlider : NSControl
@property(nonatomic) double value;  // 0.1 ... 1
@end
@implementation ThemeWaveSlider
- (BOOL)showsKnob { return self.enabled; }
- (void)drawRect:(NSRect)dirty {
  BOOL dark = PickerDark(self);
  NSRect b = NSInsetRect(self.bounds, 10, 0);
  CGFloat mid = NSMidY(self.bounds), knobX = NSMinX(b) + (self.value - 0.1) / 0.9 * NSWidth(b);
  NSRect track = NSMakeRect(NSMinX(self.bounds), mid - 7, NSWidth(self.bounds), 14);
  [[NSColor colorWithWhite:dark ? 1 : 0 alpha:dark ? 0.08 : 0.06] setFill];
  [[NSBezierPath bezierPathWithRoundedRect:track xRadius:7 yRadius:7] fill];
  NSBezierPath* wave = [NSBezierPath bezierPath], *done = [NSBezierPath bezierPath];
  double cycles = self.enabled ? 3 + 9 * (self.value - 0.1) / 0.9 : 7;
  for (CGFloat x = NSMinX(b); x <= NSMaxX(b); x += 1) {
    CGFloat t = (x - NSMinX(b)) / NSWidth(b);
    NSPoint p = NSMakePoint(x, mid + 9 * sin(t * cycles * 2 * M_PI));
    if (x == NSMinX(b)) [wave moveToPoint:p]; else [wave lineToPoint:p];
    if (x <= knobX) { if (x == NSMinX(b)) [done moveToPoint:p]; else [done lineToPoint:p]; }
  }
  [(dark ? [NSColor colorWithWhite:1 alpha:0.28] : [NSColor colorWithWhite:0 alpha:0.22]) setStroke];
  wave.lineWidth = 4;
  wave.lineCapStyle = NSLineCapStyleRound;
  [wave stroke];
  if (!self.showsKnob) return;
  [(dark ? [NSColor colorWithWhite:1 alpha:0.8] : [NSColor colorWithWhite:0 alpha:0.6]) setStroke];
  done.lineWidth = 4;
  done.lineCapStyle = NSLineCapStyleRound;
  [done stroke];
  NSRect k = NSMakeRect(knobX - 9, mid - 9, 18, 18);
  [NSGraphicsContext saveGraphicsState];
  NSShadow* sh = [NSShadow new];
  sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.3];
  sh.shadowBlurRadius = 3;
  sh.shadowOffset = NSMakeSize(0, -1);
  [sh set];
  [NSColor.whiteColor setFill];
  [[NSBezierPath bezierPathWithOvalInRect:k] fill];
  [NSGraphicsContext restoreGraphicsState];
}
- (void)mouseDown:(NSEvent*)e { [self track:e]; }
- (void)mouseDragged:(NSEvent*)e { [self track:e]; }
- (void)track:(NSEvent*)e {
  NSRect b = NSInsetRect(self.bounds, 10, 0);
  CGFloat x = [self convertPoint:e.locationInWindow fromView:nil].x;
  self.value = 0.1 + 0.9 * MAX(0, MIN(1, (x - NSMinX(b)) / NSWidth(b)));
  self.needsDisplay = YES;
  [self sendAction:self.action to:self.target];
}
- (void)viewDidChangeEffectiveAppearance { self.needsDisplay = YES; }
@end

// Grain as a dial: drag up or around to turn it; the tick shows how much.
@interface ThemeGrainDial : NSControl
@property(nonatomic) double value;  // 0 ... 1
@end
@implementation ThemeGrainDial {
  NSPoint _start;
  double _startValue;
}
- (void)drawRect:(NSRect)dirty {
  BOOL dark = PickerDark(self);
  NSPoint c = NSMakePoint(NSMidX(self.bounds), NSMidY(self.bounds));
  CGFloat ring = NSWidth(self.bounds) / 2 - 3, inner = ring * 0.62;
  NSColor* dim = [NSColor colorWithWhite:dark ? 1 : 0 alpha:dark ? 0.25 : 0.2];
  NSColor* lit = [NSColor colorWithWhite:dark ? 1 : 0 alpha:dark ? 0.85 : 0.6];
  const int n = 24;
  for (int i = 0; i < n; ++i) {  // clockwise from the top
    double a = M_PI / 2 - i * 2 * M_PI / n;
    [(i < lround(self.value * n) ? lit : dim) setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(c.x + cos(a) * ring - 2, c.y + sin(a) * ring - 2, 4, 4)] fill];
  }
  NSBezierPath* o = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(c.x - inner, c.y - inner, 2 * inner, 2 * inner)];
  [(dark ? [NSColor colorWithWhite:1 alpha:0.06] : NSColor.whiteColor) setFill];
  [o fill];
  [(dark ? [NSColor colorWithWhite:1 alpha:0.2] : [NSColor colorWithWhite:0 alpha:0.15]) setStroke];
  o.lineWidth = 1;
  [o stroke];
}
- (void)mouseDown:(NSEvent*)e {
  _start = [self convertPoint:e.locationInWindow fromView:nil];
  _startValue = self.value;
}
- (void)mouseDragged:(NSEvent*)e {
  NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
  self.value = MAX(0, MIN(1, _startValue + ((p.y - _start.y) + (p.x - _start.x)) / 120.0));
  self.needsDisplay = YES;
  [self sendAction:self.action to:self.target];
}
- (void)viewDidChangeEffectiveAppearance { self.needsDisplay = YES; }
@end

@interface ThemeSwatch : NSButton
@property(nonatomic, copy) NSArray<NSString*>* colors;
@end
@implementation ThemeSwatch
- (void)drawRect:(NSRect)dirty {
  NSRect r = NSInsetRect(self.bounds, 1.5, 1.5);
  NSBezierPath* o = [NSBezierPath bezierPathWithOvalInRect:r];
  NSMutableArray* cs = [NSMutableArray array];
  for (NSString* h in self.colors) if (NSColor* c = FromHex(h)) [cs addObject:c];
  if (cs.count > 1) [[[NSGradient alloc] initWithColors:cs] drawInBezierPath:o angle:-45];
  else { [(NSColor*)cs.firstObject ?: NSColor.grayColor setFill]; [o fill]; }
  [(PickerDark(self) ? [NSColor colorWithWhite:1 alpha:0.2] : [NSColor colorWithWhite:0 alpha:0.12]) setStroke];
  o.lineWidth = 1;
  [o stroke];
}
@end

#pragma mark Controller

@implementation ThemePickerController {
  NSMutableArray<NSValue*>* _dots;
  double _intensity, _grain;
  NSString* _scheme;
  ThemePadView* _pad;
  ThemeWaveSlider* _wave;
  ThemeGrainDial* _dial;
  NSArray<NSButton*>* _modes;  // automatic, light, dark
  NSTextField* _hint;          // "Tap to pick a color for this space" while there's no colour
  NSButton* _plus, *_minus;
  NSMutableArray<ThemeSwatch*>* _swatches;
  NSUInteger _page;
  NSButton *_prev, *_next;
  NSArray<NSString*>* _exactColors;  // a preset's own colours until a dot moves
}

- (instancetype)initWithColors:(NSArray<NSString*>*)colors intensity:(double)intensity grain:(double)grain scheme:(NSString*)scheme {
  if ((self = [super initWithNibName:nil bundle:nil])) {
    _dots = [NSMutableArray array];
    for (NSString* h in colors)
      if (NSColor* c = FromHex(h)) [_dots addObject:[NSValue valueWithPoint:ThemePadPointForColor(c)]];
    while (_dots.count > 3) [_dots removeLastObject];
    _exactColors = colors.count ? [colors subarrayWithRange:NSMakeRange(0, MIN(colors.count, (NSUInteger)3))] : nil;
    _intensity = colors.count ? MAX(0.1, MIN(1, intensity ?: 0.5)) : 0.5;
    _grain = MAX(0, MIN(1, grain));
    _scheme = [scheme isEqual:@"light"] || [scheme isEqual:@"dark"] ? scheme : @"auto";
  }
  return self;
}

- (NSMutableArray<NSValue*>*)dots { return _dots; }

// Arc's layout (shots/arc/4/theme-editor-*): a 356 x 506 popover beside the Space title. The dotted pad fills the
// top (8 pt in), with automatic / light / dark centred at its top (the chosen one outlined in blue), "Tap to pick a
// color for this space" in its middle while there's no colour, and - and + centred at its bottom. Under it, a row of
// nine swatches between < and >; at the bottom, the intensity wave and the grain dial.
static const CGFloat kThemeW = 356, kThemeH = 506, kThemePadSide = 340, kThemePadH = 338;
- (void)loadView {
  const CGFloat W = kThemeW, H = kThemeH;
  NSView* v = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, W, H)];
  _pad = [[ThemePadView alloc] initWithFrame:NSMakeRect(8, H - 8 - kThemePadH, kThemePadSide, kThemePadH)];
  _pad.owner = self;
  _pad.dragging = -1;
  NSMutableArray* modes = [NSMutableArray array];
  NSArray* names = @[ @"sparkles", @"sun.max", @"moon" ], *tips = @[ @"Automatic", @"Light", @"Dark" ];
  for (NSUInteger i = 0; i < 3; ++i) {
    NSImage* img = [[NSImage imageWithSystemSymbolName:names[i] accessibilityDescription:tips[i]]
        imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:15 weight:NSFontWeightMedium]];
    NSButton* b = [NSButton buttonWithImage:img target:self action:@selector(modeClicked:)];
    b.bordered = NO;
    b.tag = (NSInteger)i;
    b.toolTip = tips[i];
    b.wantsLayer = YES;
    b.layer.cornerRadius = 5;
    b.contentTintColor = NSColor.labelColor;
    b.frame = NSMakeRect(round(W / 2 - 15 + ((CGFloat)i - 1) * 40), H - 46 - 15, 30, 30);
    [modes addObject:b];
  }
  _modes = modes;
  _hint = [NSTextField labelWithString:@"Tap to pick a color for this space"];
  _hint.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
  _hint.textColor = NSColor.secondaryLabelColor;
  _hint.alignment = NSTextAlignmentCenter;
  _hint.frame = NSMakeRect(8, H - 177 - 8, kThemePadSide, 16);
  _minus = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"minus" accessibilityDescription:@"Remove a colour"]
                              target:self action:@selector(removeDot)];
  _plus = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"plus" accessibilityDescription:@"Add a colour"]
                             target:self action:@selector(addDot)];
  for (NSButton* b in @[ _minus, _plus ]) {
    b.bordered = NO;
    b.image = [b.image imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:14
                                                                                                   weight:NSFontWeightMedium]];
    b.contentTintColor = NSColor.secondaryLabelColor;
  }
  _minus.toolTip = @"Remove a colour";
  _plus.toolTip = @"Add a colour";
  _minus.frame = NSMakeRect(W / 2 - 20 - 11, H - 315 - 11, 22, 22);
  _plus.frame = NSMakeRect(W / 2 + 20 - 11, H - 315 - 11, 22, 22);
  const CGFloat rowY = H - 380;  // the swatch row's centre
  NSButton* prev = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"chevron.left" accessibilityDescription:@"Previous"]
                                      target:self action:@selector(prevPage:)];
  NSButton* next = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"chevron.right" accessibilityDescription:@"Next"]
                                      target:self action:@selector(nextPage:)];
  for (NSButton* b in @[ prev, next ]) {
    b.bordered = NO;
    b.contentTintColor = NSColor.secondaryLabelColor;
  }
  _prev = prev;
  _next = next;
  prev.frame = NSMakeRect(24 - 8, rowY - 12, 16, 24);
  next.frame = NSMakeRect(332 - 8, rowY - 12, 16, 24);
  _swatches = [NSMutableArray array];
  const CGFloat sw = 24, pitch = 29.5;
  for (NSUInteger i = 0; i < 9; ++i) {
    ThemeSwatch* s = [[ThemeSwatch alloc] initWithFrame:NSMakeRect(round(60 + i * pitch - sw / 2), rowY - sw / 2, sw, sw)];
    s.bordered = NO;
    s.title = @"";
    s.tag = (NSInteger)i;
    s.target = self;
    s.action = @selector(swatchClicked:);
    [_swatches addObject:s];
    [v addSubview:s];
  }
  const CGFloat lowY = H - 450;  // the wave and dial's centre
  _wave = [[ThemeWaveSlider alloc] initWithFrame:NSMakeRect(19, lowY - 17, 222, 34)];
  _wave.value = _intensity;
  _wave.target = self;
  _wave.action = @selector(waveChanged:);
  _wave.toolTip = @"Intensity";
  _dial = [[ThemeGrainDial alloc] initWithFrame:NSMakeRect(299 - 35, lowY - 35, 70, 70)];
  _dial.value = _grain;
  _dial.target = self;
  _dial.action = @selector(dialChanged:);
  _dial.toolTip = @"Grain";
  [v addSubview:_pad];
  for (NSView* x in @[ _hint, _minus, _plus, _wave, _dial, prev, next ]) [v addSubview:x];
  for (NSView* x in _modes) [v addSubview:x];
  self.view = v;
  self.preferredContentSize = v.frame.size;
  [self showPage:0];
  [self refreshControls];
  [self styleModes];
}
- (void)styleModes {
  NSUInteger on = [@[ @"auto", @"light", @"dark" ] indexOfObject:_scheme];
  for (NSButton* b in _modes) {
    BOOL sel = (NSUInteger)b.tag == on;
    b.layer.borderWidth = sel ? 2 : 0;
    b.layer.borderColor = NSColor.controlAccentColor.CGColor;
    BOOL dark = PickerDark(self.view);
    b.layer.backgroundColor =
        sel ? [NSColor colorWithWhite:dark ? 1 : 0 alpha:dark ? 0.14 : 0.10].CGColor : NSColor.clearColor.CGColor;
  }
}
- (NSDictionary*)layoutForTest {
  (void)self.view;
  NSMutableArray* modes = [NSMutableArray array];
  for (NSButton* b in _modes) [modes addObject:[NSValue valueWithRect:b.frame]];
  return @{
    @"size" : [NSValue valueWithSize:self.view.frame.size],
    @"pad" : [NSValue valueWithRect:_pad.frame],
    @"modes" : modes,
    @"selectedMode" : @([@[ @"auto", @"light", @"dark" ] indexOfObject:_scheme]),
    @"modeOutline" : @(_modes[[@[ @"auto", @"light", @"dark" ] indexOfObject:_scheme]].layer.borderWidth),
    @"hint" : @(!_hint.hidden),
    @"page" : @(_page),
    @"firstSwatchColors" : @(_swatches.firstObject.colors.count),
    @"prevEnabled" : @(_prev.enabled),
    @"nextEnabled" : @(_next.enabled),
    @"waveKnob" : @([_wave showsKnob]),
    @"minusVisible" : @(!_minus.hidden && _minus.alphaValue > 0.9),
    @"plus" : [NSValue valueWithRect:_plus.frame],
    @"minus" : [NSValue valueWithRect:_minus.frame],
    @"swatch" : [NSValue valueWithRect:_swatches.firstObject.frame],
    @"swatchLast" : [NSValue valueWithRect:_swatches.lastObject.frame],
    @"wave" : [NSValue valueWithRect:_wave.frame],
    @"dial" : [NSValue valueWithRect:_dial.frame],
  };
}

- (void)showPage:(NSUInteger)page {
  NSArray* p = PresetPages()[page % PresetPages().count];
  _page = page % PresetPages().count;
  _prev.enabled = _page > 0;
  _next.enabled = _page + 1 < PresetPages().count;
  for (NSUInteger i = 0; i < _swatches.count; ++i) {
    _swatches[i].colors = i < p.count ? p[i] : @[];
    _swatches[i].hidden = i >= p.count;
    _swatches[i].needsDisplay = YES;
  }
}
- (void)prevPage:(id)sender {
  if (_page) [self showPage:_page - 1];
}
- (void)nextPage:(id)sender {
  if (_page + 1 < PresetPages().count) [self showPage:_page + 1];
}
- (NSUInteger)presetPageCount { return PresetPages().count; }

- (void)refreshControls {
  _plus.enabled = _dots.count < 3;  // - stays as Arc shows it; with no colour it does nothing
  _wave.enabled = _dots.count > 0;  // Arc: a grey wave with no knob until there's a colour
  _wave.needsDisplay = YES;
  _pad.needsDisplay = YES;
  _hint.hidden = _dots.count > 0;
}

- (NSArray<NSString*>*)colors {
  if (_exactColors.count == _dots.count && _exactColors) return _exactColors;
  NSMutableArray* out = [NSMutableArray array];
  for (NSValue* d in _dots) [out addObject:Hex(ThemePadColor(d.pointValue))];
  return out;
}
- (double)intensity { return _intensity; }
- (double)grain { return _grain; }
- (NSString*)scheme { return _scheme; }

- (void)padDidChange {
  [self refreshControls];
  if (self.themeChanged) self.themeChanged(self.colors, _intensity, _grain);
}

- (void)addDot {
  if (_dots.count >= 3) return;
  _exactColors = nil;
  NSPoint last = _dots.count ? _dots.lastObject.pointValue : NSMakePoint(0.7, 0.55);
  NSPoint p = _dots.count ? NSMakePoint(fmod(last.x + 0.2, 1.0), MAX(0.15, MIN(0.85, last.y + (_dots.count == 1 ? -0.2 : 0.25))))
                          : last;
  [_dots addObject:[NSValue valueWithPoint:p]];
  [self padDidChange];
}
- (void)removeDot {
  if (!_dots.count) return;
  [_dots removeLastObject];
  _exactColors = nil;
  [self padDidChange];
}
- (void)moveDot:(NSUInteger)index toUnitPoint:(NSPoint)p {
  if (index >= _dots.count) return;
  _exactColors = nil;
  _dots[index] = [NSValue valueWithPoint:NSMakePoint(MAX(0, MIN(1, p.x)), MAX(0, MIN(1, p.y)))];
  [self padDidChange];
}
- (void)pickPreset:(NSUInteger)index onPage:(NSUInteger)page {
  NSArray* p = PresetPages()[page % PresetPages().count];
  if (index >= p.count) return;
  NSArray<NSString*>* colors = p[index];
  [_dots removeAllObjects];
  for (NSString* h in colors) [_dots addObject:[NSValue valueWithPoint:ThemePadPointForColor(FromHex(h))]];
  _exactColors = colors;
  [self padDidChange];
}
- (void)swatchClicked:(NSButton*)sender { [self pickPreset:(NSUInteger)sender.tag onPage:_page]; }

- (void)chooseScheme:(NSString*)scheme {
  _scheme = [scheme isEqual:@"light"] || [scheme isEqual:@"dark"] ? scheme : @"auto";
  [self styleModes];
  if (self.schemeChanged) self.schemeChanged(_scheme);
}
- (void)modeClicked:(NSButton*)sender {
  [self chooseScheme:@[ @"auto", @"light", @"dark" ][(NSUInteger)MAX(0, MIN(2, sender.tag))]];
}
- (void)setIntensityValue:(double)v {
  _intensity = MAX(0.1, MIN(1, v));
  _wave.value = _intensity;
  _wave.needsDisplay = YES;
  if (_dots.count && self.themeChanged) self.themeChanged(self.colors, _intensity, _grain);
}
- (void)setGrainValue:(double)v {
  _grain = MAX(0, MIN(1, v));
  _dial.value = _grain;
  _dial.needsDisplay = YES;
  if (self.themeChanged) self.themeChanged(self.colors, _intensity, _grain);
}
- (void)waveChanged:(ThemeWaveSlider*)s { [self setIntensityValue:s.value]; }
- (void)dialChanged:(ThemeGrainDial*)d { [self setGrainValue:d.value]; }

- (NSString*)lookDescription {
  (void)self.view;
  NSUInteger shown = 0;
  for (ThemeSwatch* s in _swatches) shown += !s.hidden;
  return [NSString stringWithFormat:@"pad=%d dots=%lu modes=%ld wave=%d dial=%d swatches=%lu pages=%lu plusMinus=%d",
                                    _pad != nil, (unsigned long)_dots.count, (long)_modes.count, _wave != nil, _dial != nil,
                                    (unsigned long)shown, (unsigned long)PresetPages().count, _plus != nil && _minus != nil];
}
@end
