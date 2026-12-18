// NotArc's extensions (Arc's copies and Install Extension...) stay installed in each Space's profile, as Arc's do.
//
// They used to load through Chromium's --load-extension switch. Chromium never keeps those: every start, and every
// Space's profile the first time it starts after a launch (a Space switch), installs each one afresh and tells it so
// (chrome.runtime.onInstalled, reason "install"). The Claude extension answers that by opening its sign-in page, so a
// Claude sign-in or account page opened each time Omar opened NotArc or switched Spaces (Dec 18 2026).
//
// Now each extension is installed into each Space's profile once, the way a person does it on chrome://extensions
// (developer mode on, Load unpacked), from a page nobody sees. Chromium keeps such an install from start to start, so
// later starts only tell it the browser started (onStartup), and its sign-in and settings stay where they are. Each
// Space keeps its own profile and so its own sign-ins, as in Arc, where each profile holds its own extensions.
#pragma once

#import <Foundation/Foundation.h>

#include <functional>

#include "include/cef_request_context.h"
#include "include/cef_request_context_handler.h"

// Chrome-style request contexts initialise asynchronously; browsers created before that fail.
class SpaceContextHandler : public CefRequestContextHandler {
 public:
  explicit SpaceContextHandler(std::function<void()> on_ready) : on_ready_(std::move(on_ready)) {}
  void OnRequestContextInitialized(CefRefPtr<CefRequestContext> context) override {
    if (on_ready_) on_ready_();
  }

 private:
  std::function<void()> on_ready_;
  IMPLEMENT_REFCOUNTING(SpaceContextHandler);
};

// What one profile still needs, from its Preferences and Secure Preferences (Chromium's own files, only read).
@interface SpaceExtensionPlan : NSObject
@property(nonatomic, copy) NSArray<NSString*>* load;  // folders not installed there yet: Load unpacked, in this order
// Installed extensions whose on/off differs from NotArc's setting: ID -> @YES turn on, @NO turn off.
@property(nonatomic, copy) NSDictionary<NSString*, NSNumber*>* enable;
@property(nonatomic, copy) NSArray<NSString*>* uninstall;  // installed from NotArc's folder, since removed in NotArc
@property(nonatomic) BOOL turnOnDeveloperMode;             // Load unpacked needs it; off there today
// How many of `load` were there already, loaded by the old --load-extension. The pages they open when told they were
// just installed (a sign-in page) are closed: to the person, nothing new was installed.
@property(nonatomic) NSUInteger moving;
@property(nonatomic, readonly) BOOL isEmpty;
@end

// `directory`: NotArc's extension folder; `folders`: the extensions in it (each named by its ID); `disabledIDs`: the
// ones turned off in NotArc (kept installed, turned off).
SpaceExtensionPlan* PlanSpaceExtensions(NSDictionary* preferences,
                                        NSDictionary* securePreferences,
                                        NSString* directory,
                                        NSArray<NSString*>* folders,
                                        NSSet<NSString*>* disabledIDs);

// Once at launch, before any Space starts (main.mm).
void SetSpaceExtensions(NSString* directory, NSArray<NSString*>* folders, NSSet<NSString*>* disabledIDs);

// When a Space's profile has started: installs, turns on or off, or removes NotArc's extensions there as its plan says,
// from a chrome://extensions page in a window that is never shown, closed when done. An empty plan (every start after
// the first) returns at once. Main thread only.
void SyncSpaceExtensions(CefRefPtr<CefRequestContext> context);
// At quit: closes any sync still running.
void CloseSpaceExtensionSyncs(void);
// Syncs finished and what they did, for the self-test: "<profile folder name>: loaded=N moved=N enabled=N removed=N errors=…".
NSArray<NSString*>* SpaceExtensionSyncReports(void);
