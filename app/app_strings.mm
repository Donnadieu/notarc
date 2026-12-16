#include "app/app_strings.h"

#include "include/cef_pack_strings.h"
#include "include/cef_resource_bundle_handler.h"

bool NotArcLocalizedString(int string_id, std::string* out) {
  switch (string_id) {
    case IDS_HISTORY_HISTORY_MENU_ITEM:  // the History page's own menu: Arc 1.177 "$AppName$ history"
      *out = "NotArc history";
      return true;
    default:
      return false;
  }
}

namespace {

class Strings : public CefResourceBundleHandler {
 public:
  bool GetLocalizedString(int string_id, CefString& string) override {
    std::string s;
    if (!NotArcLocalizedString(string_id, &s)) return false;
    string = s;
    return true;
  }
  bool GetDataResource(int, void*&, size_t&) override { return false; }
  bool GetDataResourceForScale(int, ScaleFactor, void*&, size_t&) override { return false; }

 private:
  IMPLEMENT_REFCOUNTING(Strings);
};

class BrowserApp : public CefApp {
 public:
  CefRefPtr<CefResourceBundleHandler> GetResourceBundleHandler() override { return strings_; }

 private:
  CefRefPtr<CefResourceBundleHandler> strings_ = new Strings();
  IMPLEMENT_REFCOUNTING(BrowserApp);
};

}  // namespace

CefRefPtr<CefApp> NotArcBrowserApp() {
  static CefRefPtr<CefApp> app = new BrowserApp();
  return app;
}
