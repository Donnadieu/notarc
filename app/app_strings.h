// Strings NotArc changes in Chromium's own pages, so they read as Arc's do.
#pragma once

#include <cstddef>
#include <string>

#include "include/cef_app.h"

// The browser process's CefApp: only a resource-bundle handler (see NotArcLocalizedString).
CefRefPtr<CefApp> NotArcBrowserApp();

// NotArc's text for a Chromium string id, or false to keep Chromium's. Arc ships its strings with its own name where
// Chromium names itself ("$AppName$ history" on the History page, read as "Arc history"); NotArc says "NotArc".
bool NotArcLocalizedString(int string_id, std::string* out);

// NotArc's own data for a Chromium resource id at `scale`, or false to keep Chromium's: the product logo
// (chrome://theme/current-channel-logo) and the dark-mode header logo, where Arc shows its mark, are NotArc's mark.
bool NotArcDataResource(int resource_id, float scale, const void** data, size_t* size);

// Script NotArc runs when one of Chromium's pages finishes loading at `url`, or "" for none. On chrome://history,
// "Delete browsing data" asks the browser for a Chromium Settings window (CEF opens a bare Chromium window and tells
// NotArc nothing); the script opens chrome://settings/clearBrowserData as a NotArc tab instead, as Arc opens it in a tab.
std::string NotArcChromePageScript(const std::string& url);

#ifdef __OBJC__
@class NSImage, NSString;
// The icon Arc shows for one of Chromium's own pages in the sidebar (Chromium's own favicon for it), or nil. History:
// Chromium's blue history favicon (IDR_HISTORY_FAVICON), as in Arc's sidebar row for arc://history.
NSImage* NotArcChromePageIcon(NSString* url);
// How Arc writes one of Chromium's pages' addresses: chrome://<page> as arc://<page>; any other address unchanged.
NSString* NotArcDisplayURL(NSString* url);
#endif
