#include "VulkanProbeC.h"
#include "VulkanC.h"

size_t vk_probe_size(void) { return sizeof(VkApplicationInfo); }
size_t vk_probe_alignment(void) { return _Alignof(VkApplicationInfo); }
size_t vk_probe_offset(void) { return offsetof(VkApplicationInfo, apiVersion); }
size_t vk_probe_handle(void) { return sizeof(VkImage); }
int32_t vk_probe_tag(void) { return VK_STRUCTURE_TYPE_APPLICATION_INFO; }
uint64_t vk_probe_mask(void) { return VK_PIPELINE_STAGE_2_COPY_BIT; }

uint32_t vk_probe_color(uint32_t (*callback)(uint32_t), uint32_t bits) {
    VkClearColorValue color = {.uint32 = {0, 0, 0, bits}};
    color.uint32[0] = callback(color.uint32[3]);
    return color.uint32[0];
}
