// Downloads (Arc: Library > Downloads). Files save straight into the download folder (Settings),
// with a numbered name if one already exists. The Downloads window lists them with progress and a filter;
// right-click gives Arc's download menu (DownloadContextMenu). Quitting asks first while any are in progress.
#pragma once

#import <Cocoa/Cocoa.h>

extern NSString* const kSettingDownloadFolder;  // path; default ~/Downloads

typedef NS_ENUM(NSInteger, DownloadState) { DownloadInProgress, DownloadComplete, DownloadCanceled, DownloadFailed };

// Posted on the main thread: a download began (object = the DownloadEntry), and any change to the list.
extern NSString* const DownloadStartedNotification;
extern NSString* const DownloadsChangedNotification;

@interface DownloadEntry : NSObject
@property(nonatomic) uint32_t cefId;
@property(nonatomic, copy) NSString* url;
@property(nonatomic, copy) NSString* path;
@property(nonatomic) int64_t received, total, speed;
@property(nonatomic) DownloadState state;
@property(nonatomic, strong) NSDate* started;
@property(nonatomic, readonly) NSString* fileName;
@property(nonatomic, readonly) NSString* statusText;  // "3.1 of 10 MB, 2 MB/s", "Cancelled", ...
@end

@interface DownloadManager : NSObject
+ (instancetype)shared;
@property(nonatomic, copy) NSString* folderOverride;  // self-test only
@property(nonatomic, readonly) NSArray<DownloadEntry*>* entries;  // newest first
@property(nonatomic, copy) void (^onChange)(void);
- (NSString*)folder;
- (NSString*)destinationForSuggestedName:(NSString*)name;  // unique path in folder
- (void)begin:(uint32_t)cefId url:(NSString*)url path:(NSString*)path;
- (void)update:(uint32_t)cefId received:(int64_t)received total:(int64_t)total speed:(int64_t)speed
          path:(NSString*)path state:(DownloadState)state;
- (void)cancel:(DownloadEntry*)entry;
- (NSUInteger)inProgressCount;
- (void)showWindow;
- (void)clearFinished;
// Filter used by the window (name or URL, case-insensitive).
- (NSArray<DownloadEntry*>*)entriesMatching:(NSString*)query;
// Arc's Hide from Arc: takes the download off the list, the file stays where it is.
- (void)hide:(DownloadEntry*)entry;
// Arc's Move to Trash: the file goes to the Trash and the download off the list. NO if the file couldn't move.
- (BOOL)moveToTrash:(DownloadEntry*)entry;
// Self-tests only: where Copy writes (a private pasteboard), and Trash recorded instead of done.
@property(nonatomic, strong) NSPasteboard* pasteboardOverride;
@property(nonatomic, copy) BOOL (^trashOverride)(NSURL* file);
@end

// Arc's download context menu (Library > Downloads, the downloads tray and the Downloads window), in Arc's order
// (Arc 1.177, ARC_ContextMenus "Download Context Menu"): "Open <file>", "Copy <file>", "Show in Finder" for a finished
// download; "Cancel Download" while it downloads; then "Hide from NotArc" and, for a finished one, "Move to Trash".
NSMenu* DownloadContextMenu(DownloadEntry* entry);

// C++ side: the download handler calls these on the UI thread.
#ifdef __cplusplus
#include "include/cef_download_handler.h"
std::string DownloadsDestination(const std::string& suggested_name);
void DownloadsUpdated(CefRefPtr<CefDownloadItem> item, CefRefPtr<CefDownloadItemCallback> callback);
#endif
