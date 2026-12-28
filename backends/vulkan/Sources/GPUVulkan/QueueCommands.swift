#if os(Linux) || os(Android) || os(Windows)
internal import Vulkan
internal import VulkanC

/// A successful lookup binds these functions to one owner. Callers still
/// serialize queue and pool access and retain the parent through each use.
@safe internal final class QueueCommands {
    let vkAllocateDescriptorSets: PFN_vkAllocateDescriptorSets
    let vkCmdBindDescriptorSets: PFN_vkCmdBindDescriptorSets
    let vkCreateDescriptorPool: PFN_vkCreateDescriptorPool
    let vkDestroyDescriptorPool: PFN_vkDestroyDescriptorPool
    let vkResetDescriptorPool: PFN_vkResetDescriptorPool
    let vkUpdateDescriptorSets: PFN_vkUpdateDescriptorSets
    let vkBeginCommandBuffer: PFN_vkBeginCommandBuffer
    let vkCmdBeginRendering: PFN_vkCmdBeginRendering
    let vkCmdBindIndexBuffer: PFN_vkCmdBindIndexBuffer
    let vkCmdBindPipeline: PFN_vkCmdBindPipeline
    let vkCmdDraw: PFN_vkCmdDraw
    let vkCmdDrawIndexed: PFN_vkCmdDrawIndexed
    let vkCmdEndRendering: PFN_vkCmdEndRendering
    let vkCmdPipelineBarrier2: PFN_vkCmdPipelineBarrier2
    let vkCmdSetFrontFace: PFN_vkCmdSetFrontFace
    let vkCmdSetPrimitiveTopology: PFN_vkCmdSetPrimitiveTopology
    let vkCmdSetScissor: PFN_vkCmdSetScissor
    let vkCmdSetViewport: PFN_vkCmdSetViewport
    let vkCreateSemaphore: PFN_vkCreateSemaphore
    let vkDestroySemaphore: PFN_vkDestroySemaphore
    let vkDeviceWaitIdle: PFN_vkDeviceWaitIdle
    let vkEndCommandBuffer: PFN_vkEndCommandBuffer
    let vkGetSemaphoreCounterValue: PFN_vkGetSemaphoreCounterValue
    #if !os(Windows)
    let vkGetSemaphoreFdKHR: PFN_vkGetSemaphoreFdKHR
    #endif
    let vkQueueSubmit2: PFN_vkQueueSubmit2
    let vkWaitSemaphores: PFN_vkWaitSemaphores

    init?(_ table: VK.DeviceDispatch) {
        guard let vkAllocateDescriptorSets = unsafe table.vkAllocateDescriptorSets else {
            return nil
        }
        unsafe self.vkAllocateDescriptorSets = vkAllocateDescriptorSets
        guard let vkCmdBindDescriptorSets = unsafe table.vkCmdBindDescriptorSets else { return nil }
        unsafe self.vkCmdBindDescriptorSets = vkCmdBindDescriptorSets
        guard let vkCreateDescriptorPool = unsafe table.vkCreateDescriptorPool else { return nil }
        unsafe self.vkCreateDescriptorPool = vkCreateDescriptorPool
        guard let vkDestroyDescriptorPool = unsafe table.vkDestroyDescriptorPool else { return nil }
        unsafe self.vkDestroyDescriptorPool = vkDestroyDescriptorPool
        guard let vkResetDescriptorPool = unsafe table.vkResetDescriptorPool else { return nil }
        unsafe self.vkResetDescriptorPool = vkResetDescriptorPool
        guard let vkUpdateDescriptorSets = unsafe table.vkUpdateDescriptorSets else { return nil }
        unsafe self.vkUpdateDescriptorSets = vkUpdateDescriptorSets
        guard let vkBeginCommandBuffer = unsafe table.vkBeginCommandBuffer else { return nil }
        unsafe self.vkBeginCommandBuffer = vkBeginCommandBuffer
        guard let vkCmdBeginRendering = unsafe table.vkCmdBeginRendering else { return nil }
        unsafe self.vkCmdBeginRendering = vkCmdBeginRendering
        guard let vkCmdBindIndexBuffer = unsafe table.vkCmdBindIndexBuffer else { return nil }
        unsafe self.vkCmdBindIndexBuffer = vkCmdBindIndexBuffer
        guard let vkCmdBindPipeline = unsafe table.vkCmdBindPipeline else { return nil }
        unsafe self.vkCmdBindPipeline = vkCmdBindPipeline
        guard let vkCmdDraw = unsafe table.vkCmdDraw else { return nil }
        unsafe self.vkCmdDraw = vkCmdDraw
        guard let vkCmdDrawIndexed = unsafe table.vkCmdDrawIndexed else { return nil }
        unsafe self.vkCmdDrawIndexed = vkCmdDrawIndexed
        guard let vkCmdEndRendering = unsafe table.vkCmdEndRendering else { return nil }
        unsafe self.vkCmdEndRendering = vkCmdEndRendering
        guard let vkCmdPipelineBarrier2 = unsafe table.vkCmdPipelineBarrier2 else { return nil }
        unsafe self.vkCmdPipelineBarrier2 = vkCmdPipelineBarrier2
        guard let vkCmdSetFrontFace = unsafe table.vkCmdSetFrontFace else { return nil }
        unsafe self.vkCmdSetFrontFace = vkCmdSetFrontFace
        guard let vkCmdSetPrimitiveTopology = unsafe table.vkCmdSetPrimitiveTopology else {
            return nil
        }
        unsafe self.vkCmdSetPrimitiveTopology = vkCmdSetPrimitiveTopology
        guard let vkCmdSetScissor = unsafe table.vkCmdSetScissor else { return nil }
        unsafe self.vkCmdSetScissor = vkCmdSetScissor
        guard let vkCmdSetViewport = unsafe table.vkCmdSetViewport else { return nil }
        unsafe self.vkCmdSetViewport = vkCmdSetViewport
        guard let vkCreateSemaphore = unsafe table.vkCreateSemaphore else { return nil }
        unsafe self.vkCreateSemaphore = vkCreateSemaphore
        guard let vkDestroySemaphore = unsafe table.vkDestroySemaphore else { return nil }
        unsafe self.vkDestroySemaphore = vkDestroySemaphore
        guard let vkDeviceWaitIdle = unsafe table.vkDeviceWaitIdle else { return nil }
        unsafe self.vkDeviceWaitIdle = vkDeviceWaitIdle
        guard let vkEndCommandBuffer = unsafe table.vkEndCommandBuffer else { return nil }
        unsafe self.vkEndCommandBuffer = vkEndCommandBuffer
        guard let vkGetSemaphoreCounterValue = unsafe table.vkGetSemaphoreCounterValue else {
            return nil
        }
        unsafe self.vkGetSemaphoreCounterValue = vkGetSemaphoreCounterValue
        #if !os(Windows)
        guard let vkGetSemaphoreFdKHR = unsafe table.vkGetSemaphoreFdKHR else { return nil }
        unsafe self.vkGetSemaphoreFdKHR = vkGetSemaphoreFdKHR
        #endif
        guard let vkQueueSubmit2 = unsafe table.vkQueueSubmit2 else { return nil }
        unsafe self.vkQueueSubmit2 = vkQueueSubmit2
        guard let vkWaitSemaphores = unsafe table.vkWaitSemaphores else { return nil }
        unsafe self.vkWaitSemaphores = vkWaitSemaphores
    }
}
#endif
