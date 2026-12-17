#ifndef IPC_TRANSPORT_C_H
#define IPC_TRANSPORT_C_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

struct nucleus_ipc_peer_credentials {
    int32_t pid;
    uint32_t uid;
    uint32_t gid;
};

int nucleus_ipc_socket_pair(int output_fds[2]);
int nucleus_ipc_listen(const char *path, uint32_t mode);
int nucleus_ipc_accept(int listener_fd);
int nucleus_ipc_connect(const char *path);
int nucleus_ipc_peer_credentials(
    int socket_fd,
    struct nucleus_ipc_peer_credentials *output);
int nucleus_ipc_send(
    int socket_fd,
    const void *bytes,
    size_t byte_count,
    const int *fds,
    size_t fd_count);
int nucleus_ipc_receive(
    int socket_fd,
    void *bytes,
    size_t byte_capacity,
    int *fds,
    size_t fd_capacity,
    size_t *output_fd_count);

/* An anonymous file in memory, closed on exec: memfd_create(2). */
int nucleus_ipc_memfd(const char *name);

/* Writable shared storage whose extent is fixed before either peer maps it. */
int nucleus_ipc_fixed_memfd(const char *name, int64_t bytes);
int nucleus_ipc_has_fixed_size(int fd);

/* A 32-bit word in memory shared between processes, read with acquire and
 * written with release ordering: what one process wrote before a release
 * store is visible to another after the acquire load that sees it. */
uint32_t nucleus_ipc_load_acquire_u32(const uint32_t *address);
void nucleus_ipc_store_release_u32(uint32_t *address, uint32_t value);

#ifdef __cplusplus
}
#endif

#endif
