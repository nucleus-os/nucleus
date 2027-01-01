#ifndef BITMEADOW_HARDWARE_BUFFER_C_H
#define BITMEADOW_HARDWARE_BUFFER_C_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// An RGBA8 `AHardwareBuffer` that a GPU draws to and samples, with one
/// reference for the caller, or null.
void *bitmeadow_hardware_buffer_allocate(uint32_t width, uint32_t height);
void bitmeadow_hardware_buffer_acquire(void *buffer);
void bitmeadow_hardware_buffer_release(void *buffer);

#ifdef __cplusplus
}
#endif

#endif
