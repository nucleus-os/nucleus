/*
 * The few requests of NVIDIA's resource manager that tell whether the display
 * hardware can read a buffer, as `NvidiaDisplayMemory` makes them. The layouts
 * are the driver's own (`nvos.h`, `ctrl0000unix.h`, `cl0080.h` and
 * `nv_drm_common_ioctl.h` of its open kernel modules), which it installs no
 * header for. It refuses a request whose size is not the one it was built
 * with, and `NvidiaDisplayMemory` proves the answers before it relies on them.
 */
#ifndef NUCLEUS_NVIDIA_RESOURCE_MANAGER_H
#define NUCLEUS_NVIDIA_RESOURCE_MANAGER_H

#include <stdint.h>
#include <sys/ioctl.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum NucleusNvidiaConstant {
    NUCLEUS_NVIDIA_CLASS_CONTEXT_DMA = 0x02,
    NUCLEUS_NVIDIA_CLASS_VIDEO_MEMORY = 0x40,
    NUCLEUS_NVIDIA_CLASS_CLIENT = 0x41,
    NUCLEUS_NVIDIA_CLASS_DEVICE = 0x80,

    NUCLEUS_NVIDIA_CONTROL_GPU_ID_INFO = 0x205,
    NUCLEUS_NVIDIA_CONTROL_IMPORT_OBJECT = 0x3d06,

    NUCLEUS_NVIDIA_OBJECT_TYPE_RM = 1,
    /* NVOS32_ATTR_PHYSICALITY, bits 28:27. The location field's zero is
     * video memory. */
    NUCLEUS_NVIDIA_MEMORY_SCATTERED = 1 << 27,
    NUCLEUS_NVIDIA_MEMORY_CONTIGUOUS = 2 << 27,
    /* NVOS03_FLAGS: read only, no hash table entry. */
    NUCLEUS_NVIDIA_CONTEXT_DMA_FLAGS = (1 << 0) | (1 << 29)
} NucleusNvidiaConstant;

struct nucleus_nvidia_alloc {
    uint32_t client, parent, object, object_class;
    uint64_t parameters, rights;
    uint32_t parameters_size, flags, status, padding;
};

struct nucleus_nvidia_free {
    uint32_t client, parent, object, status;
};

struct nucleus_nvidia_control {
    uint32_t client, object, command, flags;
    uint64_t parameters;
    uint32_t parameters_size, status;
};

struct nucleus_nvidia_map_dma {
    uint32_t client, device, dma, memory;
    uint64_t offset, length;
    uint32_t flags, flags2, kind_override, padding;
    uint64_t dma_offset;
    uint32_t status, padding2;
};

struct nucleus_nvidia_unmap_dma {
    uint32_t client, device, dma, memory, flags, padding;
    uint64_t dma_offset, size;
    uint32_t status, padding2;
};

struct nucleus_nvidia_gpu_id_info {
    uint32_t gpu, flags, device_instance, subdevice_instance;
    uint32_t sli_status, board, gpu_instance;
    int32_t numa;
};

struct nucleus_nvidia_device_parameters {
    uint32_t device_instance, client_share, target_client, target_device, flags, padding;
    uint64_t va_size, va_start, va_limit;
    uint32_t va_mode, padding2;
};

struct nucleus_nvidia_memory_parameters {
    uint32_t owner, type, flags, width, height;
    int32_t pitch;
    uint32_t attributes, attributes2, format, compression, zcull, padding;
    uint64_t range_low, range_high, size, alignment, offset, limit, address;
    uint32_t compression_tag, va_space, internal_flags, tag;
    int32_t numa;
    uint32_t padding2;
};

struct nucleus_nvidia_context_dma_parameters {
    uint32_t subdevice, flags, memory, padding;
    uint64_t offset, limit;
};

struct nucleus_nvidia_import {
    int32_t descriptor;
    uint32_t type, device, parent, object;
};

/* nvidia-drm's own requests. */
struct nucleus_nvidia_drm_device_info {
    uint32_t gpu, mig_device, primary_index, supports_alloc, page_kind;
    uint32_t page_kind_generation, sector_layout, supports_sync_fd, supports_semaphore_surfaces;
};

struct nucleus_nvidia_drm_export {
    uint32_t handle, padding;
    uint64_t parameters, parameters_size;
};

static inline int nucleus_nvidia_rm_alloc(int fd, struct nucleus_nvidia_alloc *request) {
    return ioctl(fd, _IOWR('F', 0x2b, struct nucleus_nvidia_alloc), request);
}
static inline int nucleus_nvidia_rm_free(int fd, struct nucleus_nvidia_free *request) {
    return ioctl(fd, _IOWR('F', 0x29, struct nucleus_nvidia_free), request);
}
static inline int nucleus_nvidia_rm_control(int fd, struct nucleus_nvidia_control *request) {
    return ioctl(fd, _IOWR('F', 0x2a, struct nucleus_nvidia_control), request);
}
static inline int nucleus_nvidia_rm_map_dma(int fd, struct nucleus_nvidia_map_dma *request) {
    return ioctl(fd, _IOWR('F', 0x57, struct nucleus_nvidia_map_dma), request);
}
static inline int nucleus_nvidia_rm_unmap_dma(int fd, struct nucleus_nvidia_unmap_dma *request) {
    return ioctl(fd, _IOWR('F', 0x58, struct nucleus_nvidia_unmap_dma), request);
}
/* Give the card open at `card` to the resource manager's file `control`. */
static inline int nucleus_nvidia_register(int card, int control) {
    return ioctl(card, _IOWR('F', 201, int), &control);
}
static inline int nucleus_nvidia_drm_get_device_info(
    int fd, struct nucleus_nvidia_drm_device_info *info) {
    return ioctl(fd, _IOWR('d', 0x43, struct nucleus_nvidia_drm_device_info), info);
}
/* Give the memory of GEM `handle` to the resource manager's file `target`. */
static inline int nucleus_nvidia_drm_export_memory(int fd, uint32_t handle, int target) {
    struct nucleus_nvidia_drm_export request;
    request.handle = handle;
    request.padding = 0;
    request.parameters = (uint64_t)(uintptr_t)&target;
    request.parameters_size = sizeof target;
    return ioctl(fd, _IOWR('d', 0x49, struct nucleus_nvidia_drm_export), &request);
}

#ifdef __cplusplus
} /* extern "C" */
#endif

#endif /* NUCLEUS_NVIDIA_RESOURCE_MANAGER_H */
