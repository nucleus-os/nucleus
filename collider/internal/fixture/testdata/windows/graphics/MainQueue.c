#include "MainQueue.h"
#include <dispatch/private.h>

void *borrowMainQueueEvent(void) {
  return _dispatch_get_main_queue_handle_4CF();
}

void drainMainQueue(void) { _dispatch_main_queue_callback_4CF(NULL); }
