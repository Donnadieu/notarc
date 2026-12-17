#import "app/downloads_parity_selftests.h"

#include <cstdio>

#import "app/downloads.h"
#import "app/library_panel.h"
#import "app/main_window.h"

// Declared here, not in main_window.h, so the test doesn't make every file that includes that header rebuild.
@interface MainWindowController (DownloadsParity)
- (NSArray<LibraryEntry*>*)libraryEntries:(NSString*)sectionID;  // a Library section's rows
- (NSString*)libraryBadgeForTest;                     // the Library button's download badge
- (void)setLibraryButtonHoveredForTest:(BOOL)hovered;  // the pointer over the Library button
- (NSString*)downloadsTrayState;
- (void)closeDownloadsTrayForTest;
- (LibraryPanelView*)libraryPanelForTest;
- (void)hideLibrary;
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

// The numbers in a "key=value key=value" description.
static double Val(NSString* d, NSString* key) {
  NSRange r = [d rangeOfString:[key stringByAppendingString:@"="]];
  return r.location == NSNotFound ? -999 : [[d substringFromIndex:NSMaxRange(r)] doubleValue];
}

// SELFTEST-DOWNLOADLIST: Arc 1.177's Library > Downloads (shots/arc/9/downloads-list-*). kind: a finished file's line
// is its kind (PDF, Image, Zip Archive, else Download). progress: one downloading reads "14.7/40.0 MB · 25s".
// heading: the rows sit under a day heading ("Today"). rows: 56 pt rows with no fill at rest and a tile under the
// pointer. ring: a file still downloading shows a ring with an arrow in place of its icon, and no bar. more: a "…"
// button at the end of the hovered row, none at rest.
static void RunDownloadListCheck(MainWindowController* w, void (^done)(void)) {
  BOOL kind = [DownloadKindLabel(@"quarterly report.pdf") isEqual:@"PDF"] && [DownloadKindLabel(@"team photo.png") isEqual:@"Image"] &&
              [DownloadKindLabel(@"big archive.zip") isEqual:@"Zip Archive"] && [DownloadKindLabel(@"notes.txt") isEqual:@"Download"] &&
              [DownloadKindLabel(@"noext") isEqual:@"Download"];
  NSString* p1 = DownloadProgressLabel(14700000, 40000000, 1000000);
  NSString* p2 = DownloadProgressLabel(500, 2000, 0);
  NSString* p3 = DownloadProgressLabel(2500000, 0, 0);
  BOOL progress = [p1 isEqual:@"14.7/40.0 MB \u00b7 25s"] && [p2 isEqual:@"0.5/2.0 KB"] && [p3 isEqual:@"2.5 MB"];

  DownloadManager* dm = DownloadManager.shared;
  NSString* oldFolder = dm.folderOverride;
  NSString* dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"NotArcDownloadListTest"];
  [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
  [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
  dm.folderOverride = dir;
  NSString* pdf = [dir stringByAppendingPathComponent:@"list-report.pdf"];
  NSString* big = [dir stringByAppendingPathComponent:@"list-big.zip"];
  [@"%PDF-1.4" writeToFile:pdf atomically:YES encoding:NSUTF8StringEncoding error:nil];
  [dm begin:900011 url:@"https://dl.example/list-report.pdf" path:pdf];
  [dm update:900011 received:8 total:8 speed:0 path:pdf state:DownloadComplete];
  [dm begin:900012 url:@"https://dl.example/list-big.zip" path:big];
  [dm update:900012 received:14700000 total:40000000 speed:1000000 path:big state:DownloadInProgress];
  NSString *finD = nil, *goD = nil;
  BOOL dated = YES;
  for (LibraryEntry* e in [w libraryEntries:@"downloads"]) {
    if ([e.title isEqual:@"list-report.pdf"]) finD = e.detail, dated = dated && e.date;
    if ([e.title isEqual:@"list-big.zip"]) goD = e.detail, dated = dated && e.date;
  }
  BOOL detail = [finD isEqual:@"PDF"] && [goD isEqual:p1] && dated;
  [w showLibrarySection:@"downloads"];
  After(0.6, ^{
    LibraryPanelView* lib = [w libraryPanelForTest];
    NSString* rest = [lib downloadRowsForTest:NO];
    NSString* hover = [lib downloadRowsForTest:YES];
    NSArray* r = [rest componentsSeparatedByString:@"|"];
    NSArray* h = [hover componentsSeparatedByString:@"|"];
    BOOL heading = r.count >= 3 && [r[0] isEqual:@"#Today"];
    BOOL rows = r.count >= 3 && h.count == r.count;
    BOOL ring = NO, more = rows;
    for (NSUInteger i = 1; rows && i < r.count; ++i) {
      rows = rows && Val(r[i], @"h") == 56 && Val(r[i], @"fill") == 0 && Val(h[i], @"fill") > 0.05;
      more = more && Val(r[i], @"more") == 0 && Val(h[i], @"more") == 1;
      if ([r[i] hasPrefix:@"list-big.zip"]) ring = Val(r[i], @"ring") == 1 && Val(r[i], @"bar") == 0 && Val(r[i], @"icon") == 0;
    }
    std::printf("SELFTEST-DOWNLOADLIST kind=%d progress=%d detail=%d heading=%d rows=%d ring=%d more=%d\n", kind, progress,
                detail, heading, rows, ring, more);
    if (!kind || !progress || !detail || !heading || !rows || !ring || !more)
      std::printf("SELFTEST-DOWNLOADLIST-DEBUG p=%s,%s,%s fin=%s go=%s rest=%s hover=%s\n", p1.UTF8String, p2.UTF8String,
                  p3.UTF8String, finD.UTF8String ?: "-", goD.UTF8String ?: "-", rest.UTF8String, hover.UTF8String);
    std::fflush(stdout);
    [w hideLibrary];
    for (DownloadEntry* e in [dm.entries copy])
      if (e.cefId == 900011 || e.cefId == 900012) [dm hide:e];
    dm.folderOverride = oldFolder;
    [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
    done();
  });
}

// SELFTEST-DOWNLOADBADGE: Arc 1.177's sidebar while a file downloads (shots/arc/9/download-progress-*,
// download-finished-*). ring: the Library button wears a 20 pt ring badge, its centre 9.5 pt right of and 12.5 pt above
// the button's centre, its arc at the file's progress. file: once the file is done, the badge is the file's own icon
// (a 32 pt icon: the document's ink about 23x30, centred 10 pt right of and 11.5 pt above the button's) for 30 s. none: no badge with no download going. hover: the pointer over the Library
// button raises the latest downloads above it; the button's tip is "View Library".
static void RunDownloadBadgeCheck(MainWindowController* w, void (^done)(void)) {
  DownloadManager* dm = DownloadManager.shared;
  NSString* oldFolder = dm.folderOverride;
  NSString* dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"NotArcDownloadBadgeTest"];
  [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
  [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
  dm.folderOverride = dir;
  NSString* before = [w libraryBadgeForTest];
  NSString* big = [dir stringByAppendingPathComponent:@"badge-big.zip"];
  [dm begin:900021 url:@"https://dl.example/badge-big.zip" path:big];
  [dm update:900021 received:10000000 total:40000000 speed:1000000 path:big state:DownloadInProgress];
  [w closeDownloadsTrayForTest];
  After(0.3, ^{
    NSString* going = [w libraryBadgeForTest];
    BOOL ring = [going hasPrefix:@"ring"] && fabs(Val(going, @"progress") - 0.25) < 0.01 && Val(going, @"w") == 20 &&
                fabs(Val(going, @"dx") - 9.5) < 0.6 && fabs(Val(going, @"dy") - 12.5) < 0.6;
    [@"PK" writeToFile:big atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [dm update:900021 received:40000000 total:40000000 speed:0 path:big state:DownloadComplete];
    After(0.3, ^{
      NSString* fin = [w libraryBadgeForTest];
      BOOL file = [fin hasPrefix:@"file"] && Val(fin, @"linger") == 30 && Val(fin, @"w") == 32 && Val(fin, @"h") == 32 &&
                  fabs(Val(fin, @"dx") - 10) < 0.6 && fabs(Val(fin, @"dy") - 11.5) < 0.6;
      BOOL none = [before hasPrefix:@"none"];
      [w closeDownloadsTrayForTest];
      [w setLibraryButtonHoveredForTest:YES];
      NSString* tray = [w downloadsTrayState];
      BOOL hover = [tray hasPrefix:@"tray=1"] && [w libraryBadgeForTest] && [[w libraryBadgeForTest] containsString:@"tip=View Library"];
      [w setLibraryButtonHoveredForTest:NO];
      [w closeDownloadsTrayForTest];
      std::printf("SELFTEST-DOWNLOADBADGE ring=%d file=%d none=%d hover=%d\n", ring, file, none, hover);
      if (!ring || !file || !none || !hover)
        std::printf("SELFTEST-DOWNLOADBADGE-DEBUG before=%s going=%s fin=%s tray=%s\n", before.UTF8String, going.UTF8String,
                    fin.UTF8String, tray.UTF8String);
      std::fflush(stdout);
      for (DownloadEntry* e in [dm.entries copy])
        if (e.cefId == 900021) [dm hide:e];
      dm.folderOverride = oldFolder;
      [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
      done();
    });
  });
}

void RunDownloadsParityChecks(MainWindowController* w, void (^done)(void)) {
  RunDownloadMenuCheck(w, ^{
    RunDownloadListCheck(w, ^{ RunDownloadBadgeCheck(w, done); });
  });
}

BOOL RunDownloadsParitySelfTest(MainWindowController* window, NSString* only, void (^done)(void)) {
  if ([only isEqual:@"downloadlist"]) {
    After(3, ^{ RunDownloadListCheck(window, done); });
    return YES;
  }
  if ([only isEqual:@"downloadbadge"]) {
    After(3, ^{ RunDownloadBadgeCheck(window, done); });
    return YES;
  }
  if (![@[ @"downloads9", @"downloadmenu" ] containsObject:only ?: @""]) return NO;
  if ([only isEqual:@"downloads9"]) {
    After(3, ^{ RunDownloadsParityChecks(window, done); });
    return YES;
  }
  After(3, ^{ RunDownloadMenuCheck(window, done); });
  return YES;
}
