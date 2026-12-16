// Read-only importer for Arc's sidebar (StorableSidebar.json). Format: docs/arc-data-format.md.
#pragma once

#import <Foundation/Foundation.h>

@interface ArcItem : NSObject
@property(nonatomic, copy) NSString* itemID;
@property(nonatomic, copy) NSString* title;      // user rename, else Arc's saved title
@property(nonatomic, copy) NSString* liveTitle;  // title reported by the loaded page
@property(nonatomic) BOOL renamed;  // `title` is the user's own name (or a tidied one, #18): it wins over liveTitle
// Arc's "Show Unread Badge" (Favorites, on by default): turned off per tab.
@property(nonatomic) BOOL hideUnreadBadge;
@property(nonatomic, copy) NSString* iconEmoji;  // Change Icon…: drawn instead of the favicon or folder
@property(nonatomic, copy) NSString* url;        // nil for folders and section roots; current page
// Pinned tabs and Favorites: the URL the tab returns to when closed or reset (Arc's saved URL).
@property(nonatomic, copy) NSString* pinnedURL;
@property(nonatomic) BOOL isFolder;
@property(nonatomic) BOOL isSection;  // the Pinned / Today root of a Space
// A split view shown as one sidebar item; its children are the panes, in order.
@property(nonatomic) BOOL isSplit;
// Notes (Arc: NoteDocument): a rich-text document shown in the page card instead of a web page.
// Its text is saved in Notes/<noteID>.rtf; url is "notarc://note/<noteID>".
@property(nonatomic, copy) NSString* noteID;
// Easels (Arc: easel): a canvas of captures and text in Easels/<easelID>/; url is "notarc://easel/<easelID>".
@property(nonatomic, copy) NSString* easelID;
// Live Folders (Arc: LiveFolderDataSource): a folder whose tabs come from a feed. liveKind is "feed",
// "github-prs" or "github-issues"; liveSource the feed URL or "owner/repo". Tabs the user closes stay gone.
@property(nonatomic, copy) NSString* liveKind;
@property(nonatomic, copy) NSString* liveSource;
@property(nonatomic, strong) NSDate* liveRefreshedAt;
@property(nonatomic, strong) NSMutableArray<NSString*>* liveDismissed;
@property(nonatomic, copy) NSString* liveError;  // last refresh error (not saved)
// "github-mine" only: the Space isn't signed in to github.com, so the folder shows a sign-in entry (not saved).
@property(nonatomic) BOOL liveSignInNeeded;
// The folder has been filled once; entries that arrive after that come in unread (Arc: showNewItemsAsUnread).
@property(nonatomic) BOOL liveFilled;
// A Live Folder tab that arrived since you last looked: an unread dot on it and a count on its folder until opened.
@property(nonatomic) BOOL liveUnread;
@property(nonatomic) BOOL splitHorizontal;                       // stacked instead of side by side
@property(nonatomic, copy) NSArray<NSNumber*>* splitFractions;   // pane sizes summing to 1; nil = equal
@property(nonatomic, strong) NSMutableArray<ArcItem*>* children;
@property(nonatomic) int browserId;
@property(nonatomic) BOOL mediaPlaying;  // audio or video playing (not saved)
@property(nonatomic) BOOL mediaPaused;   // has media that was playing and is now paused (not saved)
@property(nonatomic) BOOL audioMuted;
@property(nonatomic) BOOL loading;  // the page is loading (not saved): a spinner replaces its icon
// What the page says is playing (navigator.mediaSession, not saved): shown in the sidebar's mini player.
@property(nonatomic, copy) NSString* mediaTitle;
@property(nonatomic, copy) NSString* mediaArtist;
@property(nonatomic, copy) NSString* mediaArtworkURL;
@property(nonatomic) BOOL mediaCanPrevious;  // the page handles previous / next track
@property(nonatomic) BOOL mediaCanNext;
// Calls (#47, not saved): the page has the camera / microphone, and whether the user turned them off.
// Tab thumbnails (#65, not saved): a small picture of the page from when it was last on screen.
@property(nonatomic, strong) NSImage* thumbnail;
@property(nonatomic, strong) NSDate* thumbnailTaken;  // when the last copy was started (throttles copies)
@property(nonatomic) BOOL inPictureInPicture;  // its video is in a floating PiP window (#46, not saved)
// Floating video and mini player (V75-V80, not saved): what the page's main media element is doing.
@property(nonatomic) BOOL mediaHasVideo;      // a video with pictures (the mini player can reopen it as a float)
@property(nonatomic) double mediaCurrentTime;  // seconds
@property(nonatomic) double mediaDuration;     // seconds; 0 when unknown or live
@property(nonatomic) double mediaVolume;       // 0 = never set (the page's own)
@property(nonatomic) BOOL mediaDismissed;      // closed from the mini player; shows again when it plays again
@property(nonatomic) BOOL usingCamera;
@property(nonatomic) BOOL usingMic;
@property(nonatomic) BOOL micMuted;
@property(nonatomic) BOOL cameraOff;
@property(nonatomic) BOOL wasOpen;  // had a live page when last saved (restored after a crash)
@property(nonatomic) BOOL crashed;  // the page's process died; a Reload overlay covers it (not saved)    // tab muted (not saved)  // 0 until a web view exists for this tab
@property(nonatomic, strong) NSDate* lastActiveAt;  // drives auto-archive of Today tabs
- (NSString*)displayTitle;
@end

@interface ArcSpace : NSObject
@property(nonatomic, copy) NSString* spaceID;
@property(nonatomic, copy) NSString* title;
@property(nonatomic, copy) NSString* profileDirectory;  // Arc's Chromium profile, e.g. "Profile 4"
@property(nonatomic, strong) ArcItem* pinned;
@property(nonatomic, strong) ArcItem* unpinned;
@property(nonatomic, copy) NSString* shownItemID;  // tab last shown in this Space
@property(nonatomic, strong) ArcItem* favorites;  // Arc "topApps": shared by all Spaces on the same profile
// Space theme: 1-2 hex colours ("#RRGGBB") blended top to bottom over the sidebar, how strongly (0-1), and an
// optional emoji shown before the name. Empty = the plain system sidebar.
@property(nonatomic, copy) NSArray<NSString*>* themeColors;
@property(nonatomic) double themeIntensity;
@property(nonatomic) double themeGrain;  // 0-1: film grain over the theme colours (Arc's Space style editor, #26)
@property(nonatomic, copy) NSString* iconEmoji;
@property(nonatomic, copy) NSString* iconSymbol;
@property(nonatomic) BOOL pinnedCollapsed;  // Arc: the Space header's chevron hides its pinned tabs  // Arc's "Icon" tab: an SF Symbol name (instead of an emoji)
@property(nonatomic, copy) NSString* colorScheme;  // Arc per-Space appearance: nil/"auto", "light", "dark"
- (NSArray<ArcItem*>*)allTabs;  // depth-first: favorites, pinned, Today
@end

NSString* ArcDataDirectory(void);
NSArray<ArcSpace*>* ArcImportSidebar(NSString* sidebarPath, NSError** error);
NSString* ArcFocusedSpaceID(NSString* windowsPath);
NSString* ArcDescribeSpaces(NSArray<ArcSpace*>* spaces);
