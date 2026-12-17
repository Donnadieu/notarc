// Hidden design renders for the visual parity checklist. See visual_shots.h for the plan format.
#import "app/visual_shots.h"
#import "app/welcome.h"
#import "app/downloads.h"

#include <dlfcn.h>
#include <objc/runtime.h>
#include <cstdio>
#include <initializer_list>
#include <string>

#import "app/arc_import.h"
#import "app/main_window.h"
#import "app/settings.h"

static const CGFloat kOffscreen = -30000;
static NSSize gSize = {1280, 820};

BOOL VisualShotsRequested(int argc, char* argv[], NSString** planPath) {
  for (int i = 1; i < argc; ++i)
    if (std::string(argv[i]).rfind("--visual-shots=", 0) == 0) {
      if (planPath) *planPath = [NSString stringWithUTF8String:argv[i] + strlen("--visual-shots=")];
      return YES;
    }
  return NO;
}

// macOS keeps windows on a screen; renders need them far away from every screen, so frames pass through as asked.
static NSRect PassThroughConstrain(id, SEL, NSRect r, NSScreen*) { return r; }

void VisualShotsPrepareWindow(NSWindow* window) {
  // Every window class, before any panel is first placed (a panel's first frame would otherwise land on a screen).
  for (Class k : {NSWindow.class, NSPanel.class, window.class})
    class_replaceMethod(k, @selector(constrainFrameRect:toScreen:), (IMP)PassThroughConstrain,
                        "{CGRect={CGPoint=dd}{CGSize=dd}}@:{CGRect={CGPoint=dd}{CGSize=dd}}@");
  [window setFrame:NSMakeRect(kOffscreen, kOffscreen, gSize.width, gSize.height) display:NO];
}

void VisualShotsKeepOffscreen(MainWindowController* controller) {
  NSWindow* main = controller.window;
  if (NSMinX(main.frame) > kOffscreen / 3) [main setFrameOrigin:NSMakePoint(kOffscreen, kOffscreen)];
  static NSMutableSet<Class>* patched = [NSMutableSet set];
  for (NSWindow* w in NSApp.windows) {
    if (![patched containsObject:w.class]) {
      [patched addObject:w.class];
      class_replaceMethod(w.class, @selector(constrainFrameRect:toScreen:), (IMP)PassThroughConstrain,
                          "{CGRect={CGPoint=dd}{CGSize=dd}}@:{CGRect={CGPoint=dd}{CGSize=dd}}@");
    }
    BOOL off = NSMaxX(w.frame) < kOffscreen / 3;
    w.alphaValue = off ? 1 : 0.01;  // anything that ever lands on a screen stays invisible
    w.ignoresMouseEvents = YES;
  }
}

typedef CGImageRef (*WindowImageFn)(CGRect, CGWindowListOption, CGWindowID, CGWindowImageOption);

static CGImageRef CopyWindowImage(NSWindow* w) {
  static WindowImageFn fn = (WindowImageFn)dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
  if (!fn) return NULL;
  return fn(CGRectNull, kCGWindowListOptionIncludingWindow, (CGWindowID)w.windowNumber,
            kCGWindowImageBoundsIgnoreFraming | kCGWindowImageBestResolution);
}

static BOOL WritePNG(CGImageRef img, NSString* path) {
  NSBitmapImageRep* rep = [[NSBitmapImageRep alloc] initWithCGImage:img];
  return [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
}

// The main window plus every offscreen panel above it (command bar, popovers, hover cards), drawn where they sit.
static BOOL ShootWindow(MainWindowController* c, NSString* path) {
  NSWindow* main = c.window;
  CGImageRef base = CopyWindowImage(main);
  if (!base) return NO;
  CGFloat scale = main.backingScaleFactor ?: 2;
  size_t W = CGImageGetWidth(base), H = CGImageGetHeight(base);
  CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef ctx = CGBitmapContextCreate(NULL, W, H, 8, 0, cs, kCGImageAlphaPremultipliedLast);
  CGColorSpaceRelease(cs);
  CGContextDrawImage(ctx, CGRectMake(0, 0, W, H), base);
  CGImageRelease(base);
  int children = 0;
  NSMutableArray<NSWindow*>* order = [NSMutableArray array];
  for (NSNumber* n in [NSWindow windowNumbersWithOptions:0].reverseObjectEnumerator) {  // back to front
    NSWindow* w = [NSApp windowWithWindowNumber:n.integerValue];
    if (w && w != main) [order addObject:w];
  }
  for (NSWindow* w in NSApp.windows)
    if (w != main && ![order containsObject:w]) [order addObject:w];
  for (NSWindow* w in order) {
    if (!w.isVisible || NSMaxX(w.frame) > kOffscreen / 3 || w.alphaValue < 0.9) continue;
    if (!NSIntersectsRect(NSInsetRect(main.frame, -400, -400), w.frame)) continue;
    CGImageRef ci = CopyWindowImage(w);
    if (!ci) continue;
    CGFloat x = (NSMinX(w.frame) - NSMinX(main.frame)) * scale, y = (NSMinY(w.frame) - NSMinY(main.frame)) * scale;
    CGContextDrawImage(ctx, CGRectMake(x, y, CGImageGetWidth(ci), CGImageGetHeight(ci)), ci);
    CGImageRelease(ci);
    children++;
  }
  CGImageRef out = CGBitmapContextCreateImage(ctx);
  CGContextRelease(ctx);
  BOOL ok = WritePNG(out, path);
  CGImageRelease(out);
  std::printf("VISUAL shot %s %s %zux%zu panels=%d\n", path.lastPathComponent.UTF8String, ok ? "ok" : "failed", W, H,
              children);
  return ok;
}

static ArcItem* FindTab(ArcSpace* space, NSString* text) {
  for (ArcItem* t in space.allTabs)
    if ([t.url containsString:text] || [t.displayTitle containsString:text]) return t;
  return nil;
}

@interface VisualPlan : NSObject
@property(nonatomic, weak) MainWindowController* controller;
@property(nonatomic, strong) NSArray<NSString*>* lines;
@property(nonatomic) NSUInteger next;
@property(nonatomic, copy) NSString* outDir;
- (void)step;
@end

// A sidebar tab "held" at a window point, for shots of drag previews (no real mouse).
@interface VisualDragInfo : NSObject <NSDraggingInfo>
@property(nonatomic, strong) NSPasteboard* pasteboard;
@property(nonatomic, weak) NSWindow* window;
@property(nonatomic) NSPoint loc;
@end
@implementation VisualDragInfo
@synthesize animatesToDestination, numberOfValidItemsForDrop, draggingFormation, springLoadingHighlight;
- (NSWindow*)draggingDestinationWindow { return self.window; }
- (NSDragOperation)draggingSourceOperationMask { return NSDragOperationMove; }
- (NSPoint)draggingLocation { return self.loc; }
- (NSPoint)draggedImageLocation { return self.loc; }
- (NSImage*)draggedImage { return nil; }
- (NSPasteboard*)draggingPasteboard { return self.pasteboard; }
- (id)draggingSource { return nil; }
- (NSInteger)draggingSequenceNumber { return 0; }
- (void)slideDraggedImageTo:(NSPoint)p {}
- (NSArray<NSString*>*)namesOfPromisedFilesDroppedAtDestination:(NSURL*)u { return @[]; }
- (void)enumerateDraggingItemsWithOptions:(NSDraggingItemEnumerationOptions)o forView:(NSView*)v classes:(NSArray*)c
                            searchOptions:(NSDictionary*)s usingBlock:(void (^)(NSDraggingItem*, NSInteger, BOOL*))b {}
- (void)resetSpringLoading {}
@end
static VisualDragInfo* VisualDragOf(ArcItem* item, NSWindow* win, NSPoint loc) {
  VisualDragInfo* d = [VisualDragInfo new];
  d.pasteboard = [NSPasteboard pasteboardWithName:@"io.github.donnadieu.notarc.visual.drag"];
  [d.pasteboard clearContents];
  [d.pasteboard setString:item.itemID forType:@"io.github.donnadieu.notarc.sidebar-item"];
  d.window = win;
  d.loc = loc;
  return d;
}

@implementation VisualPlan
- (void)after:(double)sec {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(sec * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    [self step];
  });
}
- (void)step {
  MainWindowController* c = self.controller;
  if (!c) return;
  while (self.next < self.lines.count) {
    NSString* line = [self.lines[self.next++] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (!line.length || [line hasPrefix:@"#"]) continue;
    NSRange sp = [line rangeOfString:@" "];
    NSString* cmd = sp.location == NSNotFound ? line : [line substringToIndex:sp.location];
    NSString* arg = sp.location == NSNotFound ? @"" : [[line substringFromIndex:sp.location + 1]
                                                         stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    NSArray<NSString*>* args = [arg componentsSeparatedByString:@" "];
    std::printf("VISUAL %s\n", line.UTF8String);
    std::fflush(stdout);
    if ([cmd isEqual:@"wait"]) { [self after:arg.doubleValue]; return; }
    if ([cmd isEqual:@"out"]) {
      self.outDir = arg.stringByExpandingTildeInPath;
      [NSFileManager.defaultManager createDirectoryAtPath:self.outDir withIntermediateDirectories:YES attributes:nil error:nil];
    } else if ([cmd isEqual:@"size"] && args.count >= 2) {
      gSize = NSMakeSize(args[0].doubleValue, args[1].doubleValue);
      [c.window setFrame:NSMakeRect(kOffscreen, kOffscreen, gSize.width, gSize.height) display:YES];
    } else if ([cmd isEqual:@"appearance"]) {
      NSApp.appearance = [arg isEqual:@"dark"]    ? [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]
                         : [arg isEqual:@"light"] ? [NSAppearance appearanceNamed:NSAppearanceNameAqua]
                                                  : nil;
    } else if ([cmd isEqual:@"space"]) {
      NSUInteger i = (NSUInteger)arg.integerValue;
      if (i < c.spaces.count) [c switchToSpace:c.spaces[i]];
    } else if ([cmd isEqual:@"theme"] && args.count >= 3) {
      NSUInteger i = (NSUInteger)args[0].integerValue;
      NSArray* colors = [args subarrayWithRange:NSMakeRange(1, args.count - 2)];
      if (i < c.spaces.count) [c setTheme:colors intensity:args.lastObject.doubleValue forSpace:c.spaces[i]];
    } else if ([cmd isEqual:@"welcome"]) {  // welcome <page>: the first-launch welcome (V56, V57) on that page
      if (!c.welcomeViewForTest) [c showWelcome];
      if (arg.length) [c.welcomeViewForTest showPage:arg];
    } else if ([cmd isEqual:@"grain"] && args.count >= 2) {  // grain <n> <0..1>
      NSUInteger i = (NSUInteger)args[0].integerValue;
      if (i < c.spaces.count) [c setThemeGrain:args[1].doubleValue forSpace:c.spaces[i]];
    } else if ([cmd isEqual:@"newtab"] || [cmd isEqual:@"open"]) {
      [c openInNewTab:arg];
    } else if ([cmd isEqual:@"show"]) {
      ArcItem* t = FindTab(c.currentSpace, arg);
      if (t) [c showItem:t];
      std::printf("VISUAL show %s\n", t ? t.url.UTF8String : "not found");
    } else if ([cmd isEqual:@"split"] && args.count >= 2) {  // split <url> <url> [<url> ...]
      [c openSplitFromText:[args componentsJoinedByString:@"\n"]];
    } else if ([cmd isEqual:@"newspace"]) {
      ArcSpace* s = [c createSpaceNamed:arg.length ? arg : @"Empty"];
      if (s) [c switchToSpace:s];
    } else if ([cmd isEqual:@"space-slide-freeze"] && args.count >= 2) {  // <space> <secs>: the slide held mid-way
      NSUInteger i = (NSUInteger)args[0].integerValue;
      if (i < c.spaces.count) [c switchToSpace:c.spaces[i]];
      NSMutableArray<NSView*>* stack = [NSMutableArray arrayWithObject:c.window.contentView];
      int held = 0;
      while (stack.count) {
        NSView* v = stack.lastObject;
        [stack removeLastObject];
        [stack addObjectsFromArray:v.subviews];
        CALayer* l = v.layer;
        if (![l animationForKey:@"spaceSlide"] && ![l animationForKey:@"transition"]) continue;
        l.speed = 0;
        l.timeOffset = args[1].doubleValue;
        ++held;
      }
      std::printf("VISUAL space-slide-freeze held=%d\n", held);
    } else if ([cmd isEqual:@"theme-picker"]) {  // Arc's theme editor popover (arc-parity 4)
      [c editThemeColor:nil];
    } else if ([cmd isEqual:@"space-icon-picker"]) {  // Arc's Emoji / Icon popover (arc-parity 4)
      [c changeSpaceIcon:nil];
    } else if ([cmd isEqual:@"space-rename"]) {  // the Space title as a field, name selected (arc-parity 4)
      [c renameCurrentSpace:nil];
    } else if ([cmd isEqual:@"space-reorder-hold"] && args.count >= 2) {  // <from> <slot>: an icon held mid-drag
      NSView* bar = [c spaceIconsViewForTest];
      NSButton *dot = nil, *slot = nil;
      for (NSButton* b in bar.subviews) {
        if (b.tag == args[0].integerValue) dot = b;
        if (b.tag == args[1].integerValue) slot = b;
      }
      if (dot && slot) {
        CGFloat x = NSMidX(slot.frame) + 4;
        NSInvocation* begin = [NSInvocation
            invocationWithMethodSignature:[bar methodSignatureForSelector:NSSelectorFromString(@"beginReorderOf:")]];
        begin.selector = NSSelectorFromString(@"beginReorderOf:");
        [begin setArgument:&dot atIndex:2];
        [begin invokeWithTarget:bar];
        NSMethodSignature* sig = [bar methodSignatureForSelector:NSSelectorFromString(@"reorderMovedTo:")];
        NSInvocation* inv = [NSInvocation invocationWithMethodSignature:sig];
        inv.selector = NSSelectorFromString(@"reorderMovedTo:");
        [inv setArgument:&x atIndex:2];
        [inv invokeWithTarget:bar];
      }
      std::printf("VISUAL space-reorder-hold %s\n", dot && slot ? "ok" : "failed");
    } else if ([cmd isEqual:@"tab-out"]) {  // tab-out: Today's first tab dropped outside every window (arc-parity 6)
      ArcItem* t = nil;
      for (ArcItem* it in c.currentSpace.unpinned.children)
        if (!t && it.url.length && !it.isFolder && !it.isSplit) t = it;
      MainWindowController* w = t ? [c tabDragEndedOutside:t atScreenPoint:NSMakePoint(-60000, -60000)] : nil;
      if (w) {
        [w.window setFrame:NSMakeRect(kOffscreen + 5000, kOffscreen, gSize.width, gSize.height) display:YES];
        self.controller = w;
        c = w;
      }
      std::printf("VISUAL tab-out %s\n", w ? "ok" : "failed");
    } else if ([cmd isEqual:@"newwindow"]) {  // a brand-new window (File > New Window); later commands act on it
      MainWindowController* w = [c openNewWindowShowing:nil];
      [w.window setFrame:NSMakeRect(kOffscreen + 5000, kOffscreen, gSize.width, gSize.height) display:YES];
      self.controller = w;
      c = w;
    } else if ([cmd isEqual:@"fav-drag"] && args.count >= 2) {  // fav-drag <tile> <slot>: hold a Favorite mid-drag
      [c favoritesHoldDragForShots:(NSUInteger)[args[0] integerValue] slot:[args[1] integerValue]];
    } else if ([cmd isEqual:@"fav-hover"]) {  // fav-hover <title> (none clears): a Favorite tile's hover look
      [c favoritesGridHoverForTest:arg.length ? FindTab(c.currentSpace, arg) : nil];
    } else if ([cmd isEqual:@"fav-drag-end"]) {
      [c favoritesDragEndForTest:NSDragOperationNone];
    } else if ([cmd isEqual:@"fav-lift"] && args.count >= 2) {  // fav-lift <tile> <name>: the lifted tile on its own
      NSImage* img = [c favoriteLiftedImageForTest:(NSUInteger)[args[0] integerValue]];
      NSBitmapImageRep* rep = nil;
      if (img) {
        rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)img.size.width * 2
                                                      pixelsHigh:(NSInteger)img.size.height * 2 bitsPerSample:8 samplesPerPixel:4
                                                        hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0
                                                    bitsPerPixel:0];
        rep.size = img.size;
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
        [c.window.contentView.effectiveAppearance performAsCurrentDrawingAppearance:^{ [img drawInRect:NSMakeRect(0, 0, img.size.width, img.size.height)]; }];
        [NSGraphicsContext restoreGraphicsState];
      }
      NSString* path = [self.outDir stringByAppendingPathComponent:[args[1] stringByAppendingString:@".png"]];
      BOOL ok = rep && [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
      std::printf("VISUAL fav-lift %s %s\n", [args[1] UTF8String], ok ? "ok" : "failed");
    } else if ([cmd isEqual:@"peek-sidebar"]) {
      if (!c.sidebarHidden) [c toggleSidebar:nil];
      [c beginSidebarPeekForTest];
    } else if ([cmd isEqual:@"loading"]) {
      if (c.shownItem) [c setItem:c.shownItem loadingForTest:![arg isEqual:@"0"]];
    } else if ([cmd isEqual:@"inactive"]) {
      [c sidebarDimmedForTest:![arg isEqual:@"0"]];
    } else if ([cmd isEqual:@"drop-line"]) {  // drop-line <Today index>: Arc's drop line, as mid-drag
      [c showSidebarDropLineForTest:c.currentSpace.unpinned index:arg.integerValue];
    } else if ([cmd isEqual:@"drop-pinned"]) {  // drop-pinned <Pinned index>: the drop line in Pinned
      [c showSidebarDropLineForTest:c.currentSpace.pinned index:arg.integerValue];
    } else if ([cmd isEqual:@"drop-into-folder"]) {  // drop-into-folder <name>: a folder holding Today's first tab, open,
      ArcItem* f = [c createFolderNamed:arg.length ? arg : @"Folder"];  // with the line on its lower half (first child)
      ArcItem* t = c.currentSpace.unpinned.children.firstObject;
      if (t) [c moveItem:t toParent:f index:0];
      if (![c folderExpanded:f]) [c toggleFolder:f];
      [c showSidebarDropLineForTest:f index:0];
    } else if ([cmd isEqual:@"new-space"]) {  // Arc's "Create a Space" panel in the sidebar
      [c newSpace:nil];
    } else if ([cmd isEqual:@"new-space-name"]) {
      [c typeNewSpaceNameForTest:arg];
    } else if ([cmd isEqual:@"new-space-end"]) {
      [c finishNewSpaceForTest:NO];
    } else if ([cmd isEqual:@"drop-line-end"]) {
      [c endSidebarDropForTest];
    } else if ([cmd isEqual:@"hover-today"]) {
      SEL s = NSSelectorFromString(@"setSidebarHoverRow:");
      NSOutlineView* ov = [c valueForKey:@"_outline"];
      NSInteger row = [ov rowForItem:c.currentSpace.unpinned];
      ((void (*)(id, SEL, NSInteger))[c methodForSelector:s])(c, s, row);
    } else if ([cmd isEqual:@"space-title"]) {  // space-title [0|1]: the pointer on the Space's title row, or off it
      [c setSpaceHeaderHoveredForTest:arg.length == 0 || arg.boolValue];
    } else if ([cmd isEqual:@"today-divider"]) {  // today-divider [0|1|clear]: the pointer on the Today line (Clear
                                                   // shown, the New Tab pill plain), or on Clear itself
      BOOL on = arg.length == 0 || [arg isEqual:@"clear"] || arg.boolValue;
      [c todayHeaderStateForTest:on clearHovered:[arg isEqual:@"clear"]];
      if (on) {
        NSOutlineView* ov = [c valueForKey:@"_outline"];
        NSTableRowView* rv = [ov rowViewAtRow:[ov rowForItem:c.currentSpace.unpinned] makeIfNecessary:NO];
        [rv setValue:@NO forKey:@"hovered"];
        rv.needsDisplay = YES;
      }
    } else if ([cmd isEqual:@"peek"]) {
      [c openPeek:arg];
      // macOS moves a window onto a screen when it's first ordered in; put the Peek back over the window (Arc 1.177).
      NSWindowController* pk = [c valueForKey:@"_peek"];
      [pk.window setFrame:c.window.frame display:YES];
    } else if ([cmd isEqual:@"close-peek"]) {
      [c closePeek];
    } else if ([cmd isEqual:@"toast"]) {
      SEL s = NSSelectorFromString(@"showToast:action:selector:");
      ((void (*)(id, SEL, id, id, SEL))[c methodForSelector:s])(c, s, arg, @"Undo", NSSelectorFromString(@"hideToast"));
    } else if ([cmd isEqual:@"find"]) {
      [c findInPage:nil];
      NSTextField* f = [c valueForKey:@"_findField"];
      f.stringValue = arg;
      [c findText:arg forward:YES];
    } else if ([cmd isEqual:@"crash"]) {  // crash <tab>: show the crashed-page view on it (no real crash)
      ArcItem* t = FindTab(c.currentSpace, arg);
      if (t) {
        SEL s = NSSelectorFromString(@"showCrashedViewFor:status:");
        ((void (*)(id, SEL, id, int))[c methodForSelector:s])(c, s, t, 3);
      }
    } else if ([cmd isEqual:@"audible"] || [cmd isEqual:@"muted"]) {  // audible|muted <tab>: the row of a tab with sound
      ArcItem* t = FindTab(c.currentSpace, arg);
      if (t) {
        t.mediaPlaying = YES;
        t.audioMuted = [cmd isEqual:@"muted"];
        [c reloadSidebarItemForTest:t];
      }
    } else if ([cmd isEqual:@"update-ready"]) {
      [NSNotificationCenter.defaultCenter postNotificationName:@"NotArcUpdateReady" object:nil
                                                      userInfo:@{@"version" : arg.length ? arg : @"0.27.0", @"staged" : @"/nonexistent"}];
    } else if ([cmd isEqual:@"meeting"]) {  // a fake "Standup in 5 min" card (memory-only settings)
      SEL s = NSSelectorFromString(@"showMeetingForVisualShots");
      if ([c respondsToSelector:s]) ((void (*)(id, SEL))[c methodForSelector:s])(c, s);
    } else if ([cmd isEqual:@"snap"]) {  // snap <tab>: show it and keep a copy of the page as its picture
      ArcItem* t = FindTab(c.currentSpace, arg);
      if (t) {
        [c showItem:t];
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.5]];
        CGImageRef img = CopyWindowImage(c.window);
        NSView* content = [c valueForKey:@"_content"];
        if (img) {
          CGFloat sc = CGImageGetWidth(img) / c.window.frame.size.width;
          NSRect r = [content convertRect:content.bounds toView:nil];
          CGRect crop = CGRectMake(r.origin.x * sc, (c.window.frame.size.height - NSMaxY(r)) * sc, r.size.width * sc, r.size.height * sc);
          CGImageRef part = CGImageCreateWithImageInRect(img, crop);
          if (part) {
            t.thumbnail = [[NSImage alloc] initWithCGImage:part size:NSMakeSize(r.size.width / 3, r.size.height / 3)];
            CGImageRelease(part);
          }
          CGImageRelease(img);
        }
      }
    } else if ([cmd isEqual:@"fake-download"]) {  // fake-download <name> <received> <total>: a download row, no network
      NSArray* a2 = [arg componentsSeparatedByString:@" "];
      static uint32_t fid = 900000;
      ++fid;
      NSString* path = [NSTemporaryDirectory() stringByAppendingPathComponent:a2.firstObject];
      [DownloadManager.shared begin:fid url:[@"https://example.com/" stringByAppendingString:a2.firstObject] path:path];
      if (a2.count >= 3) {
        int64_t rec = [a2[1] longLongValue], tot = [a2[2] longLongValue];
        [DownloadManager.shared update:fid received:rec total:tot speed:rec / 3 path:path
                                 state:rec >= tot ? DownloadComplete : DownloadInProgress];
      }
    } else if ([cmd isEqual:@"front"]) {  // front <ivar>: order a panel kept hidden in test runs to the front (off screen)
      NSWindow* pw = [c valueForKey:arg];
      if ([pw isKindOfClass:NSWindow.class]) {
        pw.hidesOnDeactivate = NO;
        [pw orderFront:nil];
      }
    } else if ([cmd isEqual:@"capture-card"]) {  // the capture result card for the shown page (test pasteboard)
      c.captureDirectory = NSTemporaryDirectory();
      __weak MainWindowController* wc = c;
      [c capture:@"visible" rect:NSZeroRect done:^(NSData* png) { [wc deliverCapture:png]; }];
    } else if ([cmd isEqual:@"site-search"]) {  // site-search <name> [query]: the Site Search capsule in the bar
      NSArray* a2 = [arg componentsSeparatedByString:@" "];
      NSTextField* field = [c valueForKey:@"_commandField"];
      field.stringValue = a2.firstObject ?: @"";
      [c commandBarHandleSelectorForTest:@selector(insertTab:)];
      if (a2.count > 1) {
        field.stringValue = [[a2 subarrayWithRange:NSMakeRange(1, a2.count - 1)] componentsJoinedByString:@" "];
        SEL r = NSSelectorFromString(@"refreshSuggestions");
        ((void (*)(id, SEL))[c methodForSelector:r])(c, r);
      }
    } else if ([cmd isEqual:@"library"]) {  // library [section]: the Library, on a section if named (downloads, media...)
      if (arg.length) [c showLibrarySection:arg];
      else [c showLibrary:nil];
    } else if ([cmd isEqual:@"library-open"]) {
      [c openLibraryRowForTest:(NSUInteger)arg.integerValue];
    } else if ([cmd isEqual:@"site-controls"]) {
      [c showSiteSettings:nil];
    } else if ([cmd isEqual:@"no-favorites"]) {  // set the profile's Favorites aside (Arc's empty-Favorites box)
      [c.currentSpace.favorites.children removeAllObjects];
      [c updateFavoritesGrid];
    } else if ([cmd isEqual:@"select-rows"]) {  // select-rows <title>,<title>: a Shift-click selection
      NSMutableArray* items = [NSMutableArray array];
      for (NSString* title in [arg componentsSeparatedByString:@","]) {
        ArcItem* t = FindTab(c.currentSpace, title);
        if (t) [items addObject:t];
      }
      [c selectSidebarItems:items];
    } else if ([cmd isEqual:@"hovercard"]) {
      ArcItem* t = FindTab(c.currentSpace, arg);
      if (t) [c showHoverCardForItem:t];
    } else if ([cmd isEqual:@"switcher"]) {
      [c openTabSwitcherHolding:0];  // shown at once (a held Ctrl would wait for the key to be let go)
    } else if ([cmd isEqual:@"close-switcher"]) {
      [c cancelTabSwitcher];
    } else if ([cmd isEqual:@"little"]) {
      [c openLittleWindow:arg];
    } else if ([cmd isEqual:@"settings"]) {  // settings <pane>: the Settings window on that pane (Arc's Cmd+,)
      [SettingsWindowController.shared showWindow:nil];
      if (arg.length) [SettingsWindowController.shared selectPane:arg];
    } else if ([cmd isEqual:@"close-settings"]) {
      [SettingsWindowController.shared.window orderOut:nil];
    } else if ([cmd isEqual:@"place"]) {  // place <window class> <dx> <dy>: put a child/other window next to the main one
      NSArray* a2 = [arg componentsSeparatedByString:@" "];
      for (NSWindow* w in NSApp.windows)
        if (w != c.window && [NSStringFromClass(w.class) isEqual:a2.firstObject] && w.isVisible && a2.count >= 3) {
          NSRect f = c.window.frame;
          [w setFrameOrigin:NSMakePoint(NSMinX(f) + [a2[1] doubleValue], NSMaxY(f) - [a2[2] doubleValue] - w.frame.size.height)];
        }
    } else if ([cmd isEqual:@"blank-window"]) {  // blank-window: File > Blank Window (shoot it with shot-window)
      [c newBlankWindow:nil];
    } else if ([cmd isEqual:@"close-others"]) {  // close-others: close every browser window but the one being shot
      for (NSWindow* w in NSApp.windows.copy)
        if (w != c.window && [w.delegate isKindOfClass:MainWindowController.class]) [w close];
    } else if ([cmd isEqual:@"shot-window"]) {  // shot-window <class> <name>: one non-main window on its own
      NSArray* a2 = [arg componentsSeparatedByString:@" "];
      for (NSWindow* w in NSApp.windows)
        if (w != c.window && [NSStringFromClass(w.class) isEqual:a2.firstObject] && w.isVisible && a2.count >= 2) {
          CGImageRef img = CopyWindowImage(w);
          if (img) {
            WritePNG(img, [self.outDir stringByAppendingPathComponent:[a2[1] stringByAppendingString:@".png"]]);
            std::printf("VISUAL shot-window %s %zux%zu\n", [a2[1] UTF8String], CGImageGetWidth(img), CGImageGetHeight(img));
            CGImageRelease(img);
          }
          break;
        }
    } else if ([cmd isEqual:@"hover"]) {
      ArcItem* t = arg.length ? FindTab(c.currentSpace, arg) : nil;
      [c hoverSidebarItem:t];
    } else if ([cmd isEqual:@"close-hover"]) {  // close-hover <tab>: the row hovered with the pointer on its cross
      ArcItem* t = arg.length ? FindTab(c.currentSpace, arg) : nil;
      if (t) [c tabRowStateForTest:t hovered:YES closeHovered:YES];
    } else if ([cmd isEqual:@"rename"]) {  // rename <tab>: its name edited in place, as after a double-click on it
      ArcItem* t = FindTab(c.currentSpace, arg);
      if (t) [c clickSidebarItemForTest:t atCellPoint:NSMakePoint(80, 20) clicks:2];
    } else if ([cmd isEqual:@"nav-hover"]) {  // nav-hover <toggle|back|forward|reload>: its hover square
      for (NSString* k in @[ @"toggle", @"back", @"forward", @"reload" ]) [c navButtonStateForTest:k hovered:[k isEqual:arg]];
    } else if ([cmd isEqual:@"row-press"]) {  // row-press <tab>: the row held down (Arc: already the selected look)
      ArcItem* t = arg.length ? FindTab(c.currentSpace, arg) : nil;
      if (t) [c pressSidebarItem:t down:YES];
      [c.window.contentView setNeedsDisplay:YES];
    } else if ([cmd isEqual:@"nav-press"]) {  // nav-press <toggleSidebar:|reloadPage:|...>: that top button held down
      [c navButtonHoldForTest:arg];
    } else if ([cmd isEqual:@"pill-hover"]) {  // show the address pill's hover row (V69)
      [c setPillHoveredForTest:arg.length == 0 || arg.boolValue];
    } else if ([cmd isEqual:@"fake-extension"] && args.count >= 2) {  // fake-extension <name> <#hex>: a lettered icon
      NSString* dir = [c valueForKey:@"extensionsDirectory"];
      NSString* name = args[0];
      NSUInteger h = name.hash;
      NSMutableString* ident = [NSMutableString string];
      for (int i = 0; i < 32; ++i) [ident appendFormat:@"%c", 'a' + (int)((h >> ((i % 16) * 4)) & 15)];
      NSString* root = [dir stringByAppendingPathComponent:ident];
      [NSFileManager.defaultManager createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];
      NSString* manifest = [NSString stringWithFormat:@"{\"manifest_version\":3,\"name\":\"%@\",\"version\":\"1.0\","
                                                      @"\"icons\":{\"32\":\"icon.png\"},\"action\":{\"default_popup\":\"p.html\"}}", name];
      [manifest writeToFile:[root stringByAppendingPathComponent:@"manifest.json"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
      unsigned rgb = 0;
      [[NSScanner scannerWithString:[args[1] stringByReplacingOccurrencesOfString:@"#" withString:@""]] scanHexInt:&rgb];
      NSImage* img = [NSImage imageWithSize:NSMakeSize(32, 32) flipped:NO drawingHandler:^BOOL(NSRect r) {
        [[NSColor colorWithSRGBRed:((rgb >> 16) & 255) / 255.0 green:((rgb >> 8) & 255) / 255.0 blue:(rgb & 255) / 255.0 alpha:1] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 2, 2) xRadius:7 yRadius:7] fill];
        NSString* letter = [name substringToIndex:1];
        NSDictionary* at = @{NSFontAttributeName : [NSFont systemFontOfSize:18 weight:NSFontWeightBold], NSForegroundColorAttributeName : NSColor.whiteColor};
        NSSize ls = [letter sizeWithAttributes:at];
        [letter drawAtPoint:NSMakePoint((32 - ls.width) / 2, (32 - ls.height) / 2) withAttributes:at];
        return YES;
      }];
      NSBitmapImageRep* rep = [[NSBitmapImageRep alloc] initWithData:img.TIFFRepresentation];
      [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[root stringByAppendingPathComponent:@"icon.png"] atomically:YES];
      [c rebuildPillExtensions];
    } else if ([cmd isEqual:@"shot-popover"]) {  // shot-popover <name>: the site control center's content on its own
      // An offscreen window's popover gets placed on a real screen (where it's kept invisible), so draw its content
      // view instead, over the popover's own dark or light material colour.
      NSPopover* p = [c valueForKey:args.count >= 2 ? args[1] : @"_sitePopover"];  // shot-popover <name> [ivar]
      NSView* v = p.contentViewController.view;
      if (v) {
        // Popover text is drawn vibrant, which a plain cache of the popover doesn't keep: move the content into a
        // borderless window that's never ordered in, with the popover's appearance and a solid popover colour.
        NSAppearance* ap = p.appearance ?: c.window.effectiveAppearance;
        BOOL dark = [ap bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] == NSAppearanceNameDarkAqua;
        [p close];
        NSRect b = v.bounds;
        NSWindow* tmp = [[NSWindow alloc] initWithContentRect:b styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
        tmp.appearance = ap;
        tmp.backgroundColor = dark ? [NSColor colorWithSRGBRed:0.17 green:0.17 blue:0.19 alpha:1] : [NSColor colorWithWhite:0.97 alpha:1];
        [v removeFromSuperview];
        tmp.contentView = v;
        [v layoutSubtreeIfNeeded];
        [v displayIfNeeded];
        NSView* frameView = tmp.contentView.superview ?: v;
        NSBitmapImageRep* rep = [frameView bitmapImageRepForCachingDisplayInRect:frameView.bounds];
        [frameView cacheDisplayInRect:frameView.bounds toBitmapImageRep:rep];
        NSString* name = args.count >= 2 ? args[0] : arg;
        NSString* path = [self.outDir stringByAppendingPathComponent:[name stringByAppendingString:@".png"]];
        BOOL ok = [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
        std::printf("VISUAL shot-popover %s %s %.0fx%.0f\n", arg.UTF8String, ok ? "ok" : "failed", b.size.width, b.size.height);
      } else {
        std::printf("VISUAL shot-popover none\n");
      }
    } else if ([cmd isEqual:@"shot-menu"]) {  // shot-menu <name>: the Space menu and its Set Profile submenu (arc-parity 4)
      NSMenu* menu = [c performSelector:@selector(spaceMenu)];
      NSMenu* sub = [c profileMenuItem].submenu;
      NSString* outDir = self.outDir;
      void (^capture)(NSMenu*, NSString*) = ^(NSMenu* m, NSString* file) {
        NSTimer* t = [NSTimer timerWithTimeInterval:0.6 repeats:NO block:^(NSTimer*) {
          NSWindow* best = nil;
          for (NSWindow* win in NSApp.windows)
            if (win.visible && [NSStringFromClass(win.class) containsString:@"Menu"] &&
                NSWidth(win.frame) * NSHeight(win.frame) > NSWidth(best.frame) * NSHeight(best.frame))
              best = win;
          NSView* v = best.contentView.superview ?: best.contentView;
          BOOL ok = NO;
          if (v) {
            NSBitmapImageRep* rep = [v bitmapImageRepForCachingDisplayInRect:v.bounds];
            [v cacheDisplayInRect:v.bounds toBitmapImageRep:rep];
            ok = [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
                writeToFile:[outDir stringByAppendingPathComponent:[file stringByAppendingString:@".png"]]
                 atomically:YES];
          }
          std::printf("VISUAL shot-menu %s %s %s\n", file.UTF8String, ok ? "ok" : "failed",
                      best ? NSStringFromClass(best.class).UTF8String : "none");
          [m cancelTrackingWithoutAnimation];
        }];
        [NSRunLoop.currentRunLoop addTimer:t forMode:NSRunLoopCommonModes];
        NSView* host = c.window.contentView;
        [m popUpMenuPositioningItem:nil atLocation:NSMakePoint(40, NSMaxY(host.bounds) - 160) inView:host];
      };
      capture(menu, arg);
      capture(sub, [arg stringByAppendingString:@"-submenu"]);
    } else if ([cmd isEqual:@"js"]) {  // run a script in the shown tab
      if (c.shownItem) [c runJS:arg inItem:c.shownItem];
    } else if ([cmd isEqual:@"status"]) {  // status <url>: the status bubble, as pointing at a link to <url> shows it
      [c browser:c.shownBrowserIdForTest statusText:arg ?: @""];
    } else if ([cmd isEqual:@"dblclick-space"]) {  // double-click empty sidebar space under the rows (Arc: nothing)
      NSPoint p = [c emptySidebarSpacePointForTest];
      NSView* hit = [c.window.contentView.superview hitTest:p];
      for (NSInteger n = 1; n <= 2 && hit; ++n) {
        NSEvent* (^ev)(NSEventType) = ^NSEvent*(NSEventType t) {
          return [NSEvent mouseEventWithType:t location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                windowNumber:c.window.windowNumber context:nil eventNumber:0 clickCount:n
                                    pressure:t == NSEventTypeLeftMouseDown ? 1 : 0];
        };
        [NSApp postEvent:ev(NSEventTypeLeftMouseUp) atStart:NO];
        [hit mouseDown:ev(NSEventTypeLeftMouseDown)];
        while ([NSApp nextEventMatchingMask:NSEventMaskLeftMouseUp untilDate:nil inMode:NSDefaultRunLoopMode dequeue:YES]) {
        }
      }
      SEL relayout = NSSelectorFromString(@"refreshSuggestions");  // as cmdbar: lay the panel out once it's up
      if ([c respondsToSelector:relayout]) ((void (*)(id, SEL))[c methodForSelector:relayout])(c, relayout);
    } else if ([cmd isEqual:@"poll-media"]) {
      [c pollMediaNow];
    } else if ([cmd isEqual:@"load"]) {
      [c openTabsForSelfTest:(NSUInteger)arg.integerValue];
    } else if ([cmd isEqual:@"space-header-hover"]) {  // space-header-hover 1|0: Arc's hover look on the Space title
      [c setSpaceHeaderHoveredForTest:arg.boolValue];
    } else if ([cmd isEqual:@"do"]) {
      SEL s = NSSelectorFromString(arg);
      if ([c respondsToSelector:s]) [NSApp sendAction:s to:c from:nil];
      else std::printf("VISUAL no action %s\n", arg.UTF8String);
    } else if ([cmd isEqual:@"sidebar-width"]) {  // sidebar-width <pt>: as if the sidebar's edge were dragged there
      [c setSidebarWidth:arg.doubleValue];
      std::printf("VISUAL sidebar-width %.0f\n", c.sidebarWidth);
    } else if ([cmd isEqual:@"setting"] && args.count >= 2) {
      SettingSetBool(args[0], args[1].boolValue);
    } else if ([cmd isEqual:@"cmdbar"] || [cmd isEqual:@"cmdbar-current"]) {
      [c showCommandBarForNewTab:[cmd isEqual:@"cmdbar"]];
      // The first time a panel is ordered in, macOS moves it onto a screen; lay it out again, now that it's up.
      SEL relayout = NSSelectorFromString(@"refreshSuggestions");
      if ([c respondsToSelector:relayout]) ((void (*)(id, SEL))[c methodForSelector:relayout])(c, relayout);
      if ([cmd isEqual:@"cmdbar"] && arg.length) {
        NSTextField* f = [c valueForKey:@"_commandField"];
        f.stringValue = arg;
        f.currentEditor.selectedRange = NSMakeRange(arg.length, 0);  // the caret after what's typed, as typing leaves it
        [(id<NSTextFieldDelegate>)c controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification
                                                                                       object:f]];
      }
    } else if ([cmd isEqual:@"kv"]) {  // print a value, e.g. kv _sidebarScroll.contentView.frame
      id val = nil;
      @try {
        val = [c valueForKeyPath:arg];
      } @catch (NSException* e) {
        val = e.reason;
      }
      std::printf("VISUAL kv %s = %s\n", arg.UTF8String, [val description].UTF8String ?: "nil");
    } else if ([cmd isEqual:@"windows"]) {  // list every window (debugging renders)
      for (NSWindow* w in NSApp.windows)
        std::printf("VISUAL window %s visible=%d alpha=%.2f frame=%s child=%d\n", NSStringFromClass(w.class).UTF8String, w.isVisible,
                    w.alphaValue, NSStringFromRect(w.frame).UTF8String, w.parentWindow != nil);
    } else if ([cmd isEqual:@"close-cmdbar"]) {
      [c hideCommandBar];
    } else if ([cmd isEqual:@"float-hover"]) {  // V76: the floating video's hover controls
      [c setFloatingControlsHoveredForTest:arg.boolValue];
    } else if ([cmd isEqual:@"float-press"]) {  // back, playpause, minimize, close
      [c pressFloatingControl:arg];
    } else if ([cmd isEqual:@"mini-hover"]) {  // V79: the mini player's hover row
      [c setMediaCardHoveredForTest:arg.boolValue];
    } else if ([cmd isEqual:@"mini-press"]) {  // reopen, close
      [c pressMiniPlayerControl:arg];
    } else if ([cmd isEqual:@"shot"]) {
      ShootWindow(c, [self.outDir stringByAppendingPathComponent:[arg stringByAppendingString:@".png"]]);
    } else if ([cmd isEqual:@"split-preview"]) {  // split-preview: Today's first tab held over the page's right half
      ArcItem* t = nil;
      for (ArcItem* it in c.currentSpace.unpinned.children)
        if (!t && it != [c shownItem] && !it.isFolder && !it.isSplit && it.url.length) t = it;
      NSView<NSDraggingDestination>* card = (NSView<NSDraggingDestination>*)[c pageDropViewForTest];
      NSRect full = [card convertRect:card.bounds toView:nil];
      if (t) [card draggingEntered:VisualDragOf(t, c.window, NSMakePoint(NSMaxX(full) - 80, NSMidY(full)))];
    } else if ([cmd isEqual:@"split-preview-end"]) {
      [c pageDragLeftForTest];
    } else if ([cmd isEqual:@"fav-into"]) {  // fav-into: Today's first tab held over the Favorites grid's right end
      ArcItem* t = c.currentSpace.unpinned.children.firstObject;
      NSView<NSDraggingDestination>* grid = (NSView<NSDraggingDestination>*)[c favoritesGridView];
      if (t) [grid draggingEntered:VisualDragOf(t, c.window, [grid convertPoint:NSMakePoint(NSWidth(grid.bounds) - 10, 20) toView:nil])];
    } else if ([cmd isEqual:@"fav-into-end"]) {
      [(NSView<NSDraggingDestination>*)[c favoritesGridView] draggingExited:nil];
    } else if ([cmd isEqual:@"lifted-stack"]) {  // lifted-stack <name>: the first two Today rows' drag image (Arc's stack)
      NSOutlineView* ov = [c valueForKey:@"_outline"];
      ArcItem* first = c.currentSpace.unpinned.children.firstObject;
      NSImage* img = first ? [c liftedDragImageForTestRow:[ov rowForItem:first] badge:2] : nil;
      CGImageRef cg = [img CGImageForProposedRect:NULL context:nil hints:nil];
      NSData* png = cg ? [[[NSBitmapImageRep alloc] initWithCGImage:cg] representationUsingType:NSBitmapImageFileTypePNG
                                                                                        properties:@{}]
                       : nil;
      NSString* path = [self.outDir stringByAppendingPathComponent:[arg stringByAppendingString:@".png"]];
      std::printf("VISUAL lifted-stack %s %s\n", arg.UTF8String, [png writeToFile:path atomically:YES] ? "ok" : "failed");
    } else if ([cmd isEqual:@"sidebar"]) {
      NSString* p = [self.outDir stringByAppendingPathComponent:[arg stringByAppendingString:@".png"]];
      std::printf("VISUAL sidebar %s %s\n", arg.UTF8String, [c writeSidebarSnapshot:p] ? "ok" : "failed");
    } else if ([cmd isEqual:@"quit"]) {
      std::printf("VISUAL done\n");
      std::fflush(stdout);
      [c closeAllBrowsers];
      return;
    } else {
      std::printf("VISUAL unknown command %s\n", cmd.UTF8String);
    }
    std::fflush(stdout);
  }
  std::printf("VISUAL done\n");
  std::fflush(stdout);
  [c closeAllBrowsers];
}
@end

static VisualPlan* gPlan;

void VisualShotsRun(MainWindowController* controller, NSString* planPath) {
  NSString* text = [NSString stringWithContentsOfFile:planPath encoding:NSUTF8StringEncoding error:nil];
  if (!text) {
    std::printf("VISUAL no plan at %s\n", planPath.UTF8String);
    std::fflush(stdout);
    [controller closeAllBrowsers];
    return;
  }
  gPlan = [VisualPlan new];
  gPlan.controller = controller;
  gPlan.lines = [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
  gPlan.outDir = planPath.stringByDeletingLastPathComponent;
  [gPlan step];
}
