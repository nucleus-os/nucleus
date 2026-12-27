import RendererVulkan
import Vulkan
import VulkanC

/// Holds a device's queue where a test closes it. What is submitted behind a
/// closed gate stays unfinished until the test opens that gate, so a test can
/// have any number of submissions outstanding and decide when each finishes.
///
/// Open every gate before anything waits for the device to go idle.
@safe final class QueueGate {
    private let device: VulkanDeviceLifetime
    private let semaphore: VkOwned<VK.Semaphore>
    private let encoding: VK.EncodingCommands
    private let commands: VK.DeviceDispatch
    /// Gates are numbered from one, in the order they close.
    private(set) var closed: UInt64 = 0
    private(set) var opened: UInt64 = 0

    init(_ device: VulkanDeviceLifetime) throws {
        self.device = device
        let loader = try unsafe requireValue(
            device.instance.dispatch.vkGetDeviceProcAddr, "no device loader")
        commands = unsafe VK.DeviceDispatch(
            device.handle,
            commands: [.vkCreateSemaphore, .vkDestroySemaphore, .vkSignalSemaphore],
            loader: loader)
        encoding = try requireValue(
            VK.EncodingCommands(device.dispatch), "the device lacks its commands")
        guard let create = unsafe commands.vkCreateSemaphore,
            let destroy = unsafe commands.vkDestroySemaphore
        else { throw VulkanLaneTestFailure.requirement("no semaphore commands") }
        var type = unsafe VkSemaphoreTypeCreateInfo()
        unsafe type.sType = VK_STRUCTURE_TYPE_SEMAPHORE_TYPE_CREATE_INFO
        unsafe type.semaphoreType = VK_SEMAPHORE_TYPE_TIMELINE
        var info = unsafe VkSemaphoreCreateInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO
        var made: VkSemaphore?
        let result = withUnsafePointer(to: &type) { type in
            unsafe info.pNext = UnsafeRawPointer(type)
            return unsafe create(device.handle, &info, nil, &made)
        }
        guard result == VK_SUCCESS, let made = unsafe made else {
            throw VulkanLaneTestFailure.requirement("no timeline semaphore")
        }
        unsafe semaphore = VkOwned(adopting: VK.Semaphore(made), device: device) {
            unsafe destroy($0, $1.raw, nil)
        }
    }

    /// Hold back whatever is submitted from now on.
    func close() throws {
        closed += 1
        let waits: [1 of VkSemaphoreSubmitInfo] = unsafe [
            VkSemaphoreSubmitInfo(
                semaphore: semaphore.handle, value: closed, stageMask: .allCommandsBit,
                deviceIndex: 0)
        ]
        let result = unsafe encoding.queueSubmit2(
            device.graphicsQueue, waitSemaphoreInfos: waits.span, fence: nil)
        try requireTrue(result == VK_SUCCESS, "the queue took no gate")
    }

    /// Let through what waits behind every gate up to `gate`.
    func open(through gate: UInt64) {
        guard gate > opened, let signal = unsafe commands.vkSignalSemaphore else { return }
        var info = unsafe VkSemaphoreSignalInfo()
        unsafe info.sType = VK_STRUCTURE_TYPE_SEMAPHORE_SIGNAL_INFO
        unsafe info.semaphore = semaphore.handle.raw
        unsafe info.value = gate
        guard unsafe signal(device.handle, &info) == VK_SUCCESS else { return }
        opened = gate
    }

    /// Let everything through.
    func openAll() { open(through: closed) }
}
