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

int vk_probe_present(const void *root) {
    const VkPresentInfoKHR *head = root;
    if (!head || (uintptr_t)head % _Alignof(VkPresentInfoKHR) ||
        head->sType != VK_STRUCTURE_TYPE_PRESENT_INFO_KHR || head->swapchainCount != 1) return 1;
    const VkPresentTimingsInfoEXT *times = head->pNext;
    if (!times || (uintptr_t)times % _Alignof(VkPresentTimingsInfoEXT) ||
        times->sType != VK_STRUCTURE_TYPE_PRESENT_TIMINGS_INFO_EXT ||
        times->swapchainCount != head->swapchainCount) return 2;
    const VkPresentId2KHR *ids = times->pNext;
    if (!ids || (uintptr_t)ids % _Alignof(VkPresentId2KHR) ||
        ids->sType != VK_STRUCTURE_TYPE_PRESENT_ID_2_KHR ||
        ids->swapchainCount != head->swapchainCount || !ids->pPresentIds ||
        ids->pPresentIds[0] != 73) return 3;
    const VkSwapchainPresentFenceInfoKHR *fences = ids->pNext;
    if (!fences || (uintptr_t)fences % _Alignof(VkSwapchainPresentFenceInfoKHR) ||
        fences->sType != VK_STRUCTURE_TYPE_SWAPCHAIN_PRESENT_FENCE_INFO_KHR ||
        fences->swapchainCount != head->swapchainCount || fences->pNext) return 4;
    return 0;
}

int vk_probe_surface(void *root) {
    VkSurfaceCapabilities2KHR *head = root;
    if (!head || (uintptr_t)head % _Alignof(VkSurfaceCapabilities2KHR) ||
        head->sType != VK_STRUCTURE_TYPE_SURFACE_CAPABILITIES_2_KHR) return 1;
    VkPresentTimingSurfaceCapabilitiesEXT *times = head->pNext;
    if (!times || (uintptr_t)times % _Alignof(VkPresentTimingSurfaceCapabilitiesEXT) ||
        times->sType != VK_STRUCTURE_TYPE_PRESENT_TIMING_SURFACE_CAPABILITIES_EXT) return 2;
    VkSurfaceCapabilitiesPresentId2KHR *ids = times->pNext;
    if (!ids || (uintptr_t)ids % _Alignof(VkSurfaceCapabilitiesPresentId2KHR) ||
        ids->sType != VK_STRUCTURE_TYPE_SURFACE_CAPABILITIES_PRESENT_ID_2_KHR || ids->pNext) return 3;
    times->presentTimingSupported = VK_TRUE;
    ids->presentId2Supported = VK_TRUE;
    return 0;
}
