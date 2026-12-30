#pragma once
#ifdef __APPLE__
#include "hidapi.h"

// pending belongs to this handle. Access only under the HIDAPI report mutex.
void deckmini_interrupt_wait(hid_device *dev, int *pending);
int deckmini_wait_for_input(hid_device *dev, int *pending, int timeout_ms);
#endif
