// Compiles exactly one vendored HIDAPI backend for the current platform.
// HIDAPI 0.15.0, used under its BSD-style license (see LICENSE-bsd.txt).
#if defined(__APPLE__)
#include "mac/hid.c"
#elif defined(__linux__)
#include "linux/hid.c"
#else
#error "DeckMini: unsupported platform for HIDAPI"
#endif
