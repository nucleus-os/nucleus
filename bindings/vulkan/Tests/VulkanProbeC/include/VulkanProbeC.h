#pragma once
#include <stddef.h>
#include <stdint.h>

#include "VulkanC.h"

size_t vk_probe_size(void);
size_t vk_probe_alignment(void);
size_t vk_probe_offset(void);
size_t vk_probe_handle(void);
int32_t vk_probe_tag(void);
uint64_t vk_probe_mask(void);
uint32_t vk_probe_color(uint32_t (*callback)(uint32_t), uint32_t bits);
int vk_probe_features(void *root);
int vk_probe_present(const void *root);
int vk_probe_surface(void *root);

// Functions that fold the commands they receive, every argument included,
// into one value, and that value with their number since it was last taken.
PFN_vkVoidFunction vk_probe_command(VkDevice device, const char *name);
uint64_t vk_probe_take_commands(uint64_t *total);

// Record and submit from C, through the functions `load` returns: `repeats`
// rounds of a barrier, an image copy and an upload of `elements` each, at
// most 64, on handles made from `handle`.
void vk_probe_record(
    PFN_vkGetDeviceProcAddr load, uintptr_t handle, uint32_t elements, uint32_t repeats);
