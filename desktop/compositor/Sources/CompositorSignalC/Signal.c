#include "CompositorSignalC.h" /* private render-server signal facade */

#include <pthread.h>
#include <signal.h>
#include <sys/signalfd.h>
#include <unistd.h>

int bitmeadow_compositor_create_exit_signal_fd(void) {
  sigset_t mask;
  /* The compositor writes to peers that can go away first: the X server, and
   * the pipe of a clipboard transfer. Such a write fails with EPIPE; it never
   * ends the process. */
  if (signal(SIGPIPE, SIG_IGN) == SIG_ERR) {
    return -1;
  }
  if (sigemptyset(&mask) != 0 || sigaddset(&mask, SIGINT) != 0 ||
      sigaddset(&mask, SIGTERM) != 0 ||
      pthread_sigmask(SIG_BLOCK, &mask, NULL) != 0) {
    return -1;
  }
  return signalfd(-1, &mask, SFD_CLOEXEC | SFD_NONBLOCK);
}

int bitmeadow_compositor_consume_exit_signal(int fd) {
  struct signalfd_siginfo info;
  return read(fd, &info, sizeof(info)) == sizeof(info) ? (int)info.ssi_signo : -1;
}
