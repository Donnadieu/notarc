#import "app/downloads_parity_selftests.h"

#include <cstdio>

#import "app/downloads.h"
#import "app/library_panel.h"
#import "app/main_window.h"

// Declared here, not in main_window.h, so the test doesn't make every file that includes that header rebuild.
@interface MainWindowController (DownloadsParity)
- (NSArray<LibraryEntry*>*)libraryEntries:(NSString*)sectionID;  // a Library section's rows
@end

static void After(double secs, dispatch_block_t b) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), b);
}

// A menu's titles joined by "|", "-" for a separator.
static NSString* Titles(NSMenu* m) {
  NSMutableArray* t = [NSMutableArray array];
  for (NSMenuItem* mi in m.itemArray) [t addObject:mi.isSeparatorItem ? @"-" : mi.title];
  return [t componentsJoinedByString:@"|"];
}

static NSMenuItem* Item(NSMenu* m, NSString* prefix) {
  for (NSMenuItem* mi in m.itemArray)
    if ([mi.title hasPrefix:prefix]) return mi;
  return nil;
}

// SELFTEST-DOWNLOADMENU: Arc's download context menu (Arc 1.177's ARC_ContextMenus "Download Context Menu", its
// titles read from Arc's code) on NotArc's downloads. finished: a finished download's menu is "Open <file>",
// "Copy <file>", "Show in Finder", a line, "Hide from NotArc", "Move to Trash". downloading: one still downloading
// shows "Cancel Download", a line, "Hide from NotArc". card: the Library's download card (Library > Downloads and the
// tray) gives that menu on a right-click. drag: a finished card drags out as its file, one still downloading doesn't.
// copy: Copy puts the file on the pasteboard. trash: Move to Trash moves the file and takes it off the list. hide:
// Hide from NotArc takes it off the list and leaves the file.
static void RunDownloadMenuCheck(MainWindowController* w, void (^done)(void)) {
  DownloadManager* dm = DownloadManager.shared;
  NSString* oldFolder = dm.folderOverride;
  NSString* dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"NotArcDownloadMenuTest"];
  [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
  [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
  dm.folderOverride = dir;
  NSString* report = [dir stringByAppendingPathComponent:@"parity-report.txt"];
  NSString* keep = [dir stringByAppendingPathComponent:@"parity-keep.txt"];
  NSString* big = [dir stringByAppendingPathComponent:@"parity-big.zip"];
  for (NSString* p in @[ report, keep ]) [@"notarc" writeToFile:p atomically:YES encoding:NSUTF8StringEncoding error:nil];
  [dm begin:900001 url:@"https://dl.example/parity-report.txt" path:report];
  [dm update:900001 received:6 total:6 speed:0 path:report state:DownloadComplete];
  [dm begin:900002 url:@"https://dl.example/parity-keep.txt" path:keep];
  [dm update:900002 received:6 total:6 speed:0 path:keep state:DownloadComplete];
  [dm begin:900003 url:@"https://dl.example/parity-big.zip" path:big];
  [dm update:900003 received:10 total:1000 speed:5 path:big state:DownloadInProgress];
  DownloadEntry *fin = nil, *kept = nil, *going = nil;
  for (DownloadEntry* e in dm.entries) {
    if (e.cefId == 900001) fin = e;
    if (e.cefId == 900002) kept = e;
    if (e.cefId == 900003) going = e;
  }
  NSString* finT = Titles(DownloadContextMenu(fin));
  NSString* goT = Titles(DownloadContextMenu(going));
  BOOL finished = [finT isEqualToString:@"Open parity-report.txt|Copy parity-report.txt|Show in Finder|-|Hide from NotArc|Move to Trash"];
  BOOL downloading = [goT isEqualToString:@"Cancel Download|-|Hide from NotArc"];

  LibraryEntry *finRow = nil, *goRow = nil;
  for (LibraryEntry* e in [w libraryEntries:@"downloads"]) {
    if ([e.title isEqualToString:@"parity-report.txt"]) finRow = e;
    if ([e.title isEqualToString:@"parity-big.zip"]) goRow = e;
  }
  DownloadCardView* finCard = [[DownloadCardView alloc] initWithFrame:NSMakeRect(0, 0, 240, 52) solid:NO];
  DownloadCardView* goCard = [[DownloadCardView alloc] initWithFrame:NSMakeRect(0, 0, 240, 52) solid:YES];
  if (finRow) [finCard showEntry:finRow textColor:nil];
  if (goRow) [goCard showEntry:goRow textColor:nil];
  NSEvent* right = [NSEvent mouseEventWithType:NSEventTypeRightMouseDown location:NSMakePoint(20, 20) modifierFlags:0
                                      timestamp:0 windowNumber:0 context:nil eventNumber:0 clickCount:1 pressure:1];
  NSString* cardT = Titles([finCard menuForEvent:right]);
  NSString* cardGoT = Titles([goCard menuForEvent:right]);
  BOOL card = finRow && goRow && [cardT isEqualToString:finT] && [cardGoT isEqualToString:goT];
  BOOL drag = [finCard.dragPath isEqualToString:report] && !goCard.dragPath;

  NSPasteboard* pb = [NSPasteboard pasteboardWithName:@"io.github.donnadieu.notarc.selftest"];
  dm.pasteboardOverride = pb;
  NSMenuItem* copyItem = Item(DownloadContextMenu(fin), @"Copy ");
  [NSApp sendAction:copyItem.action to:copyItem.target from:copyItem];
  NSURL* copied = [[pb readObjectsForClasses:@[ NSURL.class ] options:nil] firstObject];
  BOOL copy = [copied.path isEqualToString:report];

  NSMutableArray<NSURL*>* trashed = [NSMutableArray array];
  dm.trashOverride = ^BOOL(NSURL* file) {
    [trashed addObject:file];
    return [NSFileManager.defaultManager removeItemAtURL:file error:nil];  // the test's own file, not the real Trash
  };
  NSMenuItem* trashItem = Item(DownloadContextMenu(fin), @"Move to Trash");
  [NSApp sendAction:trashItem.action to:trashItem.target from:trashItem];
  BOOL trash = trashed.count == 1 && [trashed[0].path isEqualToString:report] && ![dm.entries containsObject:fin] &&
               ![NSFileManager.defaultManager fileExistsAtPath:report];

  NSMenuItem* hideItem = Item(DownloadContextMenu(kept), @"Hide from NotArc");
  [NSApp sendAction:hideItem.action to:hideItem.target from:hideItem];
  BOOL hide = ![dm.entries containsObject:kept] && [NSFileManager.defaultManager fileExistsAtPath:keep];

  std::printf("SELFTEST-DOWNLOADMENU finished=%d downloading=%d card=%d drag=%d copy=%d trash=%d hide=%d\n", finished,
              downloading, card, drag, copy, trash, hide);
  if (!finished || !downloading || !card || !drag)
    std::printf("SELFTEST-DOWNLOADMENU-DEBUG fin=%s going=%s card=%s cardGoing=%s drag=%s rows=%d,%d\n", finT.UTF8String,
                goT.UTF8String, cardT.UTF8String, cardGoT.UTF8String, finCard.dragPath.UTF8String ?: "-", finRow != nil,
                goRow != nil);
  std::fflush(stdout);
  [dm hide:going];
  dm.pasteboardOverride = nil;
  dm.trashOverride = nil;
  dm.folderOverride = oldFolder;
  [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
  done();
}

void RunDownloadsParityChecks(MainWindowController* w, void (^done)(void)) { RunDownloadMenuCheck(w, done); }

BOOL RunDownloadsParitySelfTest(MainWindowController* window, NSString* only, void (^done)(void)) {
  if (![@[ @"downloads9", @"downloadmenu" ] containsObject:only ?: @""]) return NO;
  After(3, ^{ RunDownloadMenuCheck(window, done); });
  return YES;
}
