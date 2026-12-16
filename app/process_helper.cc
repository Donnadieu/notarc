// Entry point for CEF sub-processes (renderer, GPU, utility).
#include "app/notarc_dark_mark.h"
#include "include/cef_app.h"
#include "include/cef_resource_bundle_handler.h"
#include "include/wrapper/cef_library_loader.h"

namespace {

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

class HelperApp : public CefApp {
 public:
  CefRefPtr<CefResourceBundleHandler> GetResourceBundleHandler() override { return resources_; }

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
