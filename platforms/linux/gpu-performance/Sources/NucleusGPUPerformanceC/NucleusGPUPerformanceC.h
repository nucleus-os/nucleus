/*
 * NucleusGPUPerformanceC: what the GPU performance service reaches outside
 * Swift. NVIDIA's management library, loaded at run time so the service
 * starts on a machine without NVIDIA's driver and refuses every lease there,
 * through the few entry points it uses; and libsystemd's socket activation,
 * login sessions, and device database.
 */
#ifndef NUCLEUS_GPU_PERFORMANCE_C_H
#define NUCLEUS_GPU_PERFORMANCE_C_H

/* struct ucred, for the peer's credentials. */
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif

#include <dlfcn.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <systemd/sd-daemon.h>
#include <systemd/sd-device.h>
#include <systemd/sd-login.h>

typedef struct nucleus_nvml_device *nucleus_nvml_device_t;

/* NVML's clock types. */
enum { NUCLEUS_NVML_CLOCK_GRAPHICS = 0, NUCLEUS_NVML_CLOCK_MEMORY = 2 };

/* The NVML entry points the service calls; each returns NVML_SUCCESS, 0. */
struct nucleus_nvml {
    void *library;
    int (*init)(void);
    int (*device_by_pci_bus_id)(const char *bus_id, nucleus_nvml_device_t *device);
    int (*compute_capability)(nucleus_nvml_device_t device, int *major, int *minor);
    int (*max_clock)(nucleus_nvml_device_t device, int type, unsigned int *mhz);
    int (*lock_graphics_clocks)(nucleus_nvml_device_t device, unsigned int min, unsigned int max);
    int (*reset_graphics_clocks)(nucleus_nvml_device_t device);
    int (*lock_memory_clocks)(nucleus_nvml_device_t device, unsigned int min, unsigned int max);
    int (*reset_memory_clocks)(nucleus_nvml_device_t device);
};

/* The process's NVML, which only the service executable loads. */
static inline struct nucleus_nvml *nucleus_nvml_shared(void) {
    static struct nucleus_nvml state;
    return &state;
}

/*
 * Load NVIDIA's management library and initialize it. Returns 0, or -1 when
 * the library is missing, lacks an entry point, or fails to initialize.
 */
static inline int nucleus_nvml_open(void) {
    struct nucleus_nvml *nvml = nucleus_nvml_shared();
    if (nvml->library != NULL) return 0;
    nvml->library = dlopen("libnvidia-ml.so.1", RTLD_NOW | RTLD_LOCAL);
    if (nvml->library == NULL) return -1;
#define NUCLEUS_NVML_SYMBOL(field, name) \
    *(void **)(&nvml->field) = dlsym(nvml->library, name); \
    if (nvml->field == NULL) goto fail;
    NUCLEUS_NVML_SYMBOL(init, "nvmlInit_v2")
    NUCLEUS_NVML_SYMBOL(device_by_pci_bus_id, "nvmlDeviceGetHandleByPciBusId_v2")
    NUCLEUS_NVML_SYMBOL(compute_capability, "nvmlDeviceGetCudaComputeCapability")
    NUCLEUS_NVML_SYMBOL(max_clock, "nvmlDeviceGetMaxClockInfo")
    NUCLEUS_NVML_SYMBOL(lock_graphics_clocks, "nvmlDeviceSetGpuLockedClocks")
    NUCLEUS_NVML_SYMBOL(reset_graphics_clocks, "nvmlDeviceResetGpuLockedClocks")
    NUCLEUS_NVML_SYMBOL(lock_memory_clocks, "nvmlDeviceSetMemoryLockedClocks")
    NUCLEUS_NVML_SYMBOL(reset_memory_clocks, "nvmlDeviceResetMemoryLockedClocks")
#undef NUCLEUS_NVML_SYMBOL
    if (nvml->init() == 0) return 0;
fail:
    dlclose(nvml->library);
    memset(nvml, 0, sizeof(*nvml));
    return -1;
}

static inline nucleus_nvml_device_t nucleus_nvml_device(const char *bus_id) {
    nucleus_nvml_device_t device = NULL;
    if (nucleus_nvml_shared()->library == NULL) return NULL;
    if (nucleus_nvml_shared()->device_by_pci_bus_id(bus_id, &device) != 0) return NULL;
    return device;
}

/*
 * The CUDA compute capability of the GPU at `bus_id`, as major * 10 + minor,
 * such as 89 for the RTX 40 series, or -1.
 */
static inline int nucleus_nvml_compute_capability(const char *bus_id) {
    nucleus_nvml_device_t device = nucleus_nvml_device(bus_id);
    int major = 0, minor = 0;
    if (device == NULL || nucleus_nvml_shared()->compute_capability(device, &major, &minor) != 0)
        return -1;
    return major * 10 + minor;
}

/*
 * Hold the clocks of the GPU at `bus_id` at or above `graphics` and
 * `memory` MHz, up to their maximums. Returns 0, or -1 with neither held.
 */
static inline int nucleus_nvml_floor(const char *bus_id, unsigned int graphics, unsigned int memory) {
    nucleus_nvml_device_t device = nucleus_nvml_device(bus_id);
    struct nucleus_nvml *nvml = nucleus_nvml_shared();
    unsigned int graphics_max = 0, memory_max = 0;
    if (device == NULL
        || nvml->max_clock(device, NUCLEUS_NVML_CLOCK_GRAPHICS, &graphics_max) != 0
        || nvml->max_clock(device, NUCLEUS_NVML_CLOCK_MEMORY, &memory_max) != 0
        || nvml->lock_graphics_clocks(device, graphics, graphics_max) != 0)
        return -1;
    if (nvml->lock_memory_clocks(device, memory, memory_max) != 0) {
        nvml->reset_graphics_clocks(device);
        return -1;
    }
    return 0;
}

/* Let the clocks of the GPU at `bus_id` fall to the driver's own choice. */
static inline void nucleus_nvml_clear(const char *bus_id) {
    nucleus_nvml_device_t device = nucleus_nvml_device(bus_id);
    if (device == NULL) return;
    nucleus_nvml_shared()->reset_graphics_clocks(device);
    nucleus_nvml_shared()->reset_memory_clocks(device);
}

/*
 * The seat udev assigned the DRM device `sysname`, a card or render node:
 * its ID_SEAT, or "seat0" without one. Returns a string the caller frees,
 * or NULL when the device is unknown.
 */
static inline char *nucleus_drm_device_seat(const char *sysname) {
    sd_device *device = NULL;
    if (sd_device_new_from_subsystem_sysname(&device, "drm", sysname) < 0) return NULL;
    const char *value = NULL;
    if (sd_device_get_property_value(device, "ID_SEAT", &value) < 0 || value == NULL)
        value = "seat0";
    char *seat = strdup(value);
    sd_device_unref(device);
    return seat;
}

/* Accept a connection on `listener`, nonblocking and close-on-exec, or -1. */
static inline int nucleus_accept(int listener) {
    return accept4(listener, NULL, NULL, SOCK_NONBLOCK | SOCK_CLOEXEC);
}

/* The user ID of the process at the other end of the socket `fd`, or -1. */
static inline int64_t nucleus_peer_uid(int fd) {
    struct ucred credentials;
    socklen_t length = sizeof(credentials);
    if (getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &credentials, &length) != 0) return -1;
    return (int64_t)credentials.uid;
}

/*
 * Whether the user `uid` has a login session active on `seat`. Returns 1,
 * 0, or -1 when logind cannot be asked.
 */
static inline int nucleus_user_active_on_seat(uint32_t uid, const char *seat) {
    char **sessions = NULL;
    int count = sd_uid_get_sessions((uid_t)uid, 1, &sessions);
    if (count < 0) return -1;
    int active = 0;
    for (int i = 0; i < count; i++) {
        char *session_seat = NULL;
        if (sd_session_get_seat(sessions[i], &session_seat) >= 0) {
            if (strcmp(session_seat, seat) == 0) active = 1;
            free(session_seat);
        }
        free(sessions[i]);
    }
    free(sessions);
    return active;
}

#endif
