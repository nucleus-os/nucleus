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

// Walk the imported layout independently of the Swift generator.
int vk_probe_features(void *root) {
    if (!root || (uintptr_t)root % _Alignof(VkPhysicalDeviceFeatures2)) return 1;
    VkPhysicalDeviceFeatures2 *head = root;
    if (head->sType != VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2) return 2;
    VkPhysicalDeviceVulkan13Features *a = head->pNext;
    if (!a || (uintptr_t)a % _Alignof(VkPhysicalDeviceVulkan13Features)) return 3;
    if (a->sType != VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES) return 4;
    VkPhysicalDeviceVulkan12Features *b = a->pNext;
    if (!b || (uintptr_t)b % _Alignof(VkPhysicalDeviceVulkan12Features)) return 5;
    if (b->sType != VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES || b->pNext) return 6;
    if (a->synchronization2 || b->timelineSemaphore) return 7;
    b->timelineSemaphore = VK_TRUE;
    return 0;
}
