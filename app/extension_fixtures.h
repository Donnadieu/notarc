// Self-test fixture extensions: the toolbar fixture every test run loads (#66), and the relaunch check's install probe.
#pragma once

#import <Cocoa/Cocoa.h>

// A small MV3 extension with popup.html and options.html (known titles, no scripts), as files for BuildTestCRX.
NSDictionary<NSString*, NSData*>* TestExtensionFiles(NSString* name, int manifestVersion);
// Empties `dir`, then installs the toolbar fixture into it through the real CRX install path. Its ID (a new key each
// run), or nil if the install failed.
NSString* InstallSelfTestExtension(NSString* dir);

// The relaunch check's probe (scripts/test-relaunch.sh): an extension that opens a tab of its own whenever Chromium
// tells it it was just installed (chrome.runtime.onInstalled), as the Claude extension opens its sign-in page. Its key
// is fixed, so it keeps one ID from run to run, as a real extension does. Omar, Dec 18 2026: a Claude sign-in page
// opened every time he opened NotArc or switched Spaces.
extern NSString* const kInstallProbeTitle;  // the title of the probe's tab (and of the window Chromium gives it)
void InstallRelaunchProbeExtension(NSString* dir);
// Every window on screen showing the probe's tab.
NSArray<NSWindow*>* InstallProbeWindows(void);
