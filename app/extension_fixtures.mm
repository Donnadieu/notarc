#import "app/extension_fixtures.h"

#import "app/extensions.h"

static NSData* TestExtensionIconPNG(void) {  // a 16 px blue square: the fixture's own toolbar icon (V69)
  NSBitmapImageRep* rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                                  pixelsWide:16
                                                                  pixelsHigh:16
                                                               bitsPerSample:8
                                                             samplesPerPixel:4
                                                                    hasAlpha:YES
                                                                    isPlanar:NO
                                                              colorSpaceName:NSDeviceRGBColorSpace
                                                                 bytesPerRow:0
                                                                bitsPerPixel:0];
  for (int y = 0; y < 16; ++y)
    for (int x = 0; x < 16; ++x) [rep setColor:[NSColor colorWithDeviceRed:0.2 green:0.4 blue:0.9 alpha:1] atX:x y:y];
  return [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
}

NSDictionary<NSString*, NSData*>* TestExtensionFiles(NSString* name, int manifestVersion) {
  NSString* manifest = [NSString
      stringWithFormat:@"{\"manifest_version\":%d,\"name\":\"%@\",\"version\":\"1.2\",\"icons\":{\"16\":\"icon.png\"},"
                       @"\"action\":{\"default_popup\":\"popup.html\"},\"options_page\":\"options.html\"}",
                       manifestVersion, name];
  return @{
    @"manifest.json" : [manifest dataUsingEncoding:NSUTF8StringEncoding],
    @"icon.png" : TestExtensionIconPNG(),
    @"popup.html" :
        [@"<!doctype html><title>NotArc Extension Popup</title><div style=\"width:240px;height:120px\">popup</div>"
            dataUsingEncoding:NSUTF8StringEncoding],
    @"options.html" : [@"<!doctype html><title>NotArc Extension Options</title><p>options</p>"
        dataUsingEncoding:NSUTF8StringEncoding],
  };
}

NSString* InstallSelfTestExtension(NSString* dir) {
  [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
  NSString* extID = nil;
  NSData* crx = BuildTestCRX(TestExtensionFiles(@"NotArc Test Extension", 3), &extID);
  return crx && InstallExtensionCRX(crx, extID, dir, nil) ? extID : nil;
}

NSString* const kInstallProbeTitle = @"NotArc Install Probe";

// A public key made for this probe only (its private half was never kept): ID bcpobpmjimdmdppmalmcobkgafjmncie.
static NSString* const kInstallProbeKey =
    @"MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA8l5KK2VMhxkHTpEHAEr+4bp6H7zMvB6pYAAF+ANkngmhDm/NSJP7/aR/"
    @"JzavtKi0P7tbxh/5Cx2X/"
    @"T6ch2SdcBB4H38B4NonO6dTx+5fNbEXUBloVyw/CjskvJj2/ybfkl2LgKy4Zo/QCgT5Ah6m7+xXn4y7HLGUIwJIcZ2ra3URZJJz/"
    @"iO57Q1cMqvbfx2amt2xmw0mGVrW"
    @"KyHAlGy0IocYPh2oczSRwoxvWI4aDpYPP9ARPz+lmAo/XqPBNQfWM01lrggD8oCNBm4sGm6Jnr6dIA2nFxlEnGUNzxyj5eX66+IRAw8/BznrIM/"
    @"OcWYS5RxEkCS75NEOVGBFYly0NwIDAQAB";

void InstallRelaunchProbeExtension(NSString* dir) {
  NSData* spki = [[NSData alloc] initWithBase64EncodedString:kInstallProbeKey options:0];
  NSString* root = [dir stringByAppendingPathComponent:ExtensionIDForPublicKey(spki)];
  NSFileManager* fm = NSFileManager.defaultManager;
  [fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];
  NSDictionary* manifest = @{
    @"manifest_version" : @3,
    @"name" : kInstallProbeTitle,
    @"version" : @"1.0",
    @"key" : kInstallProbeKey,
    @"background" : @{@"service_worker" : @"sw.js"},
  };
  NSDictionary<NSString*, NSString*>* files = @{
    @"sw.js" : @"chrome.runtime.onInstalled.addListener(() => chrome.tabs.create({url: "
               @"chrome.runtime.getURL('installed.html')}));",
    @"installed.html" :
        [NSString stringWithFormat:@"<!doctype html><title>%@</title><p>installed</p>", kInstallProbeTitle],
  };
  [[NSJSONSerialization dataWithJSONObject:manifest options:0
                                     error:nil] writeToFile:[root stringByAppendingPathComponent:@"manifest.json"]
                                                 atomically:YES];
  for (NSString* name in files)
    [files[name] writeToFile:[root stringByAppendingPathComponent:name]
                  atomically:YES
                    encoding:NSUTF8StringEncoding
                       error:nil];
}

NSArray<NSWindow*>* InstallProbeWindows(void) {
  NSMutableArray<NSWindow*>* out = [NSMutableArray array];
  for (NSWindow* w in NSApp.windows)
    if (w.isVisible && [w.title containsString:kInstallProbeTitle]) [out addObject:w];
  return out;
}
