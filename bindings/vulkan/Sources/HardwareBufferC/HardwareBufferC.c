#include "HardwareBufferC.h"

#if defined(__ANDROID__)
#include <android/hardware_buffer.h>

void *bitmeadow_hardware_buffer_allocate(uint32_t width, uint32_t height) {
    AHardwareBuffer_Desc description = {
        .width = width,
        .height = height,
        .layers = 1,
        .format = AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM,
        .usage = AHARDWAREBUFFER_USAGE_GPU_FRAMEBUFFER | AHARDWAREBUFFER_USAGE_GPU_SAMPLED_IMAGE,
    };
    AHardwareBuffer *buffer = 0;
    return AHardwareBuffer_allocate(&description, &buffer) == 0 ? buffer : 0;
}

void bitmeadow_hardware_buffer_acquire(void *buffer) {
    AHardwareBuffer_acquire((AHardwareBuffer *)buffer);
}

void bitmeadow_hardware_buffer_release(void *buffer) {
    AHardwareBuffer_release((AHardwareBuffer *)buffer);
}
#endif
