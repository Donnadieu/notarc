// Strings NotArc changes in Chromium's own pages, so they read as Arc's do.
#pragma once

#include "include/cef_app.h"

// The browser process's CefApp: only a resource-bundle handler (see NotArcLocalizedString).
CefRefPtr<CefApp> NotArcBrowserApp();

// NotArc's text for a Chromium string id, or false to keep Chromium's. Arc ships its strings with its own name where
// Chromium names itself ("$AppName$ history" on the History page, read as "Arc history"); NotArc says "NotArc".
bool NotArcLocalizedString(int string_id, std::string* out);
