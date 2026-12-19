#pragma once
#include <stddef.h>
#include <stdint.h>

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
