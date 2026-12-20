#ifndef THREAD_HOLD_C_H
#define THREAD_HOLD_C_H

#include <sys/types.h>

#ifdef __cplusplus
extern "C" {
#endif

// Stops `thread` of `process` if it is asleep in ppoll, where it runs none of
// its own code and so holds no lock. Every other thread goes on. Returns 1
// once it is stopped, 0 when it was busy and goes on, or a negative errno.
//
// The calling thread traces the stopped one. It alone can let it go, and the
// kernel does so when the calling thread ends. The kernel allows this for a
// descendant of the calling process.
int nucleus_hold_idle_thread(pid_t process, pid_t thread);

// Lets a thread go that this thread holds.
void nucleus_release_thread(pid_t thread);

#ifdef __cplusplus
}
#endif

#endif
