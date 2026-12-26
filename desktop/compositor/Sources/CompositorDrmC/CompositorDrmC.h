/*
 * CompositorDrmC: the compositor's KMS, GBM, EDID, and device seat system
 * headers. Swift consumes the upstream `drmMode*` resource, property, atomic,
 * framebuffer, and event APIs, the GBM device and buffer-object API,
 * libdisplay-info, and libudev's device properties directly through the
 * headers imported here. It adds
 * inline helpers for DRM records and descriptor polls. The generic
 * device, syncobj, and sync_file layer every GPU process shares is
 * DrmC.
 */
#ifndef COMPOSITOR_DRM_C_H
#define COMPOSITOR_DRM_C_H

#include <stdint.h>
#include <errno.h>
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

/* Independently installed driver ABI. Status 1 carries a projected
 * first active line. The two raw GPU timers never substitute for it. */
typedef struct {
    struct drm_event base;
    uint64_t cookie;
    uint32_t crtc, status, changed, observed;
    uint64_t begun, raster, active_ns, error_ns;
} nucleus_drm_image;
_Static_assert(sizeof(nucleus_drm_image) == 64, "image observation v1");
#define NUCLEUS_DRM_IMAGE 0x80004e01u
typedef void (*nucleus_drm_image_cb)(void *, nucleus_drm_image);
typedef void (*nucleus_drm_sequence_cb)(void *, uint64_t, uint64_t, uint64_t);

/* One reader for all event types. DRM returns whole records, but neither
 * alignment nor the length of an unknown extension is ours to assume. */
static inline int nucleus_drm_handle_event(int fd, nucleus_drm_page_flip_cb flip,
                                           void *owner, nucleus_drm_image_cb image,
                                           nucleus_drm_sequence_cb sequence) {
    unsigned char buf[4096];
    ssize_t count = read(fd, buf, sizeof buf);
    if (count < 0) return -1;
    if (!count) { errno = ENODEV; return -1; }
    for (size_t off = 0; off < (size_t)count;) {
        struct drm_event header;
        size_t left = (size_t)count - off;
        if (left < sizeof header) goto invalid;
        memcpy(&header, buf + off, sizeof header);
        if (header.length < sizeof header || header.length > left) goto invalid;
        if (header.type == DRM_EVENT_FLIP_COMPLETE) {
            struct drm_event_vblank e;
            if (header.length != sizeof e) goto invalid;
            memcpy(&e, buf + off, sizeof e);
            if (flip) flip(owner, e.user_data, e.tv_sec * 1000000000ull +
                           e.tv_usec * 1000ull, e.sequence, e.crtc_id);
        } else if (header.type == DRM_EVENT_CRTC_SEQUENCE) {
            struct drm_event_crtc_sequence e;
            if (header.length != sizeof e) goto invalid;
            memcpy(&e, buf + off, sizeof e);
            if (sequence) sequence(owner, e.user_data, e.sequence, e.time_ns);
        } else if (header.type == NUCLEUS_DRM_IMAGE && header.length == sizeof(nucleus_drm_image)) {
            nucleus_drm_image e;
            memcpy(&e, buf + off, sizeof e);
            if (image) image(owner, e);
        }
        off += header.length;
    }
    return 0;
invalid:
    errno = EPROTO;
    return -1;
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
