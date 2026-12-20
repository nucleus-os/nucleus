// What the Windows host's message loop reads of Dispatch. The main queue
// signals an event when work arrives for the main thread, and the thread
// that owns the loop runs that work. Dispatch exports both for a run loop
// that is not its own, as Foundation's is.
#ifndef WINDOWS_HOST_C_H
#define WINDOWS_HOST_C_H

#include <windows.h>

#ifdef __cplusplus
extern "C" {
#endif

/// The event the main queue signals when it holds work.
HANDLE _dispatch_get_main_queue_handle_4CF(void);

/// Run the work the main queue holds.
void _dispatch_main_queue_callback_4CF(void *message);

/// The program's own module, which registers its window class.
HINSTANCE nucleus_windows_instance(void);

#ifdef __cplusplus
}
#endif

#endif
