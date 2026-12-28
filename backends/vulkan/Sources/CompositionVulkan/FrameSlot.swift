#if os(Linux) || os(Android) || os(Windows)
internal import Vulkan
internal import VulkanC

/// What one submission takes that the next can use again once it completes:
/// a command buffer, memory for the records and pixels it reads, and its hold
/// on every image.
@safe final class FrameSlot {
    /// Record and reset it through the slot, which keeps track.
    let commands: VulkanCommandSlot
    private let vkResetCommandPool: PFN_vkResetCommandPool
    /// Whether `commands` keeps a recording.
    private var isRecorded = false
    /// The timeline's value when the GPU is done with it; 0 before its first
    /// submission.
    var value: UInt64 = 0
    var retained: [AnyObject] = []
    /// Whether `timer` has a submission's time that nobody has read.
    var isTimed = false
    /// Made for the first submission to be timed.
    private(set) lazy var timer = SubmissionTimer(device)
    private let device: VulkanDeviceLifetime
    private(set) var memory: MappedBuffer?

    /// Buffers above this size go back when a frame needs far less.
    private static let kept = 1 << 20

    init(_ device: VulkanDeviceLifetime) throws(CompositionError) {
        guard let reset = unsafe device.dispatch.vkResetCommandPool else {
            throw .missingCommands
        }
        guard let commands = VulkanCommandSlot(device: device) else { throw .outOfMemory }
        self.commands = commands
        unsafe vkResetCommandPool = reset
        self.device = device
    }

    /// Record its commands, as `VulkanCommandSlot.record` does.
    func record(
        with commands: VK.EncodingCommands, _ body: (borrowing VulkanRecording) -> Void
    ) -> VkResult {
        isRecorded = true
        return self.commands.record(with: commands, body)
    }

    /// Let go of what it recorded. Nothing the slot submitted may still be
    /// running.
    ///
    /// Recording again lets go of it too, but then the painter has just
    /// submitted its work, and a driver can wait for the device there. NVIDIA's
    /// does for over 100 µs at low clocks.
    func reset() {
        guard isRecorded else { return }
        // Should this fail, recording again has yet to let go of it.
        isRecorded =
            unsafe vkResetCommandPool(device.handle, commands.pool.handle.raw, 0) != VK_SUCCESS
    }

    /// Hold at least `bytes` for a frame to fill. Nothing the slot submitted may
    /// still be running. Returns whether that took new memory.
    func reserve(_ bytes: Int) throws(CompositionError) -> Bool {
        if let memory, memory.bytes >= bytes, memory.bytes <= max(Self.kept, bytes * 4) {
            return false
        }
        guard bytes > 0 else { return false }
        memory = nil
        var size = 1 << 16
        while size < bytes { size *= 2 }
        memory = try MappedBuffer(device, for: .records, bytes: size)
        return true
    }
}
#endif
