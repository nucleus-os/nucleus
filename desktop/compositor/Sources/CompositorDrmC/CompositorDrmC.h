/*
 * CompositorDrmC: the compositor's KMS, GBM, and EDID system headers.
 * Swift consumes the upstream `drmMode*` resource, property, atomic,
 * framebuffer, and event APIs, the GBM device and buffer-object API, and
 * libdisplay-info directly through the headers imported here. It adds
 * `static inline` façades only where the Swift importer cannot reach: libdrm's
 * event dispatch through bare C callbacks, and descriptor polls. The generic
 * device, syncobj, and sync_file layer every GPU process shares is
 * DrmC.
 */
#ifndef COMPOSITOR_DRM_C_H
#define COMPOSITOR_DRM_C_H

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <poll.h>
#include <unistd.h>
/* The render thread's wake, which Swift's Glibc module leaves out. */
#include <sys/eventfd.h>
#include <sys/ioctl.h>

/* Upstream libdrm: the generic helpers (device enumeration, caps, syncobj,
 * version, PRIME) and the KMS resource/property/atomic/framebuffer/event API. */
#include <xf86drm.h>
#include <xf86drmMode.h>
/* FourCC format + modifier tokens (DRM_FORMAT_*, DRM_FORMAT_MOD_*). */
#include <drm_fourcc.h>

/* Mesa GBM: scanout/buffer-object allocation and DMA-BUF plane export. */
#include <gbm.h>

/* libdisplay-info parses each connector's EDID and DisplayID: the make,
 * model, and serial an output is named by. Its headers carry no `extern "C"`
 * guards, and Swift imports this module with C++ interoperability. */
#ifdef __cplusplus
extern "C" {
#endif
#include <libdisplay-info/info.h>
#ifdef __cplusplus
}
#endif

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Page-flip / vblank completion callback, fed by `nucleus_drm_handle_event`.
 * `user_data` is whatever was set on the atomic commit (the per-output token);
 * `timestamp_ns` is the kernel event time folded to nanoseconds.
 */
typedef void (*nucleus_drm_page_flip_cb)(void *user_data, uint64_t timestamp_ns,
                                         uint32_t sequence, uint32_t crtc_id);

/*
 * Swift-compatible façade over libdrm's `drmHandleEvent`. The libdrm
 * `drmEventContext` dispatches through bare C function pointers that cannot
 * capture context, so this builds the context with a file-static trampoline and
 * routes every page-flip completion to the single `cb` (a Swift @convention(c)
 * function) with the event's `user_data`. Synchronous and single-threaded: the
 * current callback is stashed only for the duration of the drmHandleEvent call.
 * Returns drmHandleEvent's result (0 on success). Caller must ensure the fd is
 * readable first (see nucleus_drm_fd_poll_readable) — drmHandleEvent reads the
 * fd and would block on an empty blocking fd.
 */
static nucleus_drm_page_flip_cb g_nucleus_drm_page_flip_cb;

static void nucleus_drm__page_flip2(int fd, unsigned int sequence,
                                    unsigned int tv_sec, unsigned int tv_usec,
                                    unsigned int crtc_id, void *user_data) {
    (void)fd;
    if (g_nucleus_drm_page_flip_cb) {
        uint64_t ts = (uint64_t)tv_sec * 1000000000ull + (uint64_t)tv_usec * 1000ull;
        g_nucleus_drm_page_flip_cb(user_data, ts, (uint32_t)sequence, (uint32_t)crtc_id);
    }
}

static inline int nucleus_drm_handle_event(int fd, nucleus_drm_page_flip_cb cb) {
    g_nucleus_drm_page_flip_cb = cb;
    drmEventContext ctx;
    memset(&ctx, 0, sizeof ctx);
    // page_flip_handler2 (carries crtc_id) requires context version >= 3.
    ctx.version = 3;
    ctx.page_flip_handler2 = nucleus_drm__page_flip2;
    int rc = drmHandleEvent(fd, &ctx);
    g_nucleus_drm_page_flip_cb = (nucleus_drm_page_flip_cb)0;
    return rc;
}

/*
 * Non-blocking readability probe for the DRM event fd. Returns 1 when a read
 * would not block (events pending), 0 otherwise. Lets the Swift event pump avoid
 * blocking inside drmHandleEvent when there is nothing to drain.
 */
static inline int nucleus_drm_fd_poll_readable(int fd) {
    struct pollfd p;
    p.fd = fd;
    p.events = POLLIN;
    p.revents = 0;
    int rc = poll(&p, 1, 0);
    return (rc > 0 && (p.revents & POLLIN)) ? 1 : 0;
}

/*
 * Probe whether `fd` is still an open descriptor (F_GETFD succeeds). `fcntl` is
 * variadic, which the Swift importer won't call directly; used by ownership
 * tests to assert close/release semantics. Returns 1 if open, 0 otherwise.
 */
static inline int nucleus_drm_fd_is_open(int fd) {
    return fcntl(fd, F_GETFD) != -1 ? 1 : 0;
}

#ifdef __cplusplus
} /* extern "C" */
#endif

#endif /* COMPOSITOR_DRM_C_H */
