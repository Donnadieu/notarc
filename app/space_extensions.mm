#import "app/space_extensions.h"

#import <Cocoa/Cocoa.h>

#include <set>

#include "include/cef_client.h"
#include "include/views/cef_browser_view.h"
#include "include/views/cef_window.h"

@implementation SpaceExtensionPlan
- (BOOL)isEmpty {
  return !self.load.count && !self.enable.count && !self.uninstall.count;
}
@end

static const int kLocationUnpacked = 4;     // Chromium's mojom::ManifestLocation::kUnpacked
static const int kLocationCommandLine = 8;  // kCommandLine: loaded by --load-extension
static const int kDisableUserAction = 1;    // disable_reason::DISABLE_USER_ACTION

static NSArray<NSString*>* Components(id path) {
  return [path isKindOfClass:NSString.class]
             ? [[NSURL fileURLWithPath:path] URLByResolvingSymlinksInPath].pathComponents
             : nil;
}

static BOOL TurnedOffByUser(id reasons) {
  if ([reasons isKindOfClass:NSNumber.class]) return ([reasons intValue] & kDisableUserAction) != 0;  // older bitmask
  return [reasons isKindOfClass:NSArray.class] && [reasons containsObject:@(kDisableUserAction)];
}

SpaceExtensionPlan* PlanSpaceExtensions(NSDictionary* preferences,
                                        NSDictionary* securePreferences,
                                        NSString* directory,
                                        NSArray<NSString*>* folders,
                                        NSSet<NSString*>* disabledIDs) {
  NSMutableDictionary<NSString*, NSDictionary*>* settings = [NSMutableDictionary dictionary];
  for (NSDictionary* prefs in @[ preferences ?: @{}, securePreferences ?: @{} ]) {
    id s = [prefs isKindOfClass:NSDictionary.class] ? [prefs valueForKeyPath:@"extensions.settings"] : nil;
    if (![s isKindOfClass:NSDictionary.class]) continue;
    for (NSString* extID in s)
      if ([s[extID] isKindOfClass:NSDictionary.class]) settings[extID] = s[extID];
  }
  NSMutableArray* load = [NSMutableArray array];
  NSMutableDictionary* enable = [NSMutableDictionary dictionary];
  NSMutableSet* ours = [NSMutableSet set];
  NSUInteger moving = 0;
  for (NSString* folder in folders) {
    NSString* extID = folder.lastPathComponent;
    [ours addObject:extID];
    NSDictionary* e = settings[extID];
    BOOL installed = [e[@"location"] isKindOfClass:NSNumber.class] && [e[@"location"] intValue] == kLocationUnpacked &&
                     [Components(e[@"path"]) isEqual:Components(folder)];
    BOOL off = [disabledIDs containsObject:extID];
    if (!installed) {
      if (!off) [load addObject:folder];
      if (!off && [e[@"location"] isKindOfClass:NSNumber.class] && [e[@"location"] intValue] == kLocationCommandLine)
        ++moving;
      continue;
    }
    BOOL userOff = TurnedOffByUser(e[@"disable_reasons"]);
    if (off && !userOff) enable[extID] = @NO;
    if (!off && userOff) enable[extID] = @YES;
  }
  NSArray* root = Components(directory);
  NSMutableArray* uninstall = [NSMutableArray array];
  for (NSString* extID in settings) {
    NSDictionary* e = settings[extID];
    NSArray* path = Components(e[@"path"]);
    if ([ours containsObject:extID] || [e[@"location"] intValue] != kLocationUnpacked || root.count == 0 ||
        path.count != root.count + 1 || ![[path subarrayWithRange:NSMakeRange(0, root.count)] isEqual:root])
      continue;
    [uninstall addObject:extID];
  }
  SpaceExtensionPlan* plan = [SpaceExtensionPlan new];
  plan.load = load;
  plan.moving = moving;
  plan.enable = enable;
  plan.uninstall = [uninstall sortedArrayUsingSelector:@selector(compare:)];
  id devMode = [preferences isKindOfClass:NSDictionary.class]
                   ? [preferences valueForKeyPath:@"extensions.ui.developer_mode"]
                   : nil;
  plan.turnOnDeveloperMode = load.count && !([devMode isKindOfClass:NSNumber.class] && [devMode boolValue]);
  return plan;
}

static NSString* gDirectory;
static NSArray<NSString*>* gFolders;
static NSSet<NSString*>* gDisabled;
static NSMutableArray<NSString*>* gReports;

void SetSpaceExtensions(NSString* directory, NSArray<NSString*>* folders, NSSet<NSString*>* disabledIDs) {
  gDirectory = [directory copy];
  gFolders = [folders copy];
  gDisabled = [disabledIDs copy];
}

NSArray<NSString*>* SpaceExtensionSyncReports(void) { return [gReports copy] ?: @[]; }

static NSDictionary* ReadJSON(NSString* path) {
  NSData* d = [NSData dataWithContentsOfFile:path];
  id j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
  return [j isKindOfClass:NSDictionary.class] ? j : nil;
}

static NSString* JSONText(id object) {
  NSData* d = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
  return d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : @"null";
}

// Runs in chrome://extensions (its own page has these APIs). Each Load unpacked asks for a folder; OnFileDialog below
// answers with the next one, in order. The page's title says when it's done, and what failed.
static NSString* SyncScript(SpaceExtensionPlan* plan) {
  return [NSString
      stringWithFormat:@"(async () => {"
                       @"const dp = chrome.developerPrivate, m = chrome.management, errors = [];"
                       @"const call = (f, ...a) => new Promise(r => f(...a, x => r(chrome.runtime.lastError ? "
                       @"(errors.push(chrome.runtime.lastError.message), null) : x)));"
                       @"if (%@) await call(dp.updateProfileConfiguration, {inDeveloperMode: true});"
                       @"for (let i = 0; i < %lu; i++) { const e = await call(dp.loadUnpacked, {failQuietly: true, "
                       @"populateError: true});"
                       @"  if (e && e.error) errors.push(e.error); }"
                       @"for (const [id, on] of Object.entries(%@)) await call(m.setEnabled, id, on);"
                       @"for (const id of %@) await call(m.uninstall, id, {showConfirmDialog: false});"
                       @"document.title = 'NOTARC-SYNC-DONE ' + JSON.stringify(errors);"
                       @"})().catch(e => { document.title = 'NOTARC-SYNC-DONE ' + JSON.stringify([String(e)]); });",
                       plan.turnOnDeveloperMode ? @"true" : @"false", (unsigned long)plan.load.count,
                       JSONText(plan.enable), JSONText(plan.uninstall)];
}

// The windows Chromium opened for extensions' own tabs since `before` (never NotArc's, its pages or their panels).
static NSArray<NSWindow*>* ExtensionTabWindows(NSSet<NSValue*>* before) {
  NSMutableArray* out = [NSMutableArray array];
  for (NSWindow* w in NSApp.windows)
    if (w.isVisible && !w.parentWindow && ![before containsObject:[NSValue valueWithNonretainedObject:w]] &&
        [NSStringFromClass(w.class) isEqualToString:@"BrowserNativeWidgetWindow"])
      [out addObject:w];
  return out;
}

static void CloseExtensionTabWindows(NSSet<NSValue*>* before, int tries) {
  for (NSWindow* w in ExtensionTabWindows(before)) {
    std::fprintf(stderr, "extensions sync: closed a page an extension opened when moved: %s\n",
                 w.title.UTF8String ?: "");
    [w performClose:nil];
  }
  if (tries > 0)
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(),
                   ^{ CloseExtensionTabWindows(before, tries - 1); });
}

namespace {

class SyncViewDelegate : public CefBrowserViewDelegate {
 public:
  cef_runtime_style_t GetBrowserRuntimeStyle() override { return CEF_RUNTIME_STYLE_CHROME; }
  ChromeToolbarType GetChromeToolbarType(CefRefPtr<CefBrowserView>) override { return CEF_CTT_NONE; }
  IMPLEMENT_REFCOUNTING(SyncViewDelegate);
};

// A window that is created but never shown, far off screen.
class SyncWindowDelegate : public CefWindowDelegate {
 public:
  explicit SyncWindowDelegate(CefRefPtr<CefBrowserView> view) : view_(view) {}
  void OnWindowCreated(CefRefPtr<CefWindow> window) override { window->AddChildView(view_); }
  void OnWindowDestroyed(CefRefPtr<CefWindow>) override { view_ = nullptr; }
  cef_runtime_style_t GetWindowRuntimeStyle() override { return CEF_RUNTIME_STYLE_CHROME; }
  CefRect GetInitialBounds(CefRefPtr<CefWindow>) override { return CefRect(-20000, -20000, 800, 600); }
  bool IsFrameless(CefRefPtr<CefWindow>) override { return true; }
  bool CanClose(CefRefPtr<CefWindow>) override { return true; }

 private:
  CefRefPtr<CefBrowserView> view_;
  IMPLEMENT_REFCOUNTING(SyncWindowDelegate);
};

class SyncClient;
std::set<SyncClient*>& Syncs() {
  static std::set<SyncClient*> s;
  return s;
}

class SyncClient : public CefClient, public CefLoadHandler, public CefDisplayHandler, public CefDialogHandler {
 public:
  SyncClient(SpaceExtensionPlan* plan, NSString* profile) : plan_(plan), profile_([profile copy]) {
    NSMutableSet* before = [NSMutableSet set];
    for (NSWindow* w in NSApp.windows) [before addObject:[NSValue valueWithNonretainedObject:w]];
    before_ = before;
  }
  CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
  CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
  CefRefPtr<CefDialogHandler> GetDialogHandler() override { return this; }

  void OnLoadEnd(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int) override {
    if (!frame->IsMain() || started_) return;
    started_ = true;
    browser_ = browser;
    frame->ExecuteJavaScript(SyncScript(plan_).UTF8String, "", 0);
  }

  bool OnFileDialog(CefRefPtr<CefBrowser>,
                    FileDialogMode,
                    const CefString&,
                    const CefString&,
                    const std::vector<CefString>&,
                    const std::vector<CefString>&,
                    const std::vector<CefString>&,
                    CefRefPtr<CefFileDialogCallback> callback) override {
    if (next_ < plan_.load.count) callback->Continue({CefString(plan_.load[next_++].UTF8String)});
    else callback->Cancel();
    return true;  // never a folder picker on screen
  }

  void OnTitleChange(CefRefPtr<CefBrowser> browser, const CefString& title) override {
    NSString* t = [NSString stringWithUTF8String:title.ToString().c_str()];
    if (![t hasPrefix:@"NOTARC-SYNC-DONE "]) return;
    NSString* errors = [t substringFromIndex:17];
    NSString* report =
        [NSString stringWithFormat:@"%@: loaded=%lu moved=%lu enabled=%lu removed=%lu errors=%@", profile_,
                                   (unsigned long)next_, (unsigned long)plan_.moving, (unsigned long)plan_.enable.count,
                                   (unsigned long)plan_.uninstall.count, errors];
    std::fprintf(stderr, "extensions sync %s\n", report.UTF8String);
    if (!gReports) gReports = [NSMutableArray array];
    [gReports addObject:report];
    if (plan_.moving) CloseExtensionTabWindows(before_, 20);  // their pages open within a few seconds
    Close();
  }

  void Close() {
    if (closed_) return;
    closed_ = true;
    if (browser_) browser_->GetHost()->CloseBrowser(true);
    browser_ = nullptr;
    if (Syncs().erase(this)) Release();
  }

 private:
  SpaceExtensionPlan* plan_;
  NSString* profile_;
  NSSet<NSValue*>* before_;
  CefRefPtr<CefBrowser> browser_;
  NSUInteger next_ = 0;
  bool started_ = false, closed_ = false;
  IMPLEMENT_REFCOUNTING(SyncClient);
};

}  // namespace

void SyncSpaceExtensions(CefRefPtr<CefRequestContext> context) {
  if (!context || !gDirectory) return;
  NSString* path = [NSString stringWithUTF8String:context->GetCachePath().ToString().c_str()];
  if (!path.length) return;
  SpaceExtensionPlan* plan = PlanSpaceExtensions(ReadJSON([path stringByAppendingPathComponent:@"Preferences"]),
                                                 ReadJSON([path stringByAppendingPathComponent:@"Secure Preferences"]),
                                                 gDirectory, gFolders, gDisabled);
  if (plan.isEmpty) return;
  SyncClient* client = new SyncClient(plan, path.lastPathComponent);
  client->AddRef();
  Syncs().insert(client);
  CefBrowserSettings settings;
  CefRefPtr<CefBrowserView> view = CefBrowserView::CreateBrowserView(client, "chrome://extensions/", settings, nullptr,
                                                                     context, new SyncViewDelegate);
  if (!view) {
    client->Close();
    return;
  }
  CefWindow::CreateTopLevelWindow(new SyncWindowDelegate(view));
  // A sync that never finishes (a page that didn't load) gives up after 30 s.
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    if (Syncs().count(client)) client->Close();
  });
}

void CloseSpaceExtensionSyncs(void) {
  for (SyncClient* c : std::set<SyncClient*>(Syncs())) c->Close();
}
