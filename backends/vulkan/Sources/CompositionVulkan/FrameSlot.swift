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
    private(set) var memory: Memory?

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
        memory = try Memory(device, bytes: size)
        return true
    }

    /// A buffer the CPU writes and the GPU reads, mapped for as long as it is.
    @safe final class Memory {
        let buffer: VkOwned<VK.Buffer>
        let bytes: Int
        private let memory: VkOwned<VK.DeviceMemory>
        private let start: UnsafeMutableRawPointer

        init(_ device: VulkanDeviceLifetime, bytes: Int) throws(CompositionError) {
            guard let map = unsafe device.dispatch.vkMapMemory else { throw .missingCommands }
            var info = unsafe VkBufferCreateInfo()
            unsafe info.size = UInt64(bytes)
            let usage: VK.BufferUsageFlags = [.vertexBufferBit, .transferSrcBit]
            unsafe info.usage = usage.rawValue
            unsafe info.sharingMode = VK_SHARING_MODE_EXCLUSIVE
            guard let buffer = unsafe device.createBuffer(info: info) else { throw .outOfMemory }
            let memory = try device.allocateMemory(for: buffer)
            var start: UnsafeMutableRawPointer?
            try device.check(
                unsafe map(device.handle, memory.handle.raw, 0, UInt64(bytes), 0, &start),
                .vkMapMemory)
            unsafe self.start = start!
            self.buffer = buffer
            self.memory = memory
            self.bytes = bytes
        }

        /// Copy `values` in from `offset` on.
        func write<T: BitwiseCopyable>(_ values: [T], at offset: Int) {
            values.withUnsafeBytes { source in
                guard let from = source.baseAddress else { return }
                precondition(offset >= 0 && offset + source.count <= bytes, "no room to write")
                unsafe (start + offset).copyMemory(from: from, byteCount: source.count)
            }
        }
    }
}
#endif
