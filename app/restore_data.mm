#import "app/restore_data.h"

#import "app/arc_alert.h"
#import "app/arc_import.h"
#import "app/sidebar_store.h"

static const NSUInteger kKeepCopies = 20;

static NSString* Stem(NSString* storePath) { return storePath.lastPathComponent.stringByDeletingPathExtension; }
static NSString* PendingPath(NSString* storePath) {
  return [storePath.stringByDeletingLastPathComponent
      stringByAppendingPathComponent:[Stem(storePath) stringByAppendingString:@".restore.json"]];
}

static NSDateFormatter* StampFormatter(void) {
  static NSDateFormatter* f;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.dateFormat = @"yyyy-MM-dd-HH-mm-ss-SSS";  // Arc's own: StorableSidebar.2026-12-15-09-05-36-567.json
  });
  return f;
}

// Copies next to the store, oldest name first: <stem>.<stamp>.json (not the pending one).
static NSArray<NSString*>* CopyPaths(NSString* storePath) {
  NSString* dir = storePath.stringByDeletingLastPathComponent;
  NSString* prefix = [Stem(storePath) stringByAppendingString:@"."];
  NSMutableArray* out = [NSMutableArray array];
  for (NSString* name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]) {
    if (![name hasPrefix:prefix] || ![name hasSuffix:@".json"] || name.length <= prefix.length + 5) continue;  // the store itself
    NSString* stamp = [name substringWithRange:NSMakeRange(prefix.length, name.length - prefix.length - 5)];
    if ([StampFormatter() dateFromString:stamp]) [out addObject:[dir stringByAppendingPathComponent:name]];
  }
  return [out sortedArrayUsingSelector:@selector(compare:)];
}

static NSDate* CopyDate(NSString* path, NSString* storePath) {
  NSString* name = path.lastPathComponent;
  NSUInteger start = Stem(storePath).length + 1;
  if (name.length <= start + 5) return nil;
  return [StampFormatter() dateFromString:[name substringWithRange:NSMakeRange(start, name.length - start - 5)]];
}

static NSString* CopyStore(NSString* storePath) {
  NSFileManager* fm = NSFileManager.defaultManager;
  if (![fm fileExistsAtPath:storePath]) return nil;
  NSDate* now = [NSDate date];
  NSString* path = nil;
  for (int i = 0; i < 50; ++i) {  // two copies in the same millisecond get the next one
    NSString* name = [NSString stringWithFormat:@"%@.%@.json", Stem(storePath),
                                                [StampFormatter() stringFromDate:[now dateByAddingTimeInterval:i * 0.001]]];
    path = [storePath.stringByDeletingLastPathComponent stringByAppendingPathComponent:name];
    if (![fm fileExistsAtPath:path]) break;
  }
  if (![fm copyItemAtPath:storePath toPath:path error:nil]) return nil;
  NSArray* all = CopyPaths(storePath);
  for (NSUInteger i = 0; i + kKeepCopies < all.count; ++i) [fm removeItemAtPath:all[i] error:nil];
  return path;
}

NSString* SidebarBackupTake(NSString* storePath, NSTimeInterval minAge) {
  NSDate* newest = CopyDate(CopyPaths(storePath).lastObject, storePath);
  if (minAge > 0 && newest && -newest.timeIntervalSinceNow < minAge) return nil;
  return CopyStore(storePath);
}

static NSUInteger CountTabs(ArcItem* item) {
  NSUInteger n = item.url.length && !item.isFolder && !item.isSection ? 1 : 0;
  for (ArcItem* c in item.children) n += CountTabs(c);
  return n;
}

NSArray<NSDictionary*>* SidebarBackupList(NSString* storePath) {
  NSMutableArray* out = [NSMutableArray array];
  for (NSString* path in CopyPaths(storePath).reverseObjectEnumerator) {
    NSArray<ArcSpace*>* spaces = SidebarStoreLoad(path, nil, nil);
    NSUInteger tabs = 0;
    NSMutableSet* favoritesSeen = [NSMutableSet set];
    for (ArcSpace* s in spaces) {
      tabs += CountTabs(s.pinned) + CountTabs(s.unpinned);
      if (s.favorites && ![favoritesSeen containsObject:s.favorites]) {
        [favoritesSeen addObject:s.favorites];
        tabs += CountTabs(s.favorites);
      }
    }
    [out addObject:@{
      @"path" : path,
      @"date" : CopyDate(path, storePath) ?: [NSDate distantPast],
      @"spaces" : @(spaces.count),
      @"tabs" : @(tabs),
      @"ok" : @(spaces.count > 0),
    }];
  }
  return out;
}

BOOL SidebarRestoreRequest(NSString* storePath, NSString* backupPath) {
  if (!SidebarStoreLoad(backupPath, nil, nil).count) return NO;
  NSFileManager* fm = NSFileManager.defaultManager;
  NSString* pending = PendingPath(storePath);
  [fm removeItemAtPath:pending error:nil];
  return [fm copyItemAtPath:backupPath toPath:pending error:nil];
}

BOOL SidebarRestoreApplyPending(NSString* storePath) {
  NSFileManager* fm = NSFileManager.defaultManager;
  NSString* pending = PendingPath(storePath);
  if (![fm fileExistsAtPath:pending]) return NO;
  if (!SidebarStoreLoad(pending, nil, nil).count) {  // damaged since it was chosen: leave the sidebar as it is
    [fm removeItemAtPath:pending error:nil];
    return NO;
  }
  CopyStore(storePath);  // the sidebar it replaces is kept as a copy too
  [fm removeItemAtPath:storePath error:nil];
  return [fm moveItemAtPath:pending toPath:storePath error:nil];
}

#pragma mark - Window

@interface RestoreDataWindowController () <NSTableViewDataSource, NSTableViewDelegate>
@end

@implementation RestoreDataWindowController {
  NSTableView* _table;
  NSButton* _restore;
  NSTextField* _empty;
  NSArray<NSDictionary*>* _rows;
  NSString* _storePath;
  void (^_relaunch)(void);
}

+ (instancetype)shared {
  static RestoreDataWindowController* c;
  if (!c) c = [RestoreDataWindowController new];
  return c;
}

- (instancetype)init {
  NSWindow* w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 520, 380)
                                            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                              backing:NSBackingStoreBuffered
                                                defer:YES];
  w.title = @"Restore Data";
  w.releasedWhenClosed = NO;
  if (!(self = [super initWithWindow:w])) return nil;
  NSView* root = w.contentView;
  NSTextField* head = [NSTextField labelWithString:@"Restore your sidebar from a backup"];
  head.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
  head.frame = NSMakeRect(20, 336, 480, 22);
  [root addSubview:head];
  NSTextField* body = [NSTextField wrappingLabelWithString:
      @"NotArc keeps a copy of your Spaces, pinned tabs, folders and Favorites each day. Pick one to put back. "
      @"Your sidebar as it is now is kept as a backup too, and NotArc relaunches."];
  body.textColor = NSColor.secondaryLabelColor;
  body.frame = NSMakeRect(20, 276, 480, 54);
  [root addSubview:body];
  NSScrollView* sv = [[NSScrollView alloc] initWithFrame:NSMakeRect(20, 60, 480, 206)];
  sv.hasVerticalScroller = YES;
  sv.borderType = NSBezelBorder;
  _table = [[NSTableView alloc] initWithFrame:sv.bounds];
  _table.headerView = nil;
  _table.rowHeight = 34;
  _table.style = NSTableViewStyleInset;
  NSTableColumn* col = [[NSTableColumn alloc] initWithIdentifier:@"backup"];
  col.width = 450;
  [_table addTableColumn:col];
  _table.dataSource = self;
  _table.delegate = self;
  sv.documentView = _table;
  [root addSubview:sv];
  _empty = [NSTextField labelWithString:@"No backups yet. NotArc makes the first one the next time it starts."];
  _empty.textColor = NSColor.secondaryLabelColor;
  _empty.alignment = NSTextAlignmentCenter;
  _empty.frame = NSMakeRect(30, 160, 460, 20);
  [root addSubview:_empty];
  _restore = [NSButton buttonWithTitle:@"Restore" target:self action:@selector(restoreChosen:)];
  _restore.keyEquivalent = @"\r";
  _restore.frame = NSMakeRect(400, 16, 100, 30);
  [root addSubview:_restore];
  NSButton* cancel = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancel:)];
  cancel.keyEquivalent = @"\e";
  cancel.frame = NSMakeRect(292, 16, 100, 30);
  [root addSubview:cancel];
  return self;
}

- (void)showForStore:(NSString*)storePath relaunch:(void (^)(void))relaunch {
  _storePath = [storePath copy];
  _relaunch = [relaunch copy];
  _rows = SidebarBackupList(storePath);
  [_table reloadData];
  [_table deselectAll:nil];
  _empty.hidden = _rows.count > 0;
  [self update];
  [self.window center];
  if (self.testMode) {  // a self-test run: shown, but at 1% and off screen, as the test window is
    self.window.alphaValue = 0.01;
    [self.window setFrameOrigin:NSMakePoint(-20000, -20000)];
    [self.window orderBack:nil];
    return;
  }
  [self showWindow:nil];
}

- (NSArray<NSDictionary*>*)rows { return _rows; }
- (NSButton*)restoreButton { return _restore; }

- (void)update {
  NSInteger r = _table.selectedRow;
  _restore.enabled = r >= 0 && r < (NSInteger)_rows.count && [_rows[r][@"ok"] boolValue];
}
- (void)selectRow:(NSInteger)row {
  if (row < 0) [_table deselectAll:nil];
  else [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
  [self update];
}
- (void)tableViewSelectionDidChange:(NSNotification*)n { [self update]; }
- (NSInteger)numberOfRowsInTableView:(NSTableView*)t { return _rows.count; }
- (BOOL)tableView:(NSTableView*)t shouldSelectRow:(NSInteger)row { return YES; }

- (NSView*)tableView:(NSTableView*)t viewForTableColumn:(NSTableColumn*)col row:(NSInteger)row {
  NSDictionary* d = _rows[row];
  NSTableCellView* cell = [NSTableCellView new];
  NSString* when = [NSDateFormatter localizedStringFromDate:d[@"date"] dateStyle:NSDateFormatterLongStyle
                                                  timeStyle:NSDateFormatterShortStyle];
  NSTextField* title = [NSTextField labelWithString:when];
  title.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
  NSString* what;
  if ([d[@"ok"] boolValue]) {
    NSUInteger s = [d[@"spaces"] unsignedIntegerValue], tabs = [d[@"tabs"] unsignedIntegerValue];
    what = [NSString stringWithFormat:@"%lu %@, %lu %@", (unsigned long)s, s == 1 ? @"Space" : @"Spaces",
                                      (unsigned long)tabs, tabs == 1 ? @"tab" : @"tabs"];
  } else {
    what = @"Backup can't be restored";  // Arc: "Backup cannot be restored"
  }
  NSTextField* sub = [NSTextField labelWithString:what];
  sub.font = [NSFont systemFontOfSize:11];
  sub.textColor = [d[@"ok"] boolValue] ? NSColor.secondaryLabelColor : NSColor.systemRedColor;
  title.frame = NSMakeRect(6, 16, 420, 17);
  sub.frame = NSMakeRect(6, 1, 420, 15);
  [cell addSubview:title];
  [cell addSubview:sub];
  return cell;
}

- (IBAction)cancel:(id)sender { [self.window orderOut:nil]; }

- (IBAction)restoreChosen:(id)sender {
  NSInteger r = _table.selectedRow;
  if (r < 0 || r >= (NSInteger)_rows.count || ![_rows[r][@"ok"] boolValue]) return;
  ArcAlert* a = [ArcAlert new];
  NSString* when = [NSDateFormatter localizedStringFromDate:_rows[r][@"date"] dateStyle:NSDateFormatterLongStyle
                                                  timeStyle:NSDateFormatterShortStyle];
  a.messageText = [NSString stringWithFormat:@"Restore your sidebar from %@?", when];
  a.informativeText = @"NotArc relaunches with that sidebar. The sidebar you have now is kept as a backup.";
  [a addButtonWithTitle:@"Restore and Relaunch"];
  [a addButtonWithTitle:@"Cancel"];
  __weak RestoreDataWindowController* weakSelf = self;
  [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse code) {
    if (code == NSAlertFirstButtonReturn) [weakSelf restoreWithoutAsking];
  }];
}

- (void)restoreWithoutAsking {
  NSInteger r = _table.selectedRow;
  if (r < 0 || r >= (NSInteger)_rows.count) return;
  if (!SidebarRestoreRequest(_storePath, _rows[r][@"path"])) {
    NSBeep();
    return;
  }
  [self.window orderOut:nil];
  if (_relaunch) _relaunch();
}
@end
