#pragma once

// A Vulkan layer that loses a device when a test asks, so a program meets a
// lost device through the driver's own entry points. Only tests load it:
// the loader finds it through a manifest a test writes, which names the
// library `vulkan_device_loss_layer_library` returns.
//
// A test asks for a loss by creating the file named after the program, by
// its short name, in the directory VULKAN_DEVICE_LOSS_DIRECTORY_VARIABLE
// names. The program's next queue submission removes the file, waits for
// the work submitted before it and returns VK_ERROR_DEVICE_LOST. From then
// on every submission and every wait on that device reports the loss, and
// nothing more reaches the driver's queue, as on a device the driver lost.
// A device the program creates afterwards works.

/// The name the Vulkan loader enables the layer by.
#define VULKAN_DEVICE_LOSS_LAYER_NAME "VK_LAYER_NUCLEUS_device_loss"

/// The environment variable that names the directory a test asks in.
#define VULKAN_DEVICE_LOSS_DIRECTORY_VARIABLE "NUCLEUS_TEST_DEVICE_LOSS_DIRECTORY"

/// The path of the layer's library, for its manifest.
const char *vulkan_device_loss_layer_library(void);
