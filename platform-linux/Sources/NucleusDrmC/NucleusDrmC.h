/*
 * NucleusDrmC: libdrm's generic device and syncobj API and the kernel's
 * DMA-BUF and sync_file ioctls, for every Linux process that shares GPU
 * buffers: the compositor and applications. It exposes the upstream libdrm
 * header unchanged and adds `static inline` façades only where the Swift
 * importer cannot reach: the variadic `open`, and ioctls whose `_IOW`/`_IOWR`
 * request numbers it cannot fold to constants.
 */
#ifndef NUCLEUS_DRM_SHARED_C_H
#define NUCLEUS_DRM_SHARED_C_H

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <sys/ioctl.h>
#include <sys/eventfd.h>

#include <xf86drm.h>
#include <linux/dma-buf.h>
#include <linux/sync_file.h>

#ifdef __cplusplus
extern "C" {
#endif

/* A nonblocking, close-on-exec eventfd for a syncobj point to signal. */
static inline int nucleus_drm_eventfd(void) {
    return eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
}

/*
 * Open the render node of the DRM device `device_id` (a dev_t, as DMA-BUF
 * feedback names a device) read/write and close-on-exec. Returns the fd, or
 * -1 when the device has no render node or cannot be opened.
 */
static inline int nucleus_drm_open_render_node(uint64_t device_id) {
    drmDevicePtr device = NULL;
    if (drmGetDeviceFromDevId((dev_t)device_id, 0, &device) != 0 || device == NULL) return -1;
    int fd = -1;
    if (device->available_nodes & (1 << DRM_NODE_RENDER)) {
        fd = open(device->nodes[DRM_NODE_RENDER], O_RDWR | O_CLOEXEC);
    }
    drmFreeDevice(&device);
    return fd;
}

/* Open a DRM node read/write and close-on-exec. */
static inline int nucleus_drm_open_device(const char *path) {
    return open(path, O_RDWR | O_CLOEXEC);
}

/*
 * A Linux sync_file's state. `latest_timestamp_ns` is the latest status-change
 * time across its fences, in CLOCK_MONOTONIC nanoseconds, and zero while it is
 * active or holds no fences. Returns 0, or -1 for an invalid or non-sync_file
 * fd or a failed ioctl.
 */
struct nucleus_drm_sync_file_snapshot {
    int32_t status;
    uint32_t fence_count;
    uint64_t latest_timestamp_ns;
};

static inline int nucleus_drm_get_sync_file_snapshot(
    int fd, struct nucleus_drm_sync_file_snapshot *out
) {
    if (fd < 0 || out == NULL) return -1;
    memset(out, 0, sizeof(*out));

    struct sync_file_info file_info;
    memset(&file_info, 0, sizeof(file_info));
    if (ioctl(fd, SYNC_IOC_FILE_INFO, &file_info) != 0) return -1;

    out->status = file_info.status;
    out->fence_count = file_info.num_fences;
    if (file_info.num_fences == 0) return 0;

    struct sync_fence_info *fences = (struct sync_fence_info *)calloc(
        file_info.num_fences, sizeof(struct sync_fence_info));
    if (fences == NULL) return -1;
    file_info.sync_fence_info = (uint64_t)(uintptr_t)fences;
    int rc = ioctl(fd, SYNC_IOC_FILE_INFO, &file_info);
    if (rc == 0) {
        uint64_t latest = 0;
        for (uint32_t index = 0; index < file_info.num_fences; ++index) {
            if (fences[index].timestamp_ns > latest) {
                latest = fences[index].timestamp_ns;
            }
        }
        out->status = file_info.status;
        out->fence_count = file_info.num_fences;
        out->latest_timestamp_ns = latest;
    }
    free(fences);
    return rc == 0 ? 0 : -1;
}

/*
 * Export a sync_file from a DMA-BUF's implicit reservation for the access
 * direction `flags` (DMA_BUF_SYNC_READ, _WRITE, or _RW). Returns the fd, which
 * the caller owns, or -1.
 */
static inline int nucleus_drm_dmabuf_export_sync_file(int dmabuf_fd, uint32_t flags) {
    if (dmabuf_fd < 0) return -1;
    struct dma_buf_export_sync_file req = { .flags = flags, .fd = -1 };
    if (ioctl(dmabuf_fd, DMA_BUF_IOCTL_EXPORT_SYNC_FILE, &req) != 0) return -1;
    return req.fd;
}

/*
 * Attach a sync_file fence to a DMA-BUF's implicit reservation for `flags`.
 * The kernel duplicates `sync_fd`; the caller keeps it. Returns 0 or -1.
 */
static inline int nucleus_drm_dmabuf_import_sync_file(int dmabuf_fd, uint32_t flags, int sync_fd) {
    if (dmabuf_fd < 0) return -1;
    struct dma_buf_import_sync_file req = { .flags = flags, .fd = sync_fd };
    if (ioctl(dmabuf_fd, DMA_BUF_IOCTL_IMPORT_SYNC_FILE, &req) != 0) return -1;
    return 0;
}

/*
 * Ask the fences of the sync_file `fd` to signal by `deadline_ns` on
 * CLOCK_MONOTONIC. A driver that implements fence deadlines raises its
 * clocks to meet it; others ignore it. Returns 0 or -1.
 */
static inline int nucleus_drm_sync_file_set_deadline(int fd, uint64_t deadline_ns) {
    struct sync_set_deadline req = { .deadline_ns = deadline_ns, .pad = 0 };
    return ioctl(fd, SYNC_IOC_SET_DEADLINE, &req) == 0 ? 0 : -1;
}

/*
 * The same for the fence that reached point `point` of the syncobj
 * timeline `handle` on `device_fd`, through a wait that times out at once.
 * A point no fence has reached yet takes no deadline. Returns 0 or -1.
 */
static inline int nucleus_drm_syncobj_set_deadline(
    int device_fd, uint32_t handle, uint64_t point, uint64_t deadline_ns
) {
    struct drm_syncobj_timeline_wait req = {
        .handles = (uint64_t)(uintptr_t)&handle,
        .points = (uint64_t)(uintptr_t)&point,
        .timeout_nsec = 0,
        .count_handles = 1,
        .flags = DRM_SYNCOBJ_WAIT_FLAGS_WAIT_DEADLINE,
        .deadline_nsec = deadline_ns,
    };
    if (ioctl(device_fd, DRM_IOCTL_SYNCOBJ_TIMELINE_WAIT, &req) == 0) return 0;
    return errno == ETIME ? 0 : -1;
}

#ifdef __cplusplus
}
#endif

#endif
