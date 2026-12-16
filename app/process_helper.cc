// Entry point for CEF sub-processes (renderer, GPU, utility).
#include "app/notarc_dark_mark.h"
#include "include/cef_app.h"
#include "include/cef_render_process_handler.h"
#include "include/cef_resource_bundle_handler.h"
#include "include/wrapper/cef_library_loader.h"

namespace {

// The page's navigator.userAgentData names Google Chrome next to Chromium, as Arc's does (Arc sends Chrome's brand
// list). Plain CEF names only Chromium, and Google's own sites give a browser they don't know a reduced app (Omar,
// Dec 15 2026: no emoji in Google Meet's reactions, chat and captions). The browser process adds the same brand to
// the Sec-CH-UA headers (BrowserClient::OnBeforeResourceLoad). Runs in each frame's new context, before its scripts.
const char kChromeBrandJS[] =
    "(() => {"
    " const d = navigator.userAgentData; if (!d) return;"
    " const P = Object.getPrototypeOf(d), desc = Object.getOwnPropertyDescriptor(P, 'brands');"
    " if (!desc || !desc.get) return;"
    " const real = desc.get.call(d); if (real.some(b => b.brand === 'Google Chrome')) return;"
    " const add = list => { const c = list.find(b => b.brand === 'Chromium');"
    "   return c && !list.some(b => b.brand === 'Google Chrome')"
    "     ? list.map(b => ({brand: b.brand, version: b.version})).concat([{brand: 'Google Chrome', version: c.version}])"
    "     : list; };"
    " const brands = Object.freeze(add(real).map(b => Object.freeze(b)));"
    " Object.defineProperty(P, 'brands', {get: {get brands() { return brands; }}.__lookupGetter__('brands'),"
    "   configurable: true, enumerable: true});"
    " const high = P.getHighEntropyValues;"
    " if (high) P.getHighEntropyValues = {getHighEntropyValues(h) { return high.call(this, h).then(v => {"
    "   v.brands = add(v.brands || []); if (v.fullVersionList) v.fullVersionList = add(v.fullVersionList); return v; }); }"
    " }.getHighEntropyValues;"
    " const json = P.toJSON;"
    " if (json) P.toJSON = {toJSON() { const v = json.call(this); v.brands = add(v.brands || []); return v; }}.toJSON;"
    "})();";

// Chromium loads chrome://resources inside the page's process, so the resources NotArc replaces there are served here
// too: the dark-mode header logo of Chromium's pages (app/notarc_dark_mark.h).
class HelperResources : public CefResourceBundleHandler {
 public:
  bool GetLocalizedString(int, CefString&) override { return false; }
  bool GetDataResource(int resource_id, void*& data, size_t& data_size) override {
    if (resource_id != kNotArcDarkLogoResource) return false;
    data = const_cast<char*>(kNotArcDarkMarkSVG);
    data_size = sizeof(kNotArcDarkMarkSVG) - 1;
    return true;
  }
  bool GetDataResourceForScale(int resource_id, ScaleFactor, void*& data, size_t& data_size) override {
    return GetDataResource(resource_id, data, data_size);
  }

 private:
  IMPLEMENT_REFCOUNTING(HelperResources);
};

class HelperApp : public CefApp, public CefRenderProcessHandler {
 public:
  CefRefPtr<CefResourceBundleHandler> GetResourceBundleHandler() override { return resources_; }
  CefRefPtr<CefRenderProcessHandler> GetRenderProcessHandler() override { return this; }
  void OnContextCreated(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, CefRefPtr<CefV8Context> context) override {
    std::string url = frame->GetURL().ToString();
    if (url.rfind("https://", 0) != 0 && url.rfind("http://", 0) != 0) return;
    CefRefPtr<CefV8Value> result;
    CefRefPtr<CefV8Exception> exception;
    context->Eval(kChromeBrandJS, "", 0, result, exception);
  }

 private:
  CefRefPtr<CefResourceBundleHandler> resources_ = new HelperResources();
  IMPLEMENT_REFCOUNTING(HelperApp);
};

}  // namespace

int main(int argc, char* argv[]) {
  CefScopedLibraryLoader library_loader;
  if (!library_loader.LoadInHelper()) {
    return 1;
  }
  CefMainArgs main_args(argc, argv);
  CefRefPtr<CefApp> app = new HelperApp();
  return CefExecuteProcess(main_args, app, nullptr);
}
