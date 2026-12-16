// Arc's sidebar "+" menu, as Arc 1.177 draws it (shots/arc/3/bottom-plus-menu-*.png): not a native menu but a panel
// over the sidebar from 10 pt in to 9 pt short of the page card (210 pt in Arc's shot), rounded 12 pt, with a tail under it pointing at the
// + button, which turns into an x while it's open. Rows are 40 pt: an icon at 18 pt, the title at 51 pt (13 pt medium),
// the keys right-aligned to 22 pt from the edge in Arc's lilac; lines between the groups sit in 16 pt gaps, 9 pt above and below the rows. New Tab is
// selected as it opens; Up / Down move, Return runs, Esc or a click outside closes. The rows come from -newItemMenu,
// so the panel and its native-menu form (tests, accessibility) never disagree. Holding Option turns New Folder into New
// Live Folder (a NotArc extra Arc doesn't have; its menu opens from the row).
#import <objc/runtime.h>

#import "app/main_window.h"

namespace {
const CGFloat kPlusRow = 40, kPlusGap = 16, kPlusPad = 9, kPlusTail = 6, kPlusTailHalf = 7, kPlusRadius = 12;

NSColor* PlusHex(unsigned rgb) {
  return [NSColor colorWithSRGBRed:((rgb >> 16) & 255) / 255.0 green:((rgb >> 8) & 255) / 255.0 blue:(rgb & 255) / 255.0
                             alpha:1];
}
// Arc's colors for its default theme, measured from its shots.
NSColor* PlusPanelColor(BOOL dark) { return PlusHex(dark ? 0x040627 : 0xFDFDFF); }
NSColor* PlusSelectedColor(BOOL dark) { return PlusHex(dark ? 0x2E3391 : 0xD2D5FF); }
NSColor* PlusKeysColor(BOOL dark) { return PlusHex(dark ? 0x777780 : 0xA5AAFF); }
NSString* PlusHexString(NSColor* c) {
  NSColor* s = [c colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
  return [NSString stringWithFormat:@"#%02lX%02lX%02lX", lround(s.redComponent * 255), lround(s.greenComponent * 255),
                                    lround(s.blueComponent * 255)];
}
NSString* PlusKeys(NSMenuItem* it) {
  if (!it.keyEquivalent.length) return @"";
  NSEventModifierFlags m = it.keyEquivalentModifierMask;
  NSMutableString* s = [NSMutableString string];
  if (m & NSEventModifierFlagControl) [s appendString:@"⌃"];
  if (m & NSEventModifierFlagOption) [s appendString:@"⌥"];
  if (m & NSEventModifierFlagShift) [s appendString:@"⇧"];
  if (m & NSEventModifierFlagCommand) [s appendString:@"⌘"];
  [s appendString:it.keyEquivalent.uppercaseString];
  return s;
}
}  // namespace

@class PlusMenuView;

// One row: its menu item (and the Option alternate, if any), drawn by the panel's view.
@interface PlusMenuRow : NSObject
@property(nonatomic, strong) NSMenuItem* item;
@property(nonatomic, strong) NSMenuItem* alternate;
@property(nonatomic) NSRect frame;  // in the view (flipped)
@end
@implementation PlusMenuRow
@end

@interface PlusMenuPanel : NSPanel
@end
@implementation PlusMenuPanel
- (BOOL)canBecomeKeyWindow { return YES; }
@end

@interface PlusMenuView : NSView
@property(nonatomic, weak) MainWindowController* owner;
@property(nonatomic, strong) NSMutableArray<PlusMenuRow*>* rows;  // rows, nil entries never (lines are kept apart)
@property(nonatomic, strong) NSMutableArray<NSNumber*>* lines;    // y of each line (flipped)
@property(nonatomic) NSInteger selected;
@property(nonatomic) BOOL option;
@property(nonatomic) CGFloat tailX;  // in the view
@property(nonatomic) CGFloat bodyHeight;
@end

@implementation PlusMenuView
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent*)e { return YES; }
- (NSMenuItem*)itemOfRow:(PlusMenuRow*)r { return self.option && r.alternate ? r.alternate : r.item; }
// Light or dark as the window it belongs to is now: its Space's Light / Dark / Automatic (applyColorScheme). A child
// panel doesn't follow its parent's appearance by itself.
- (BOOL)dark {
  NSWindow* win = self.owner.window;
  NSAppearance* a = win ? win.effectiveAppearance : NSApp.effectiveAppearance;
  return [[a bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]]
      isEqualToString:NSAppearanceNameDarkAqua];
}
- (void)drawRect:(NSRect)dirty {
  BOOL dark = self.dark;
  CGFloat w = self.bounds.size.width, h = self.bodyHeight;
  NSBezierPath* body = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0, 0, w, h) xRadius:kPlusRadius yRadius:kPlusRadius];
  NSBezierPath* tail = [NSBezierPath bezierPath];
  [tail moveToPoint:NSMakePoint(self.tailX - kPlusTailHalf, h - 0.5)];
  [tail lineToPoint:NSMakePoint(self.tailX, h + kPlusTail)];
  [tail lineToPoint:NSMakePoint(self.tailX + kPlusTailHalf, h - 0.5)];
  [tail closePath];
  [PlusPanelColor(dark) setFill];
  [body fill];
  [tail fill];
  NSColor* accent = PlusSelectedColor(dark);
  for (NSNumber* y in self.lines) {
    [accent setFill];
    NSRectFill(NSMakeRect(10, y.doubleValue, w - 20, 1));
  }
  NSColor* ink = dark ? NSColor.whiteColor : NSColor.blackColor;
  NSDictionary* titleAttrs = @{NSFontAttributeName : [NSFont systemFontOfSize:13 weight:NSFontWeightMedium],
                               NSForegroundColorAttributeName : ink};
  NSDictionary* keyAttrs = @{NSFontAttributeName : [NSFont systemFontOfSize:12 weight:NSFontWeightRegular],
                             NSForegroundColorAttributeName : PlusKeysColor(dark), NSKernAttributeName : @2};
  NSImageSymbolConfiguration* cfg = [NSImageSymbolConfiguration configurationWithPointSize:16 weight:NSFontWeightRegular];
  [self.rows enumerateObjectsUsingBlock:^(PlusMenuRow* r, NSUInteger i, BOOL*) {
    NSRect f = r.frame;
    if ((NSInteger)i == self.selected) {
      [accent setFill];
      [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(8, NSMinY(f), w - 16, kPlusRow) xRadius:8 yRadius:8] fill];
    }
    NSMenuItem* it = [self itemOfRow:r];
    NSImage* img = [it.image imageWithSymbolConfiguration:cfg];
    if (img) {
      NSImage* tinted = [NSImage imageWithSize:img.size flipped:NO drawingHandler:^BOOL(NSRect rr) {
        [img drawInRect:rr];
        [ink set];
        NSRectFillUsingOperation(rr, NSCompositingOperationSourceAtop);
        return YES;
      }];
      NSSize s = img.size;
      [tinted drawInRect:NSMakeRect(18 + (20 - s.width) / 2, NSMidY(f) - s.height / 2, s.width, s.height) fromRect:NSZeroRect
               operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    }
    NSAttributedString* t = [[NSAttributedString alloc] initWithString:it.title attributes:titleAttrs];
    [t drawAtPoint:NSMakePoint(51, NSMidY(f) - t.size.height / 2)];
    NSString* k = PlusKeys(it);
    if (k.length) {
      NSAttributedString* ks = [[NSAttributedString alloc] initWithString:k attributes:keyAttrs];
      [ks drawAtPoint:NSMakePoint(w - 22 - ks.size.width + 2, NSMidY(f) - ks.size.height / 2)];
    }
  }];
}
- (NSInteger)rowAtPoint:(NSPoint)p {
  for (NSUInteger i = 0; i < self.rows.count; ++i)
    if (NSPointInRect(p, self.rows[i].frame)) return (NSInteger)i;
  return -1;
}
- (void)updateTrackingAreas {
  for (NSTrackingArea* a in self.trackingAreas) [self removeTrackingArea:a];
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:self.bounds
                                                     options:NSTrackingMouseMoved | NSTrackingActiveAlways | NSTrackingInVisibleRect
                                                       owner:self
                                                    userInfo:nil]];
  [super updateTrackingAreas];
}
- (void)mouseMoved:(NSEvent*)e {
  NSInteger r = [self rowAtPoint:[self convertPoint:e.locationInWindow fromView:nil]];
  if (r >= 0 && r != self.selected) {
    self.selected = r;
    self.needsDisplay = YES;
  }
}
- (void)mouseUp:(NSEvent*)e {
  NSInteger r = [self rowAtPoint:[self convertPoint:e.locationInWindow fromView:nil]];
  if (r >= 0) [self runRow:r];
}
- (void)flagsChanged:(NSEvent*)e {
  self.option = (e.modifierFlags & NSEventModifierFlagOption) != 0;
  self.needsDisplay = YES;
}
- (void)runRow:(NSInteger)i {
  PlusMenuRow* r = self.rows[(NSUInteger)i];
  NSMenuItem* it = [self itemOfRow:r];
  MainWindowController* o = self.owner;
  if (it.submenu) {  // New Live Folder: its own menu, from the row
    NSRect f = r.frame;
    [it.submenu popUpMenuPositioningItem:nil atLocation:NSMakePoint(NSMaxX(f) - 20, NSMaxY(f)) inView:self];
    [o closePlusMenu];
    return;
  }
  [o closePlusMenu];
  if (it.action) [NSApp sendAction:it.action to:it.target ?: o from:it];
}
- (void)keyDown:(NSEvent*)e {
  unichar c = e.charactersIgnoringModifiers.length ? [e.charactersIgnoringModifiers characterAtIndex:0] : 0;
  [self handleKey:c];
}
- (void)handleKey:(unichar)c {
  NSInteger n = (NSInteger)self.rows.count;
  if (c == NSUpArrowFunctionKey) self.selected = (self.selected - 1 + n) % n;
  else if (c == NSDownArrowFunctionKey) self.selected = (self.selected + 1) % n;
  else if (c == '\r' || c == 3 || c == ' ') {
    if (self.selected >= 0) [self runRow:self.selected];
    return;
  } else if (c == 27) {
    [self.owner closePlusMenu];
    return;
  }
  self.needsDisplay = YES;
}
- (void)cancelOperation:(id)sender { [self.owner closePlusMenu]; }
@end

static const void* kPlusPanelKey = &kPlusPanelKey;
static const void* kPlusButtonKey = &kPlusButtonKey;
static const void* kPlusMonitorKey = &kPlusMonitorKey;

@implementation MainWindowController (PlusMenu)

- (PlusMenuPanel*)plusPanelObject { return objc_getAssociatedObject(self, kPlusPanelKey); }
- (PlusMenuView*)plusView { return (PlusMenuView*)self.plusPanelObject.contentView; }

- (void)showPlusMenuFrom:(NSButton*)plus {
  if (self.plusPanelObject.isVisible) {
    [self closePlusMenu];
    return;
  }
  NSWindow* win = self.window;
  PlusMenuView* v = [PlusMenuView new];
  v.owner = self;
  v.rows = [NSMutableArray array];
  v.lines = [NSMutableArray array];
  CGFloat y = kPlusPad;
  PlusMenuRow* last = nil;
  for (NSMenuItem* it in [self newItemMenu].itemArray) {
    if (it.isSeparatorItem) {
      [v.lines addObject:@(y + kPlusGap / 2)];
      y += kPlusGap;
      continue;
    }
    if (it.isAlternate) {
      last.alternate = it;
      continue;
    }
    PlusMenuRow* r = [PlusMenuRow new];
    r.item = it;
    r.frame = NSMakeRect(0, y, 0, kPlusRow);
    [v.rows addObject:r];
    last = r;
    y += kPlusRow;
  }
  y += kPlusPad;
  CGFloat width = MAX(200, self.sidebarWidth - 19);  // Arc's: 10 pt in from the left, 9 pt short of the page card
  for (PlusMenuRow* r in v.rows) r.frame = NSMakeRect(0, NSMinY(r.frame), width, kPlusRow);
  v.bodyHeight = y;
  v.selected = (NSInteger)v.rows.count - 1;  // Arc opens with New Tab selected
  // Where: 10 pt in from the window's left, its tail's tip 2 pt above the + button, pointing at its middle.
  NSRect pb = [plus convertRect:plus.bounds toView:nil];
  CGFloat left = 10;
  CGFloat bottom = NSMaxY(pb) + 2;  // the tail's tip
  v.tailX = MIN(width - kPlusTailHalf - 4, MAX(kPlusRadius + kPlusTailHalf, NSMidX(pb) - left));
  NSRect inWindow = NSMakeRect(left, bottom, width, y + kPlusTail);
  NSRect onScreen = [win convertRectToScreen:inWindow];
  v.frame = NSMakeRect(0, 0, width, y + kPlusTail);
  PlusMenuPanel* panel = [[PlusMenuPanel alloc] initWithContentRect:onScreen
                                                          styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                            backing:NSBackingStoreBuffered
                                                              defer:NO];
  panel.opaque = NO;
  panel.backgroundColor = NSColor.clearColor;
  panel.hasShadow = YES;
  panel.releasedWhenClosed = NO;
  panel.appearance = [NSAppearance appearanceNamed:v.dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
  panel.contentView = v;
  objc_setAssociatedObject(self, kPlusPanelKey, panel, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  objc_setAssociatedObject(self, kPlusButtonKey, plus, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  [win addChildWindow:panel ordered:NSWindowAbove];
  if (win.isVisible) [panel makeKeyAndOrderFront:nil];
  else [panel orderFront:nil];  // hidden test windows: shown but never key
  [panel makeFirstResponder:v];
  plus.frameCenterRotation = -45;  // Arc's + turns into an x
  plus.needsDisplay = YES;
  __weak MainWindowController* weakSelf = self;
  __weak PlusMenuPanel* weakPanel = panel;
  id monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown |
                                                             NSEventMaskKeyDown | NSEventMaskFlagsChanged
                                                     handler:^NSEvent*(NSEvent* e) {
    PlusMenuPanel* p = weakPanel;
    if (!p.isVisible) return e;
    if (e.type == NSEventTypeFlagsChanged) {
      [(PlusMenuView*)p.contentView flagsChanged:e];
      return e;
    }
    if (e.type == NSEventTypeKeyDown) {
      if (e.window == p) return e;
      [(PlusMenuView*)p.contentView keyDown:e];  // keys go to the menu while it's up, as in Arc
      return nil;
    }
    if (e.window != p) [weakSelf closePlusMenu];  // a click anywhere else closes it
    return e;
  }];
  objc_setAssociatedObject(self, kPlusMonitorKey, monitor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

- (void)closePlusMenu {
  id monitor = objc_getAssociatedObject(self, kPlusMonitorKey);
  if (monitor) [NSEvent removeMonitor:monitor];
  objc_setAssociatedObject(self, kPlusMonitorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  PlusMenuPanel* panel = self.plusPanelObject;
  if (panel) {
    [self.window removeChildWindow:panel];
    [panel orderOut:nil];
  }
  NSButton* plus = objc_getAssociatedObject(self, kPlusButtonKey);
  plus.frameCenterRotation = 0;
  plus.needsDisplay = YES;
}

#pragma mark Tests

static NSButton* FindPlus(NSView* v) {
  if ([v isKindOfClass:NSButton.class] && ((NSButton*)v).action == @selector(showNewMenu:)) return (NSButton*)v;
  for (NSView* c in v.subviews)
    if (NSButton* b = FindPlus(c)) return b;
  return nil;
}
- (NSButton*)plusButtonForTest { return FindPlus(self.window.contentView); }
- (NSArray<NSString*>*)plusMenuRowsForTest {
  NSMutableArray* out = [NSMutableArray array];
  for (NSMenuItem* it in [self newItemMenu].itemArray) {
    if (it.isAlternate) continue;
    if (it.isSeparatorItem) [out addObject:@"-"];
    else [out addObject:[NSString stringWithFormat:@"%@|%@|%d", it.title, PlusKeys(it), it.image != nil]];
  }
  return out;
}
- (NSWindow*)plusMenuPanel { return self.plusPanelObject; }
- (NSString*)plusMenuSelectedTitle {
  PlusMenuView* v = self.plusView;
  return v && v.selected >= 0 && v.selected < (NSInteger)v.rows.count ? [v itemOfRow:v.rows[(NSUInteger)v.selected]].title : nil;
}
- (NSString*)plusMenuRowTitleAt:(NSUInteger)i {
  PlusMenuView* v = self.plusView;
  return i < v.rows.count ? [v itemOfRow:v.rows[i]].title : nil;
}
- (CGFloat)plusMenuTailXForTest {
  PlusMenuPanel* p = self.plusPanelObject;
  return p ? p.frame.origin.x - self.window.frame.origin.x + self.plusView.tailX : -1;
}
- (CGFloat)plusMenuBodyHeightForTest { return self.plusView.bodyHeight; }
- (CGFloat)plusMenuRowHeightForTest { return self.plusView.rows.count ? NSHeight(self.plusView.rows[0].frame) : 0; }
- (NSString*)plusMenuColorsForTest {  // the colours the panel draws with, for its look now (light or dark)
  PlusMenuView* v = self.plusView;
  if (!v) return @"";
  BOOL dark = v.dark;
  return [NSString stringWithFormat:@"panel=%@ selected=%@ line=%@", PlusHexString(PlusPanelColor(dark)),
                                    PlusHexString(PlusSelectedColor(dark)), PlusHexString(PlusSelectedColor(dark))];
}
- (void)plusMenuKeyForTest:(unichar)key { [self.plusView handleKey:key]; }
- (void)plusMenuOptionForTest:(BOOL)down {
  self.plusView.option = down;
  self.plusView.needsDisplay = YES;
}

@end
