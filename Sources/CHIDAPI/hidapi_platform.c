// Compiles exactly one vendored HIDAPI backend for the current platform.
// HIDAPI 0.15.0 pre-release (commit d101e5c7e4), used under its BSD-style license (see LICENSE-bsd.txt).
#if defined(__APPLE__)
#include "mac/hid.c"
#include "deckmini_wait.h"

// HIDAPI's macOS backend already signals this condition for input and
// disconnection. Share its wait, leaving all device I/O on DeckDeviceService.
// Recheck these private fields when updating the vendored backend.
void deckmini_interrupt_wait(hid_device *dev, int *pending)
{
    pthread_mutex_lock(&dev->mutex);
    *pending = 1; // Also covers an update between flushing and entering the wait.
    pthread_cond_signal(&dev->condition);
    pthread_mutex_unlock(&dev->mutex);
}

int deckmini_wait_for_input(hid_device *dev, int *pending, int timeout_ms)
{
    int result = 0;
    pthread_mutex_lock(&dev->mutex);
    if (!*pending && !dev->input_reports && !dev->disconnected && !dev->shutdown_thread && timeout_ms > 0) {
        const struct timespec interval = { timeout_ms / 1000, (timeout_ms % 1000) * 1000000L };
        result = pthread_cond_timedwait_relative_np(&dev->condition, &dev->mutex, &interval);
    }
    *pending = 0;
    pthread_mutex_unlock(&dev->mutex);
    // A spurious wakeup is harmless. The caller polls HIDAPI without blocking.
    return result == ETIMEDOUT ? 0 : result;
}
#elif defined(__linux__)
#include "linux/hid.c"
#else
#error "DeckMini: unsupported platform for HIDAPI"
#endif
