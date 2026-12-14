#pragma once

// Borrowed from the pinned static Dispatch runtime. Only the main thread
// may drain the queue. Dispatch owns the event for the process lifetime.
#ifdef __cplusplus
extern "C" {
#endif
void *borrowMainQueueEvent(void);
void drainMainQueue(void);
#ifdef __cplusplus
}
#endif
