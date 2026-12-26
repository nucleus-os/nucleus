/*
 * CompositorDrmC: the compositor's KMS, GBM, EDID, and device seat system
 * headers. Swift consumes the upstream `drmMode*` resource, property, atomic,
 * framebuffer, and event APIs, the GBM device and buffer-object API,
 * libdisplay-info, and libudev's device properties directly through the
 * headers imported here. It adds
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
/* An owner thread's wake, which Swift's Glibc module leaves out. */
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

/* Whether NVIDIA's display hardware can read a buffer. */
#include "NvidiaResourceManager.h"

/* libudev: the seat each display device belongs to, its `ID_SEAT`. */
#include <libudev.h>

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
 * The kernel echoes the commit cookie. Only the drain borrows the owner.
 * `timestamp_ns` is the kernel event time folded to nanoseconds.
 */
typedef void (*nucleus_drm_page_flip_cb)(void *owner, uint64_t cookie, uint64_t timestamp_ns,
                                         uint32_t sequence, uint32_t crtc_id);

/* libdrm transports the integer through a void pointer without dereferencing it. */
static inline int nucleus_drm_commit(int fd, drmModeAtomicReqPtr req, uint32_t flags,
                                     uint64_t cookie) {
    _Static_assert(sizeof(uintptr_t) == sizeof(uint64_t), "DRM requires 64-bit cookies");
    return drmModeAtomicCommit(fd, req, flags, (void *)(uintptr_t)cookie);
}

/* Swift cannot import the _IOWR expression. Keep the active bit which
 * drmCrtcGetSequence omits. */
static inline int nucleus_drm_get_sequence(int fd, struct drm_crtc_get_sequence *sample) {
    return drmIoctl(fd, DRM_IOCTL_CRTC_GET_SEQUENCE, sample);
}

/*
 * Swift-compatible façade over libdrm's `drmHandleEvent`. The libdrm
 * `drmEventContext` dispatches through bare C function pointers that cannot
 * capture context, so this builds the context with a file-static trampoline and
 * routes every page-flip completion to the single `cb` (a Swift @convention(c)
 * function) with the event's `user_data`. The callback runs inside the call, on
 * the calling thread, which alone stashes it meanwhile: each display device
 * drains its own descriptor on a thread of its own. Returns drmHandleEvent's
 * result (0 on success). The caller polls the fd first: drmHandleEvent reads it
 * and would block on an empty blocking fd.
 */
static __thread nucleus_drm_page_flip_cb g_nucleus_drm_page_flip_cb;
static __thread void *g_nucleus_owner;

static void nucleus_drm__page_flip2(int fd, unsigned int sequence,
                                    unsigned int tv_sec, unsigned int tv_usec,
                                    unsigned int crtc_id, void *user_data) {
    (void)fd;
    if (g_nucleus_drm_page_flip_cb) {
        uint64_t ts = (uint64_t)tv_sec * 1000000000ull + (uint64_t)tv_usec * 1000ull;
        g_nucleus_drm_page_flip_cb(g_nucleus_owner, (uintptr_t)user_data, ts,
                                   (uint32_t)sequence, (uint32_t)crtc_id);
    }
}

/* Sequence requests have a separate cookie namespace. */
typedef void (*nucleus_drm_sequence_cb)(void *, uint64_t, uint64_t, uint64_t);
static __thread nucleus_drm_sequence_cb g_nucleus_sequence;

static void nucleus_drm__sequence(int fd, uint64_t sequence, uint64_t ns, uint64_t cookie) {
    (void)fd;
    if (g_nucleus_sequence)
        g_nucleus_sequence(g_nucleus_owner, cookie, sequence, ns);
}

static inline int nucleus_drm_handle_event(int fd, nucleus_drm_page_flip_cb cb,
                                            void *owner, nucleus_drm_sequence_cb sequence) {
    g_nucleus_drm_page_flip_cb = cb;
    g_nucleus_sequence = sequence;
    g_nucleus_owner = owner;
    drmEventContext ctx;
    memset(&ctx, 0, sizeof ctx);
    ctx.version = 4;
    ctx.page_flip_handler2 = nucleus_drm__page_flip2;
    ctx.sequence_handler = nucleus_drm__sequence;
    int rc = drmHandleEvent(fd, &ctx);
    g_nucleus_sequence = NULL;
    g_nucleus_owner = NULL;
    g_nucleus_drm_page_flip_cb = (nucleus_drm_page_flip_cb)0;
    return rc;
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
