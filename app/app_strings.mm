#include "app/app_strings.h"

#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>

#include <cmath>
#include <mutex>
#include <vector>

#import <Cocoa/Cocoa.h>

#include "include/cef_pack_resources.h"
#include "include/cef_pack_strings.h"
#include "include/cef_resource_bundle.h"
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

// Chromium's product logo (theme resource IDR_PRODUCT_LOGO_32, chrome://theme/current-channel-logo: the logo beside
// page titles such as the History menu's, in light mode). Its id isn't in CEF's public headers: 14305 in CEF 156.0.7
// (third_party/cef); SELFTEST-HISTORYLOGO fails if a CEF update moves it. Arc ships its own mark there; in dark mode
// both show Chromium's white logo (resources/images/chrome_logo_dark.svg, the same file in Arc).
static const int kProductLogo32 = 14305;

// Chromium's dark logo (resources/images/chrome_logo_dark.svg, IDR_WEBUI_IMAGES_CHROME_LOGO_DARK_SVG): the header logo
// of Chromium's pages in dark mode, where Arc shows its own mark. NotArc's mark for dark grounds (assets/brand/
// notarc-mark.svg, marigold) at the same 24 px.
static const char kDarkMarkSVG[] =
    "<svg width=\"24\" height=\"24\" viewBox=\"0 0 64 64\" fill=\"none\" xmlns=\"http://www.w3.org/2000/svg\">"
    "<path d=\"M10 22h40a4 4 0 0 1 4 4v18\" stroke=\"#FFC24B\" stroke-width=\"10\" stroke-linecap=\"round\""
    " stroke-linejoin=\"round\"/></svg>";

// NotArc's mark for light grounds (assets/brand/notarc-mark-indigo.svg: "M10 22h40a4 4 0 0 1 4 4v18" on a 64 grid,
// stroke 10, round caps and joins, #120C39) as a PNG `px` pixels square.
static std::vector<uint8_t> MarkPNG(int px) {
  std::vector<uint8_t> out;
  CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef g = CGBitmapContextCreate(nullptr, px, px, 8, 0, rgb, kCGImageAlphaPremultipliedLast);
  CGColorSpaceRelease(rgb);
  if (!g) return out;
  CGFloat s = px / 64.0;
  CGContextTranslateCTM(g, 0, px);
  CGContextScaleCTM(g, s, -s);  // SVG coordinates: y down
  CGContextSetRGBStrokeColor(g, 0x12 / 255.0, 0x0C / 255.0, 0x39 / 255.0, 1);
  CGContextSetLineWidth(g, 10);
  CGContextSetLineCap(g, kCGLineCapRound);
  CGContextSetLineJoin(g, kCGLineJoinRound);
  CGContextMoveToPoint(g, 10, 22);
  CGContextAddLineToPoint(g, 50, 22);
  CGContextAddArc(g, 50, 26, 4, -M_PI_2, 0, false);
  CGContextAddLineToPoint(g, 54, 44);
  CGContextStrokePath(g);
  CGImageRef img = CGBitmapContextCreateImage(g);
  CGContextRelease(g);
  if (!img) return out;
  CFMutableDataRef data = CFDataCreateMutable(nullptr, 0);
  CGImageDestinationRef dst = CGImageDestinationCreateWithData(data, CFSTR("public.png"), 1, nullptr);
  if (dst) {
    CGImageDestinationAddImage(dst, img, nullptr);
    if (CGImageDestinationFinalize(dst)) {
      const uint8_t* b = CFDataGetBytePtr(data);
      out.assign(b, b + CFDataGetLength(data));
    }
    CFRelease(dst);
  }
  CFRelease(data);
  CGImageRelease(img);
  return out;
}

bool NotArcDataResource(int resource_id, float scale, const void** data, size_t* size) {
  if (resource_id == IDR_WEBUI_IMAGES_CHROME_LOGO_DARK_SVG) {
    *data = kDarkMarkSVG;
    *size = sizeof(kDarkMarkSVG) - 1;
    return true;
  }
  if (resource_id != kProductLogo32) return false;
  static std::once_flag once;
  static std::vector<uint8_t> x1, x2;  // made once, kept for the app's life (CEF holds the pointer)
  std::call_once(once, [] {
    x1 = MarkPNG(32);
    x2 = MarkPNG(64);
  });
  const std::vector<uint8_t>& png = scale > 1.5f ? x2 : x1;
  if (png.empty()) return false;
  *data = png.data();
  *size = png.size();
  return true;
}

std::string NotArcChromePageScript(const std::string& url) {
  if (url.rfind("chrome://history", 0) != 0) return "";
  // Capture phase on the window runs before the link's own handler (inside history-app's shadow roots).
  return "(() => { if (window.__notarcHistoryLinks) return; window.__notarcHistoryLinks = 1;"
         " window.addEventListener('click', e => {"
         "  const a = e.composedPath().find(n => n.id === 'clear-browsing-data');"
         "  if (!a || a.hasAttribute('disabled')) return;"
         "  e.preventDefault(); e.stopImmediatePropagation(); window.open(a.href, '_blank');"
         " }, true); })()";
}

// Chromium's history favicon (theme resource IDR_HISTORY_FAVICON, 16 px in chrome_100_percent.pak, 32 px in 200%).
// Not in CEF's public headers either: 350 in CEF 156.0.7, the same id in Arc 1.177; SELFTEST-HISTORYLOOK fails if it
// moves.
static const int kHistoryFavicon = 350;

static NSBitmapImageRep* PNGRep(const void* data, size_t size) {
  if (!data || !size) return nil;
  return [NSBitmapImageRep imageRepWithData:[NSData dataWithBytes:data length:size]];
}

NSImage* NotArcChromePageIcon(NSString* url) {
  NSString* u = url.lowercaseString;
  if (![u hasPrefix:@"chrome://history"] && ![u hasPrefix:@"arc://history"]) return nil;
  static NSImage* icon;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    CefRefPtr<CefResourceBundle> bundle = CefResourceBundle::GetGlobal();
    if (!bundle) return;
    NSImage* img = [[NSImage alloc] initWithSize:NSMakeSize(16, 16)];
    CefRefPtr<CefBinaryValue> one = bundle->GetDataResourceForScale(kHistoryFavicon, SCALE_FACTOR_100P);
    if (NSBitmapImageRep* r = one ? PNGRep(one->GetRawData(), one->GetSize()) : nil) {
      r.size = NSMakeSize(16, 16);
      [img addRepresentation:r];
    }
    // CEF 156 hands Chromium's own scale numbers through (its 200% is 2, CEF's SCALE_FACTOR_125P): try both.
    for (cef_scale_factor_t f : {SCALE_FACTOR_200P, SCALE_FACTOR_125P}) {
      CefRefPtr<CefBinaryValue> two = bundle->GetDataResourceForScale(kHistoryFavicon, f);
      NSBitmapImageRep* r = two ? PNGRep(two->GetRawData(), two->GetSize()) : nil;
      if (r.pixelsWide == 32) {
        r.size = NSMakeSize(16, 16);
        [img addRepresentation:r];
        break;
      }
    }
    if (img.representations.count) icon = img;
  });
  return icon;
}

NSString* NotArcDisplayURL(NSString* url) {
  if (![url.lowercaseString hasPrefix:@"chrome://"]) return url;
  return [@"arc://" stringByAppendingString:[url substringFromIndex:9]];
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
  bool GetDataResource(int resource_id, void*& data, size_t& data_size) override {
    const void* d = nullptr;
    if (!NotArcDataResource(resource_id, 1, &d, &data_size)) return false;
    data = const_cast<void*>(d);
    return true;
  }
  bool GetDataResourceForScale(int resource_id, ScaleFactor scale, void*& data, size_t& data_size) override {
    const void* d = nullptr;
    // Any scale above 100% gets the 2x mark: CEF 156 passes Chromium's own scale numbers through (its 200% arrives as
    // SCALE_FACTOR_125P), so don't match SCALE_FACTOR_200P exactly.
    float f = scale > SCALE_FACTOR_100P ? 2 : 1;
    if (!NotArcDataResource(resource_id, f, &d, &data_size)) return false;
    data = const_cast<void*>(d);
    return true;
  }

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
