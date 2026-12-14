#define _GNU_SOURCE
#include "WaylandWireOracleC.h"
#include "WaylandWireTestC.h"
#include <sys/mman.h>
#include <sys/socket.h>
#include <unistd.h>
#include <wayland-server-core.h>

// A synthetic interface lets libwayland decode and marshal every XML layout
// without requiring a compositor implementation of the extension.
enum { limit = 28 };

static int echo(const void *implementation, void *target, uint32_t opcode,
                const struct wl_message *message, union wl_argument *args) {
    const struct wl_interface *interface = implementation;
    struct wl_client *client = wl_resource_get_client(target);
    int fds[limit];
    size_t count = 0, index = 0;
    int valid = 1;
    for (const char *c = message->signature; *c; ++c) {
        if (*c == '?') continue;
        if (*c == 'n') {
            struct wl_resource *created = wl_resource_create(client, interface, 1, args[index].n);
            args[index].o = (struct wl_object *)created;
            if (!created) valid = 0;
        }
        if (*c == 'h') fds[count++] = args[index].h;
        ++index;
    }
    if (valid) wl_resource_post_event_array(target, opcode, args);
    for (size_t i = 0; i < count; ++i) close(fds[i]);
    return valid ? 0 : -1;
}

int wayland_wire_echo(const char *signature, const uint8_t *request, size_t length,
                      size_t rights, uint8_t *reply, size_t capacity) {
    const struct wl_interface *types[limit] = {0};
    struct wl_message message = {"echo", signature, types};
    struct wl_interface interface = {"wire_fixture", 1, 1, &message, 1, &message};
    size_t index = 0;
    for (const char *c = signature; *c; ++c) {
        if (*c == '?') continue;
        if (index >= limit) return -1;
        if (*c == 'n' || *c == 'o') types[index] = &interface;
        ++index;
    }
    if (rights > limit) return -1;
    int sockets[2];
    if (socketpair(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0, sockets)) return -1;
    int result = -1, fds[limit];
    size_t opened = 0, received = 0, bytes = 0;
    struct wl_display *display = wl_display_create();
    if (!display) goto done;
    struct wl_client *client = wl_client_create(display, sockets[0]);
    if (!client) goto done;
    sockets[0] = -1;
    for (uint32_t id = 2; id <= 7; ++id) {
        struct wl_resource *resource = wl_resource_create(client, &interface, 1, id);
        if (!resource) goto done;
        wl_resource_set_dispatcher(resource, echo, &interface, NULL, NULL);
    }
    for (size_t i = 0; i < rights; ++i) {
        int fd = memfd_create("wire-ordinal", MFD_CLOEXEC);
        if (fd < 0) goto done;
        fds[opened++] = fd;
        if (write(fd, &i, sizeof i) != sizeof i) goto done;
    }
    if (rights) {
        if (swift_wayland_test_send_fds(sockets[1], request, length, fds, rights)) goto done;
    } else if (send(sockets[1], request, length, MSG_NOSIGNAL) != (ssize_t)length) goto done;
    while (opened) close(fds[--opened]);
    if (wl_event_loop_dispatch(wl_display_get_event_loop(display), 0) < 0) goto done;
    wl_display_flush_clients(display);
    if (swift_wayland_test_receive(sockets[1], reply, capacity, &bytes, fds, limit, &received)) goto done;
    opened = received;
    if (received != rights || bytes != length) goto done;
    for (size_t i = 0; i < received; ++i) {
        size_t marker;
        if (pread(fds[i], &marker, sizeof marker, 0) != sizeof marker || marker != i) goto done;
    }
    result = 0;
done:
    while (opened) close(fds[--opened]);
    if (display) {
        wl_display_destroy_clients(display);
        wl_display_destroy(display);
    }
    if (sockets[0] >= 0) close(sockets[0]);
    close(sockets[1]);
    return result;
}
