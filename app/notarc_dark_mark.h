// NotArc's mark for dark grounds (assets/brand/notarc-mark.svg, marigold) at 24 px, served in place of Chromium's dark
// logo (resources/images/chrome_logo_dark.svg, IDR_WEBUI_IMAGES_CHROME_LOGO_DARK_SVG): the header logo of Chromium's
// pages (History) in dark mode, where Arc shows its own mark. Shared by the app (app/app_strings.mm) and the helper
// (app/process_helper.cc): Chromium loads chrome://resources inside the page's own process, so both must serve it.
#pragma once

#include "include/cef_pack_resources.h"

inline constexpr int kNotArcDarkLogoResource = IDR_WEBUI_IMAGES_CHROME_LOGO_DARK_SVG;
inline constexpr char kNotArcDarkMarkSVG[] =
    "<svg width=\"24\" height=\"24\" viewBox=\"0 0 64 64\" fill=\"none\" xmlns=\"http://www.w3.org/2000/svg\">"
    "<path d=\"M10 22h40a4 4 0 0 1 4 4v18\" stroke=\"#FFC24B\" stroke-width=\"10\" stroke-linecap=\"round\""
    " stroke-linejoin=\"round\"/></svg>";
