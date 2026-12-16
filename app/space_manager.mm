#import "app/space_manager.h"

#import <QuartzCore/QuartzCore.h>

#import "app/arc_import.h"
#import "app/main_window.h"

static NSPasteboardType const kManagerRowType = @"io.github.donnadieu.notarc.space-manager-row";
static const CGFloat kColumnWidth = 240, kColumnGap = 14, kHeaderHeight = 44;

@class SpaceManagerColumn;

static BOOL Holds(ArcItem* root, ArcItem* target) {
  for (ArcItem* c in root.children)
    if (c == target || Holds(c, target)) return YES;
  return NO;
}

@interface SpaceManagerView ()
@property(nonatomic, weak) MainWindowController* owner;
@property(nonatomic, strong) ArcItem* dragged;  // the row being dragged between columns
- (void)columnHandle:(SpaceManagerColumn*)column draggedTo:(CGFloat)x done:(BOOL)done;
@end

// One row of a column: a part's header ("Pinned", "Today") or one of its items.
@interface SpaceManagerRow : NSObject
@property(nonatomic, strong) ArcItem* item;  // nil for a header
@property(nonatomic) BOOL pinned;
@property(nonatomic, copy) NSString* header;
@end
@implementation SpaceManagerRow
@end

// The handle at the left of a Space's header (Arc: SpaceManagementDrggerView, "Drag to Reorder Space").
@interface SpaceManagerHandle : NSImageView
@property(nonatomic, weak) SpaceManagerColumn* column;
@end

@interface SpaceManagerColumn : NSView <NSTableViewDataSource, NSTableViewDelegate>
@property(nonatomic) BOOL lifted;  // its handle is being dragged
@property(nonatomic, strong) ArcSpace* space;
@property(nonatomic, weak) SpaceManagerView* manager;
@property(nonatomic, strong) NSTableView* table;
@property(nonatomic, strong) NSArray<SpaceManagerRow*>* rows;
@property(nonatomic) NSUInteger index;
- (instancetype)initWithSpace:(ArcSpace*)space manager:(SpaceManagerView*)manager;
@end

@implementation SpaceManagerHandle {
  CGFloat _startX;
}
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:NSCursor.openHandCursor]; }
- (void)mouseDown:(NSEvent*)e {
  _startX = [self.superview.superview convertPoint:e.locationInWindow fromView:nil].x;
  [NSCursor.closedHandCursor push];
}
- (void)mouseDragged:(NSEvent*)e {
  CGFloat x = [self.column.superview convertPoint:e.locationInWindow fromView:nil].x;
  [self.column.manager columnHandle:self.column draggedTo:x done:NO];
}
- (void)mouseUp:(NSEvent*)e {
  [NSCursor pop];
  CGFloat x = [self.column.superview convertPoint:e.locationInWindow fromView:nil].x;
  [self.column.manager columnHandle:self.column draggedTo:x done:YES];
}
@end

@implementation SpaceManagerColumn

- (instancetype)initWithSpace:(ArcSpace*)space manager:(SpaceManagerView*)manager {
  if (!(self = [super initWithFrame:NSMakeRect(0, 0, kColumnWidth, 400)])) return nil;
  _space = space;
  _manager = manager;

  SpaceManagerHandle* handle = [SpaceManagerHandle new];
  handle.image = [NSImage imageWithSystemSymbolName:@"line.3.horizontal" accessibilityDescription:@"Drag to Reorder Space"];
  handle.toolTip = @"Drag to Reorder Space";
  handle.contentTintColor = NSColor.tertiaryLabelColor;
  handle.column = self;
  handle.autoresizingMask = NSViewMinYMargin;
  [self addSubview:handle];

  NSString* name = space.title.length ? space.title : @"Space";
  NSString* label = space.iconEmoji.length ? [NSString stringWithFormat:@"%@  %@", space.iconEmoji, name] : name;
  NSButton* title = [NSButton buttonWithTitle:label target:self action:@selector(choose:)];
  title.bordered = NO;
  title.alignment = NSTextAlignmentLeft;
  title.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
  title.toolTip = [NSString stringWithFormat:@"Go to %@", name];
  title.autoresizingMask = NSViewMinYMargin | NSViewWidthSizable;
  title.lineBreakMode = NSLineBreakByTruncatingTail;
  [self addSubview:title];
  handle.frame = NSMakeRect(10, 400 - kHeaderHeight + 12, 20, 20);
  title.frame = NSMakeRect(34, 400 - kHeaderHeight + 10, kColumnWidth - 44, 24);

  NSScrollView* sv = [[NSScrollView alloc] initWithFrame:NSMakeRect(4, 6, kColumnWidth - 8, 400 - kHeaderHeight - 8)];
  sv.drawsBackground = NO;
  sv.hasVerticalScroller = YES;
  sv.autohidesScrollers = YES;
  sv.autoresizingMask = NSViewHeightSizable | NSViewWidthSizable;
  _table = [[NSTableView alloc] initWithFrame:sv.bounds];
  _table.headerView = nil;
  _table.backgroundColor = NSColor.clearColor;
  _table.rowHeight = 28;
  _table.style = NSTableViewStylePlain;
  _table.gridStyleMask = NSTableViewGridNone;
  _table.intercellSpacing = NSMakeSize(0, 2);
  NSTableColumn* col = [[NSTableColumn alloc] initWithIdentifier:@"item"];
  col.width = kColumnWidth - 30;
  [_table addTableColumn:col];
  _table.dataSource = self;
  _table.delegate = self;
  [_table registerForDraggedTypes:@[ kManagerRowType ]];
  [_table setDraggingSourceOperationMask:NSDragOperationMove forLocal:YES];
  sv.documentView = _table;
  [self addSubview:sv];
  [self reload];
  return self;
}

// Drawn (not a layer colour) so it follows the window's light or dark look.
- (void)drawRect:(NSRect)dirty {
  NSBezierPath* p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 1, 1) xRadius:12 yRadius:12];
  [NSColor.controlBackgroundColor setFill];
  [p fill];
  [(self.lifted ? NSColor.controlAccentColor : NSColor.separatorColor) setStroke];
  p.lineWidth = self.lifted ? 2 : 1;
  [p stroke];
}
- (void)setLifted:(BOOL)lifted {
  _lifted = lifted;
  self.needsDisplay = YES;
}

- (void)reload {
  NSMutableArray* rows = [NSMutableArray array];
  for (int part = 0; part < 2; ++part) {
    BOOL pinned = part == 0;
    SpaceManagerRow* h = [SpaceManagerRow new];
    h.header = pinned ? @"Pinned" : @"Today";
    h.pinned = pinned;
    [rows addObject:h];
    for (ArcItem* item in (pinned ? _space.pinned : _space.unpinned).children) {
      SpaceManagerRow* r = [SpaceManagerRow new];
      r.item = item;
      r.pinned = pinned;
      [rows addObject:r];
    }
  }
  _rows = rows;
  [_table reloadData];
}

- (IBAction)choose:(id)sender { [_manager chooseColumn:_index]; }

- (NSInteger)numberOfRowsInTableView:(NSTableView*)t { return _rows.count; }
- (BOOL)tableView:(NSTableView*)t shouldSelectRow:(NSInteger)row { return NO; }

- (NSView*)tableView:(NSTableView*)t viewForTableColumn:(NSTableColumn*)c row:(NSInteger)row {
  SpaceManagerRow* r = _rows[row];
  NSTableCellView* cell = [NSTableCellView new];
  if (r.header) {
    NSTextField* f = [NSTextField labelWithString:r.header.uppercaseString];
    f.font = [NSFont systemFontOfSize:10 weight:NSFontWeightSemibold];
    f.textColor = NSColor.secondaryLabelColor;
    f.frame = NSMakeRect(6, 6, kColumnWidth - 40, 14);
    [cell addSubview:f];
    return cell;
  }
  ArcItem* item = r.item;
  NSImageView* icon = [NSImageView new];
  if (item.isFolder) {
    icon.image = [NSImage imageWithSystemSymbolName:@"folder" accessibilityDescription:nil];
    icon.contentTintColor = NSColor.secondaryLabelColor;
  } else {
    icon.image = [_manager.owner iconImageForItem:item];
  }
  icon.frame = NSMakeRect(6, 6, 16, 16);
  [cell addSubview:icon];
  NSString* text = item.isFolder ? [NSString stringWithFormat:@"%@  (%lu)", item.displayTitle,
                                                              (unsigned long)item.children.count]
                                 : item.displayTitle;
  NSTextField* f = [NSTextField labelWithString:text ?: @""];
  f.font = [NSFont systemFontOfSize:12.5];
  f.lineBreakMode = NSLineBreakByTruncatingTail;
  f.frame = NSMakeRect(28, 5, kColumnWidth - 64, 17);
  [cell addSubview:f];
  return cell;
}

// Dragging a tab or folder: within this Space or into another.
- (id<NSPasteboardWriting>)tableView:(NSTableView*)t pasteboardWriterForRow:(NSInteger)row {
  SpaceManagerRow* r = _rows[row];
  if (!r.item) return nil;
  _manager.dragged = r.item;
  NSPasteboardItem* p = [NSPasteboardItem new];
  [p setString:r.item.itemID ?: @"" forType:kManagerRowType];
  return p;
}
- (NSDragOperation)tableView:(NSTableView*)t validateDrop:(id<NSDraggingInfo>)info proposedRow:(NSInteger)row
       proposedDropOperation:(NSTableViewDropOperation)op {
  if (!_manager.dragged || row == 0) return NSDragOperationNone;
  if (op == NSTableViewDropOn) [t setDropRow:row dropOperation:NSTableViewDropAbove];
  return NSDragOperationMove;
}
- (BOOL)tableView:(NSTableView*)t acceptDrop:(id<NSDraggingInfo>)info row:(NSInteger)row
    dropOperation:(NSTableViewDropOperation)op {
  ArcItem* item = _manager.dragged;
  _manager.dragged = nil;
  if (!item || row <= 0) return NO;
  // Which part the drop lands in, and where in it: rows above `row` after the part's header.
  NSInteger todayHeader = 0;
  for (NSInteger i = 1; i < (NSInteger)_rows.count; ++i)
    if (_rows[i].header) todayHeader = i;
  BOOL pinned = row <= todayHeader;
  NSInteger index = pinned ? row - 1 : row - todayHeader - 1;
  return [_manager dropItem:item onColumn:_index pinned:pinned index:index];
}
- (void)tableView:(NSTableView*)t draggingSession:(NSDraggingSession*)s endedAtPoint:(NSPoint)p
           operation:(NSDragOperation)op {
  _manager.dragged = nil;
}
@end

@implementation SpaceManagerView {
  NSScrollView* _scroll;
  NSView* _strip;
  NSMutableArray<SpaceManagerColumn*>* _columns;
  NSView* _addColumn;
  NSInteger _dropAt;
}

- (instancetype)initWithWindow:(MainWindowController*)window {
  if (!(self = [super initWithFrame:window.window.contentView.bounds])) return nil;
  _owner = window;

  NSTextField* head = [NSTextField labelWithString:@"Spaces"];
  head.font = [NSFont systemFontOfSize:20 weight:NSFontWeightBold];
  head.autoresizingMask = NSViewMinYMargin;
  [self addSubview:head];
  NSTextField* hint = [NSTextField labelWithString:@"Rearrange your Spaces, folders and tabs. Drag a tab into another Space to move it."];
  hint.textColor = NSColor.secondaryLabelColor;
  hint.autoresizingMask = NSViewMinYMargin;
  [self addSubview:hint];
  NSButton* done = [NSButton buttonWithTitle:@"Done" target:self action:@selector(done:)];
  done.keyEquivalent = @"\r";
  done.autoresizingMask = NSViewMinYMargin | NSViewMinXMargin;
  [self addSubview:done];
  NSRect b = self.bounds;
  head.frame = NSMakeRect(28, NSHeight(b) - 58, 300, 28);
  hint.frame = NSMakeRect(28, NSHeight(b) - 82, 700, 18);
  done.frame = NSMakeRect(NSWidth(b) - 108, NSHeight(b) - 56, 80, 30);

  _scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 20, NSWidth(b), NSHeight(b) - 116)];
  _scroll.drawsBackground = NO;
  _scroll.hasHorizontalScroller = YES;
  _scroll.autohidesScrollers = YES;
  _scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  _strip = [[NSView alloc] initWithFrame:_scroll.bounds];
  _scroll.documentView = _strip;
  [self addSubview:_scroll];
  _dropAt = -1;
  [self reload];
  return self;
}

- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)isFlipped { return NO; }
// Covers the whole window, sidebar too, as Arc's does.
- (void)drawRect:(NSRect)dirty {
  [NSColor.windowBackgroundColor setFill];
  NSRectFill(dirty);
}
// Clicks and scrolls stay in the manager; the page under it doesn't get them.
- (void)mouseDown:(NSEvent*)e {}
- (void)cancelOperation:(id)sender { [self dismiss]; }
- (void)keyDown:(NSEvent*)e {
  if (e.keyCode == 53) [self dismiss];
  else [super keyDown:e];
}
- (IBAction)done:(id)sender { [self dismiss]; }

- (void)dismiss {
  MainWindowController* w = _owner;
  [self removeFromSuperview];
  [w.window makeFirstResponder:w.window.contentView];
}

- (void)setFrameSize:(NSSize)size {
  [super setFrameSize:size];
  [self layoutColumns];
}

- (void)reload {
  for (NSView* v in _columns) [v removeFromSuperview];
  [_addColumn removeFromSuperview];
  _columns = [NSMutableArray array];
  NSUInteger i = 0;
  for (ArcSpace* s in _owner.spaces) {
    SpaceManagerColumn* c = [[SpaceManagerColumn alloc] initWithSpace:s manager:self];
    c.index = i++;
    [_columns addObject:c];
    [_strip addSubview:c];
  }
  NSButton* add = [NSButton buttonWithTitle:@"New Space" target:self action:@selector(addSpace:)];
  add.image = [NSImage imageWithSystemSymbolName:@"plus" accessibilityDescription:nil];
  add.imagePosition = NSImageAbove;
  add.bezelStyle = NSBezelStyleSmallSquare;
  add.contentTintColor = NSColor.secondaryLabelColor;
  _addColumn = add;
  [_strip addSubview:add];
  [self layoutColumns];
}

- (void)layoutColumns {
  CGFloat h = MAX(200, NSHeight(_scroll.bounds) - 36);
  CGFloat x = 28;
  for (NSUInteger i = 0; i < _columns.count; ++i) {
    if ((NSInteger)i == _dropAt) x += 6;  // a little room where a dragged Space would land
    _columns[i].frame = NSMakeRect(x, 10, kColumnWidth, h);
    x += kColumnWidth + kColumnGap;
  }
  _addColumn.frame = NSMakeRect(x, 10 + h - 120, 120, 120);
  x += 120 + 28;
  _strip.frame = NSMakeRect(0, 0, MAX(x, NSWidth(_scroll.bounds)), NSHeight(_scroll.bounds) - 2);
}

- (IBAction)addSpace:(id)sender {
  [self dismiss];
  [_owner newSpace:sender];
}

- (NSUInteger)columnCount { return _columns.count; }
- (NSArray<NSString*>*)columnTitles {
  NSMutableArray* out = [NSMutableArray array];
  for (SpaceManagerColumn* c in _columns) [out addObject:c.space.title ?: @""];
  return out;
}
- (NSArray<ArcItem*>*)rowsOfColumn:(NSUInteger)column pinned:(BOOL)pinned {
  if (column >= _columns.count) return @[];
  ArcSpace* s = _columns[column].space;
  return [(pinned ? s.pinned : s.unpinned).children copy] ?: @[];
}

- (void)columnHandle:(SpaceManagerColumn*)column draggedTo:(CGFloat)x done:(BOOL)done {
  NSInteger to = (NSInteger)floor((x - 28 + kColumnGap / 2) / (kColumnWidth + kColumnGap));
  to = MAX(0, MIN((NSInteger)_columns.count - 1, to));
  column.lifted = !done;
  if (!done) return;
  [self moveColumn:column.index to:(NSUInteger)to];
}

- (void)moveColumn:(NSUInteger)from to:(NSUInteger)to {
  if (from >= _columns.count || to >= _columns.count || from == to) return;
  [_owner moveSpace:_columns[from].space by:(NSInteger)to - (NSInteger)from];
  [self reload];
}

- (BOOL)dropItem:(ArcItem*)item onColumn:(NSUInteger)column pinned:(BOOL)pinned index:(NSInteger)index {
  if (column >= _columns.count) return NO;
  ArcSpace* from = nil;
  for (ArcSpace* s in _owner.spaces)
    if (!from && (Holds(s.pinned, item) || Holds(s.unpinned, item))) from = s;
  if (!from) return NO;
  BOOL ok = [_owner moveItem:item fromSpace:from toSpace:_columns[column].space pinned:pinned index:index];
  if (ok) [self reload];
  return ok;
}

- (void)chooseColumn:(NSUInteger)column {
  if (column >= _columns.count) return;
  ArcSpace* s = _columns[column].space;
  [self dismiss];
  [_owner switchToSpace:s];
}
@end
