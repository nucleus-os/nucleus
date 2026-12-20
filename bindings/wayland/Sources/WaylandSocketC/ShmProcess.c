#define _GNU_SOURCE
#include "WaylandSocketC.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/pidfd.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

enum { channel = 3 };

// Start from a clean image even when the compositor has graphics threads.
// Collider installs the helper beside its consumer. Do not search PATH or
// leave client sockets, DRM devices or the session bus in the child.
int wayland_shm_start(int *pidfd) {
    char path[PATH_MAX];
    ssize_t n = readlink("/proc/self/exe", path, sizeof(path));
    if (n <= 0 || (size_t)n >= sizeof(path)) return -1;
    path[n] = 0;
    char *name = strrchr(path, '/');
    if (!name || name - path + sizeof("/WaylandShmWorker") > sizeof(path)) return -1;
    strcpy(name, "/WaylandShmWorker");
    int pair[2];
    if (socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, pair)) return -1;
    posix_spawn_file_actions_t actions;
    int error = posix_spawn_file_actions_init(&actions);
    if (!error) {
        char *argv[] = {path, NULL};
        error = posix_spawn_file_actions_adddup2(&actions, pair[1], channel);
        if (!error) error = posix_spawn_file_actions_addclosefrom_np(&actions, channel + 1);
        if (!error) error = pidfd_spawn(pidfd, path, &actions, NULL, argv, environ);
        posix_spawn_file_actions_destroy(&actions);
    }
    close(pair[1]);
    if (error) {
        close(pair[0]);
        return -1;
    }
    return pair[0];
}

// The calling storage thread owns the child. Even on timeout it cannot
// return the destination to the cache until the last writer is dead.
void wayland_shm_stop(int pidfd) {
    pidfd_send_signal(pidfd, SIGKILL, NULL, 0);
    siginfo_t info;
    while (waitid(P_PIDFD, pidfd, &info, WEXITED) && errno == EINTR) {}
    close(pidfd);
}

int wayland_shm_storage(size_t size) {
    int fd = memfd_create("wayland-snapshot", MFD_CLOEXEC | MFD_ALLOW_SEALING);
    if (fd < 0) return -1;
    if (ftruncate(fd, size) || fcntl(fd, F_ADD_SEALS, F_SEAL_GROW | F_SEAL_SHRINK | F_SEAL_SEAL)) {
        close(fd);
        return -1;
    }
    return fd;
}

static int post(int socket, const WaylandShmRequest *job, const int *rights, size_t count) {
    int n;
    do {
        n = wayland_socket_send(socket, (const uint8_t *)job, sizeof(*job), rights, count);
    } while (n == -EINTR);
    return n == sizeof(*job);
}

void wayland_shm_drop(int socket, uint64_t token) {
    WaylandShmRequest job = {.source = token};
    if (!post(socket, &job, NULL, 0)) shutdown(socket, SHUT_RDWR);
}

int wayland_shm_copy(int socket, WaylandShmRequest *job, const WaylandShmBand *bands,
                     int source, int destination, WaylandShmReply *reply) {
    if (job->count > 32) return 0;
    if (job->count) memcpy(job->bands, bands, job->count * sizeof(*bands));
    int rights[] = {source, destination};
    if (!post(socket, job, rights, 2)) return 0;
    struct pollfd event = {.fd = socket, .events = POLLIN};
    int ready;
    do { ready = poll(&event, 1, 5000); } while (ready < 0 && errno == EINTR);
    if (ready != 1) return 0;
    ssize_t n;
    do { n = recv(socket, reply, sizeof(*reply), MSG_TRUNC | MSG_DONTWAIT); }
    while (n < 0 && errno == EINTR);
    return n == sizeof(*reply) && reply->destination == job->destination;
}

// Only the dedicated copier receives SIGBUS. Never resume a faulting
// instruction, unwind through Swift, or acknowledge a partial image.
static void bus_error(int sig) { _exit(128 + sig); }

int wayland_shm_prepare(void) {
    struct sigaction action = {.sa_handler = bus_error};
    sigemptyset(&action.sa_mask);
    sigset_t mask;
    sigemptyset(&mask);
    sigaddset(&mask, SIGBUS);
    return !sigaction(SIGBUS, &action, NULL) && !sigprocmask(SIG_UNBLOCK, &mask, NULL);
}

uint64_t wayland_shm_now_ns(void) {
    struct timespec now;
    if (clock_gettime(CLOCK_MONOTONIC, &now)) return 0;
    return (uint64_t)now.tv_sec * 1000000000 + now.tv_nsec;
}

int wayland_shm_take(WaylandShmRequest *job, int *source, int *destination,
                     WaylandShmReply *reply) {
    struct pollfd event = {.fd = channel, .events = POLLIN};
    int rights[2], n;
    size_t count;
    do {
        int ready = poll(&event, 1, -1);
        if (ready < 0 && errno == EINTR) continue;
        if (ready != 1) return 0;
        n = wayland_socket_receive(channel, (uint8_t *)job, sizeof(*job), rights, 2, &count);
        if (n != -EINTR) break;
    } while (1);
    if (n != sizeof(*job) || count != (job->destination ? 2 : 0) || job->count > 32) return 0;
    if (count) {
        *reply = (WaylandShmReply){
            .destination = job->destination,
            .received_ns = job->measure ? wayland_shm_now_ns() : 0,
        };
        *source = rights[0];
        *destination = rights[1];
    }
    return 1;
}

WaylandShmBand wayland_shm_band(const WaylandShmRequest *job, unsigned index) {
    return job->bands[index];
}

int wayland_shm_finish(WaylandShmReply reply) {
    if (reply.received_ns) reply.finished_ns = wayland_shm_now_ns();
    ssize_t n;
    do { n = send(channel, &reply, sizeof(reply), MSG_NOSIGNAL); }
    while (n < 0 && errno == EINTR);
    return n == sizeof(reply);
}
