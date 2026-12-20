#pragma once
#include <stddef.h>
#include <stdint.h>
#include <sys/epoll.h>
#include <sys/eventfd.h>
#include <sys/timerfd.h>
#include <sys/vfs.h>
#include <sys/uio.h>
#include <linux/magic.h>

#ifdef __cplusplus
extern "C" {
#endif

// One nonblocking syscall. Negative results are negated errno values.
// Receive transfers *count descriptors on success and none on failure.
// Send borrows the descriptors, including on partial success.
enum { WAYLAND_SOCKET_RIGHTS = 64 };
typedef struct { int32_t pid; uint32_t uid, gid; } WaylandPeer;
int wayland_socket_peer(int socket, WaylandPeer *peer);
int wayland_socket_accept(int listener);
int wayland_socket_lock(int fd);
int wayland_socket_receive(int socket, uint8_t *bytes, size_t size,
                           int *rights, size_t capacity, size_t *count);
int wayland_socket_send(int socket, const uint8_t *bytes, size_t size,
                        const int *rights, size_t count);

// Private SOCK_SEQPACKET channel. Each job transfers two descriptors.
// A packet with destination zero retires the named mapping without a reply.
typedef struct { uint32_t first, end; } WaylandShmBand;
// The destination's rows start destination_stride apart, at most the source's.
typedef struct {
    uint64_t source, destination;
    uint32_t offset, stride, destination_stride, row_bytes, height, count, measure;
    WaylandShmBand bands[32];
} WaylandShmRequest;
// Both processes use CLOCK_MONOTONIC. Only destination acknowledges a copy.
typedef struct {
    uint64_t destination, received_ns, finished_ns;
} WaylandShmReply;
uint64_t wayland_shm_now_ns(void);
int wayland_shm_start(int *pidfd);
void wayland_shm_stop(int pidfd);
int wayland_shm_storage(size_t size);
int wayland_shm_copy(int socket, WaylandShmRequest *job, const WaylandShmBand *bands,
                     int source, int destination, WaylandShmReply *reply);
void wayland_shm_drop(int socket, uint64_t token);
int wayland_shm_prepare(void);
int wayland_shm_take(WaylandShmRequest *job, int *source, int *destination,
                     WaylandShmReply *reply);
WaylandShmBand wayland_shm_band(const WaylandShmRequest *job, unsigned index);
int wayland_shm_finish(WaylandShmReply reply);

#ifdef __cplusplus
}
#endif
