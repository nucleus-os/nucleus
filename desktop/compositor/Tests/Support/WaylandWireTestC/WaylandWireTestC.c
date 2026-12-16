#include "WaylandWireTestC.h"

#include <errno.h>
#include <stdint.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <unistd.h>

enum { max_passed_fds = 28 };

int swift_wayland_test_send_fds(
    int socket_fd, const void *bytes, size_t byte_count,
    const int *passed_fds, size_t fd_count) {
    if (socket_fd < 0 || bytes == NULL || byte_count == 0 || passed_fds == NULL
        || fd_count == 0 || fd_count > max_passed_fds) {
        return EINVAL;
    }
    for (size_t index = 0; index < fd_count; index++) {
        if (passed_fds[index] < 0) return EINVAL;
    }

    _Alignas(struct cmsghdr) char control[CMSG_SPACE(sizeof(int) * max_passed_fds)];
    memset(control, 0, sizeof(control));

    struct iovec iov = {
        .iov_base = (void *)bytes,
        .iov_len = byte_count,
    };
    struct msghdr message;
    memset(&message, 0, sizeof(message));
    message.msg_iov = &iov;
    message.msg_iovlen = 1;
    message.msg_control = control;
    message.msg_controllen = CMSG_SPACE(sizeof(int) * fd_count);

    struct cmsghdr *header = CMSG_FIRSTHDR(&message);
    if (header == NULL) return EINVAL;
    header->cmsg_level = SOL_SOCKET;
    header->cmsg_type = SCM_RIGHTS;
    header->cmsg_len = CMSG_LEN(sizeof(int) * fd_count);
    memcpy(CMSG_DATA(header), passed_fds, sizeof(int) * fd_count);

    ssize_t sent;
    do {
        sent = sendmsg(socket_fd, &message, MSG_NOSIGNAL);
    } while (sent < 0 && errno == EINTR);
    if (sent < 0) return errno;

    const uint8_t *remaining = (const uint8_t *)bytes + (size_t)sent;
    size_t remaining_count = byte_count - (size_t)sent;
    while (remaining_count > 0) {
        ssize_t n;
        do {
            n = send(socket_fd, remaining, remaining_count, MSG_NOSIGNAL);
        } while (n < 0 && errno == EINTR);
        if (n < 0) return errno;
        if (n == 0) return EIO;
        remaining += (size_t)n;
        remaining_count -= (size_t)n;
    }
    return 0;
}

// recvmsg returns rights independently of frame boundaries. Transfer all
// received rights together or close them all, including on MSG_CTRUNC.
int swift_wayland_test_receive(
    int socket_fd, void *bytes, size_t capacity, size_t *byte_count,
    int *fds, size_t fd_capacity, size_t *fd_count) {
    _Alignas(struct cmsghdr) char control[CMSG_SPACE(max_passed_fds * sizeof(int))];
    struct iovec iov = { .iov_base = bytes, .iov_len = capacity };
    struct msghdr message = {
        .msg_iov = &iov, .msg_iovlen = 1,
        .msg_control = control, .msg_controllen = sizeof(control)
    };
    ssize_t n;
    do {
        n = recvmsg(socket_fd, &message, MSG_CMSG_CLOEXEC | MSG_DONTWAIT);
    } while (n < 0 && errno == EINTR);
    if (n < 0) return errno;
    *byte_count = (size_t)n;
    *fd_count = 0;
    int error = (message.msg_flags & MSG_CTRUNC) ? EMSGSIZE : 0;
    for (struct cmsghdr *c = CMSG_FIRSTHDR(&message); c;
         c = CMSG_NXTHDR(&message, c)) {
        if (c->cmsg_level != SOL_SOCKET || c->cmsg_type != SCM_RIGHTS) continue;
        size_t count = (c->cmsg_len - CMSG_LEN(0)) / sizeof(int);
        for (size_t i = 0; i < count; i++) {
            int fd;
            memcpy(&fd, CMSG_DATA(c) + i * sizeof(int), sizeof(fd));
            if (*fd_count == fd_capacity) {
                close(fd);
                error = EMSGSIZE;
            } else {
                fds[(*fd_count)++] = fd;
            }
        }
    }
    if (error) {
        while (*fd_count) close(fds[--(*fd_count)]);
    }
    return error;
}
