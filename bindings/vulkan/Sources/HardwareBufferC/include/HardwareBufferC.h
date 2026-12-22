#ifndef NUCLEUS_HARDWARE_BUFFER_C_H
#define NUCLEUS_HARDWARE_BUFFER_C_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// An RGBA8 `AHardwareBuffer` that a GPU draws to and samples, with one
/// reference for the caller, or null.
void *nucleus_hardware_buffer_allocate(uint32_t width, uint32_t height);
void nucleus_hardware_buffer_acquire(void *buffer);
void nucleus_hardware_buffer_release(void *buffer);

#ifdef __cplusplus
}
#endif

#endif
