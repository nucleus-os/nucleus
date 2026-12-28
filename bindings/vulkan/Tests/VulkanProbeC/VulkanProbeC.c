#include "VulkanProbeC.h"
#include "VulkanC.h"

#include <string.h>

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

// The commands a test records, folded into one value in the order they
// arrive. Each reads every argument from the caller's storage during the
// call, as a driver does.
static uint64_t commands;
static uint64_t count;
static void fold(uint64_t value) { commands = (commands ^ value) * 0x100000001b3; }

static void fold_range(const VkImageSubresourceRange *range) {
    fold(range->aspectMask);
    fold(range->baseMipLevel);
    fold(range->levelCount);
    fold(range->baseArrayLayer);
    fold(range->layerCount);
}

static void fold_layers(const VkImageSubresourceLayers *layers) {
    fold(layers->aspectMask);
    fold(layers->mipLevel);
    fold(layers->baseArrayLayer);
    fold(layers->layerCount);
}

static void fold_semaphores(const VkSemaphoreSubmitInfo *infos, uint32_t total) {
    fold(total);
    for (uint32_t i = 0; i < total; i++) {
        fold(infos[i].sType);
        fold((uintptr_t)infos[i].pNext);
        fold((uintptr_t)infos[i].semaphore);
        fold(infos[i].value);
        fold(infos[i].stageMask);
        fold(infos[i].deviceIndex);
    }
}

static VkResult VKAPI_CALL record_begin(VkCommandBuffer buffer, const VkCommandBufferBeginInfo *info) {
    fold(1);
    fold((uintptr_t)buffer);
    fold(info->sType);
    fold((uintptr_t)info->pNext);
    fold(info->flags);
    fold((uintptr_t)info->pInheritanceInfo);
    count++;
    return VK_SUCCESS;
}

static VkResult VKAPI_CALL record_end(VkCommandBuffer buffer) {
    fold(2);
    fold((uintptr_t)buffer);
    count++;
    return VK_SUCCESS;
}

static void VKAPI_CALL record_barrier(VkCommandBuffer buffer, const VkDependencyInfo *info) {
    fold(3);
    fold((uintptr_t)buffer);
    fold(info->sType);
    fold((uintptr_t)info->pNext);
    fold(info->dependencyFlags);
    fold(info->memoryBarrierCount);
    fold(info->bufferMemoryBarrierCount);
    fold(info->imageMemoryBarrierCount);
    for (uint32_t i = 0; i < info->memoryBarrierCount; i++) {
        const VkMemoryBarrier2 *barrier = &info->pMemoryBarriers[i];
        fold(barrier->sType);
        fold((uintptr_t)barrier->pNext);
        fold(barrier->srcStageMask);
        fold(barrier->srcAccessMask);
        fold(barrier->dstStageMask);
        fold(barrier->dstAccessMask);
    }
    for (uint32_t i = 0; i < info->imageMemoryBarrierCount; i++) {
        const VkImageMemoryBarrier2 *barrier = &info->pImageMemoryBarriers[i];
        fold(barrier->sType);
        fold((uintptr_t)barrier->pNext);
        fold(barrier->srcStageMask);
        fold(barrier->srcAccessMask);
        fold(barrier->dstStageMask);
        fold(barrier->dstAccessMask);
        fold(barrier->oldLayout);
        fold(barrier->newLayout);
        fold(barrier->srcQueueFamilyIndex);
        fold(barrier->dstQueueFamilyIndex);
        fold((uintptr_t)barrier->image);
        fold_range(&barrier->subresourceRange);
    }
    count++;
}

static void VKAPI_CALL record_copy_image(
    VkCommandBuffer buffer, VkImage source, VkImageLayout from, VkImage destination,
    VkImageLayout to, uint32_t total, const VkImageCopy *regions) {
    fold(4);
    fold((uintptr_t)buffer);
    fold((uintptr_t)source);
    fold(from);
    fold((uintptr_t)destination);
    fold(to);
    fold(total);
    for (uint32_t i = 0; i < total; i++) {
        fold_layers(&regions[i].srcSubresource);
        fold_layers(&regions[i].dstSubresource);
        fold((uint32_t)regions[i].srcOffset.x);
        fold((uint32_t)regions[i].dstOffset.y);
        fold(regions[i].extent.width);
        fold(regions[i].extent.height);
        fold(regions[i].extent.depth);
    }
    count++;
}

static void VKAPI_CALL record_copy_buffer(
    VkCommandBuffer buffer, VkBuffer source, VkImage destination, VkImageLayout to, uint32_t total,
    const VkBufferImageCopy *regions) {
    fold(5);
    fold((uintptr_t)buffer);
    fold((uintptr_t)source);
    fold((uintptr_t)destination);
    fold(to);
    fold(total);
    for (uint32_t i = 0; i < total; i++) {
        fold(regions[i].bufferOffset);
        fold(regions[i].bufferRowLength);
        fold_layers(&regions[i].imageSubresource);
        fold((uint32_t)regions[i].imageOffset.y);
        fold(regions[i].imageExtent.width);
        fold(regions[i].imageExtent.height);
    }
    count++;
}

static void VKAPI_CALL record_copy_to_buffer(
    VkCommandBuffer buffer, VkImage source, VkImageLayout from, VkBuffer destination,
    uint32_t total, const VkBufferImageCopy *regions) {
    fold(7);
    fold((uintptr_t)buffer);
    fold((uintptr_t)source);
    fold(from);
    fold((uintptr_t)destination);
    fold(total);
    for (uint32_t i = 0; i < total; i++) {
        fold(regions[i].bufferOffset);
        fold_layers(&regions[i].imageSubresource);
        fold(regions[i].imageExtent.width);
    }
    count++;
}

static VkResult VKAPI_CALL record_submit(
    VkQueue queue, uint32_t total, const VkSubmitInfo2 *submits, VkFence fence) {
    fold(6);
    fold((uintptr_t)queue);
    fold(total);
    for (uint32_t i = 0; i < total; i++) {
        fold(submits[i].sType);
        fold((uintptr_t)submits[i].pNext);
        fold(submits[i].flags);
        fold_semaphores(submits[i].pWaitSemaphoreInfos, submits[i].waitSemaphoreInfoCount);
        fold(submits[i].commandBufferInfoCount);
        for (uint32_t j = 0; j < submits[i].commandBufferInfoCount; j++) {
            fold(submits[i].pCommandBufferInfos[j].sType);
            fold((uintptr_t)submits[i].pCommandBufferInfos[j].pNext);
            fold((uintptr_t)submits[i].pCommandBufferInfos[j].commandBuffer);
            fold(submits[i].pCommandBufferInfos[j].deviceMask);
        }
        fold_semaphores(submits[i].pSignalSemaphoreInfos, submits[i].signalSemaphoreInfoCount);
    }
    fold((uintptr_t)fence);
    count++;
    return VK_SUCCESS;
}

PFN_vkVoidFunction vk_probe_command(VkDevice device, const char *name) {
    (void)device;
    static const struct {
        const char *name;
        PFN_vkVoidFunction function;
    } functions[] = {
        {"vkBeginCommandBuffer", (PFN_vkVoidFunction)record_begin},
        {"vkEndCommandBuffer", (PFN_vkVoidFunction)record_end},
        {"vkCmdPipelineBarrier2", (PFN_vkVoidFunction)record_barrier},
        {"vkCmdCopyImage", (PFN_vkVoidFunction)record_copy_image},
        {"vkCmdCopyBufferToImage", (PFN_vkVoidFunction)record_copy_buffer},
        {"vkCmdCopyImageToBuffer", (PFN_vkVoidFunction)record_copy_to_buffer},
        {"vkQueueSubmit2", (PFN_vkVoidFunction)record_submit},
    };
    for (size_t i = 0; i < sizeof functions / sizeof functions[0]; i++) {
        if (strcmp(name, functions[i].name) == 0) return functions[i].function;
    }
    return NULL;
}

uint64_t vk_probe_take_commands(uint64_t *total) {
    uint64_t taken = commands;
    *total = count;
    commands = 0;
    count = 0;
    return taken;
}

static VkImageMemoryBarrier2 probe_barrier(uint32_t index, VkImage image) {
    return (VkImageMemoryBarrier2){
        .sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER_2,
        .srcStageMask = VK_PIPELINE_STAGE_2_COPY_BIT,
        .srcAccessMask = VK_ACCESS_2_TRANSFER_WRITE_BIT,
        .dstStageMask = VK_PIPELINE_STAGE_2_FRAGMENT_SHADER_BIT,
        .dstAccessMask = VK_ACCESS_2_SHADER_SAMPLED_READ_BIT,
        .oldLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
        .newLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
        .srcQueueFamilyIndex = index,
        .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .image = image,
        .subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1},
    };
}

void vk_probe_record(
    PFN_vkGetDeviceProcAddr load, uintptr_t handle, uint32_t elements, uint32_t repeats) {
    PFN_vkBeginCommandBuffer begin = (PFN_vkBeginCommandBuffer)load(NULL, "vkBeginCommandBuffer");
    PFN_vkEndCommandBuffer end = (PFN_vkEndCommandBuffer)load(NULL, "vkEndCommandBuffer");
    PFN_vkCmdPipelineBarrier2 barrier =
        (PFN_vkCmdPipelineBarrier2)load(NULL, "vkCmdPipelineBarrier2");
    PFN_vkCmdCopyImage copy = (PFN_vkCmdCopyImage)load(NULL, "vkCmdCopyImage");
    PFN_vkCmdCopyBufferToImage upload =
        (PFN_vkCmdCopyBufferToImage)load(NULL, "vkCmdCopyBufferToImage");
    PFN_vkCmdCopyImageToBuffer download =
        (PFN_vkCmdCopyImageToBuffer)load(NULL, "vkCmdCopyImageToBuffer");
    PFN_vkQueueSubmit2 submit = (PFN_vkQueueSubmit2)load(NULL, "vkQueueSubmit2");
    VkCommandBuffer buffer = (VkCommandBuffer)handle;
    VkImage image = (VkImage)(handle + 1);
    VkImageMemoryBarrier2 barriers[64];
    VkImageCopy copies[64] = {0};
    VkBufferImageCopy uploads[64] = {0};
    for (uint32_t i = 0; i < elements; i++) {
        barriers[i] = probe_barrier(i, image);
        copies[i].srcSubresource = (VkImageSubresourceLayers){VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1};
        copies[i].dstSubresource = copies[i].srcSubresource;
        copies[i].extent = (VkExtent3D){i + 1, 2, 1};
        uploads[i].bufferOffset = i * 256;
        uploads[i].bufferRowLength = 64;
        uploads[i].imageSubresource = copies[i].srcSubresource;
        uploads[i].imageOffset.y = (int32_t)i;
        uploads[i].imageExtent = (VkExtent3D){64, 1, 1};
    }
    VkCommandBufferBeginInfo info = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
        .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
    };
    VkMemoryBarrier2 written = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER_2,
        .srcStageMask = VK_PIPELINE_STAGE_2_COPY_BIT,
        .srcAccessMask = VK_ACCESS_2_TRANSFER_WRITE_BIT,
        .dstStageMask = VK_PIPELINE_STAGE_2_HOST_BIT,
        .dstAccessMask = VK_ACCESS_2_HOST_READ_BIT,
    };
    begin(buffer, &info);
    for (uint32_t i = 0; i < repeats; i++) {
        VkDependencyInfo dependency = {
            .sType = VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
            .memoryBarrierCount = 1,
            .pMemoryBarriers = &written,
            .imageMemoryBarrierCount = elements,
            .pImageMemoryBarriers = barriers,
        };
        barrier(buffer, &dependency);
        copy(buffer, image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, image,
             VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, elements, copies);
        upload(buffer, (VkBuffer)(handle + 2), image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
               elements, uploads);
        download(buffer, image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, (VkBuffer)(handle + 2),
                 elements, uploads);
    }
    end(buffer);
    VkSemaphoreSubmitInfo wait = {
        .sType = VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO,
        .semaphore = (VkSemaphore)(handle + 3),
        .value = 7,
        .stageMask = VK_PIPELINE_STAGE_2_COPY_BIT,
    };
    VkSemaphoreSubmitInfo signal = wait;
    signal.value = 8;
    signal.stageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT;
    VkCommandBufferSubmitInfo command = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_SUBMIT_INFO,
        .commandBuffer = buffer,
    };
    VkSubmitInfo2 submission = {
        .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO_2,
        .waitSemaphoreInfoCount = 1,
        .pWaitSemaphoreInfos = &wait,
        .commandBufferInfoCount = 1,
        .pCommandBufferInfos = &command,
        .signalSemaphoreInfoCount = 1,
        .pSignalSemaphoreInfos = &signal,
    };
    submit((VkQueue)buffer, 1, &submission, (VkFence)(handle + 4));
}
