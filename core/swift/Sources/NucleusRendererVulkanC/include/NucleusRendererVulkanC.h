#ifndef NUCLEUS_RENDERER_VULKAN_C_H
#define NUCLEUS_RENDERER_VULKAN_C_H

#ifdef __cplusplus
extern "C" {
#endif

/// Keep every shared object loaded now loaded until the process exits.
///
/// The Vulkan loader unloads its drivers when a process destroys its last
/// instance and loads them again for the next. A driver library with
/// initial-exec thread-local storage, such as NVIDIA's `libnvidia-tls`, takes
/// glibc's static TLS space on each load and never returns it, so after about
/// ten instances the driver no longer loads and its devices vanish from the
/// process. Called after an instance is created, this pins the drivers it
/// loaded, so later instances reuse them.
void nucleus_vulkan_keep_loaded_drivers(void);

#ifdef __cplusplus
}
#endif

#endif
