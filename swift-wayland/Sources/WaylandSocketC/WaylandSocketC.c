#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include <sys/file.h>
#include "WaylandSocketC.h"
#include <errno.h>
#include <limits.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

union control_buffer {
    struct cmsghdr alignment;
    unsigned char data[CMSG_SPACE(WAYLAND_SOCKET_RIGHTS * sizeof(int))];
};

int wayland_socket_receive(int socket, uint8_t *bytes, size_t size,
                           int *rights, size_t capacity, size_t *count) {
    *count = 0;
    if (!size || size > INT_MAX || capacity > WAYLAND_SOCKET_RIGHTS)
        return -EINVAL;
    union control_buffer control;
    struct iovec io = {bytes, size};
    struct msghdr message = {
        .msg_iov = &io, .msg_iovlen = 1,
        .msg_control = control.data,
        .msg_controllen = capacity ? CMSG_SPACE(capacity * sizeof(int)) : 0,
    };
    ssize_t result = recvmsg(socket, &message, MSG_DONTWAIT | MSG_CMSG_CLOEXEC);
    if (result < 0) return -errno;
    int invalid = message.msg_flags & (MSG_CTRUNC | MSG_TRUNC);
    // The kernel constructs these records. Walk even a truncated reply to
    // reclaim all installed rights. Alignment padding can admit an extra fd.
    for (struct cmsghdr *c = CMSG_FIRSTHDR(&message); c;
         c = CMSG_NXTHDR(&message, c)) {
        if (c->cmsg_len < CMSG_LEN(0) ||
            c->cmsg_len > message.msg_controllen - ((unsigned char *)c - control.data)) {
            invalid = 1;
            break;
        }
        if (c->cmsg_level != SOL_SOCKET || c->cmsg_type != SCM_RIGHTS) {
            invalid = 1;
            continue;
        }
        size_t length = c->cmsg_len - CMSG_LEN(0);
        if (length % sizeof(int)) invalid = 1;
        for (size_t i = 0; i < length / sizeof(int); ++i) {
            int fd;
            memcpy(&fd, CMSG_DATA(c) + i * sizeof(int), sizeof(fd));
            if (*count < capacity) rights[(*count)++] = fd;
            else {
                close(fd);
                invalid = 1;
            }
        }
    }
    if (invalid || !result) {
        while (*count) close(rights[--*count]);
        if (invalid) return -EMSGSIZE;
    }
    return (int)result;
}

int wayland_socket_send(int socket, const uint8_t *bytes, size_t size,
                        const int *rights, size_t count) {
    if (!size || size > INT_MAX || count > WAYLAND_SOCKET_RIGHTS)
        return -EINVAL;
    struct iovec io = {(void *)bytes, size};
    struct msghdr message = {.msg_iov = &io, .msg_iovlen = 1};
    union control_buffer control = {0};
    if (count) {
        message.msg_control = control.data;
        message.msg_controllen = CMSG_SPACE(count * sizeof(int));
        struct cmsghdr *c = CMSG_FIRSTHDR(&message);
        c->cmsg_level = SOL_SOCKET;
        c->cmsg_type = SCM_RIGHTS;
        c->cmsg_len = CMSG_LEN(count * sizeof(int));
        memcpy(CMSG_DATA(c), rights, count * sizeof(int));
    }
    ssize_t result = sendmsg(socket, &message, MSG_DONTWAIT | MSG_NOSIGNAL);
    return result < 0 ? -errno : (int)result;
}

// GNU socket declarations are unavailable in the Swift Glibc overlay.
int wayland_socket_peer(int socket, WaylandPeer *peer) {
    struct sockaddr_storage address;
    socklen_t address_length = sizeof(address);
    int type;
    socklen_t type_length = sizeof(type);
    if (getpeername(socket, (struct sockaddr *)&address, &address_length) < 0 ||
        getsockopt(socket, SOL_SOCKET, SO_TYPE, &type, &type_length) < 0)
        return -errno;
    if (address.ss_family != AF_UNIX || type != SOCK_STREAM) return -EINVAL;
    struct ucred credentials;
    socklen_t length = sizeof(credentials);
    if (getsockopt(socket, SOL_SOCKET, SO_PEERCRED, &credentials, &length) < 0)
        return -errno;
    if (length != sizeof(credentials)) return -EINVAL;
    *peer = (WaylandPeer){credentials.pid, credentials.uid, credentials.gid};
    return 0;
}

int wayland_socket_accept(int listener) {
    int fd = accept4(listener, NULL, NULL, SOCK_NONBLOCK | SOCK_CLOEXEC);
    return fd < 0 ? -errno : fd;
}

int wayland_socket_lock(int fd) {
    return flock(fd, LOCK_EX | LOCK_NB);
}
