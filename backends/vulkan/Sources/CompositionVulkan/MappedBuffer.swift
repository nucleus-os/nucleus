#if os(Linux) || os(Android) || os(Windows)
internal import FrameExecution
internal import Vulkan
internal import VulkanC

/// A buffer that the CPU and the GPU take turns with, mapped for as long as it
/// is.
///
/// Unchecked because it holds a pointer. One side alone writes a buffer, and the
/// other reads it, or lets go of it on any thread, only once that is done.
@safe final class MappedBuffer: @unchecked Sendable {
    enum Purpose {
        /// The CPU writes it in order and the GPU reads it once.
        case records
        /// The GPU copies images into it for the CPU to read.
        case rows

        fileprivate var usage: VK.BufferUsageFlags {
            switch self {
            case .records: [.vertexBufferBit, .transferSrcBit]
            case .rows: .transferDstBit
            }
        }

        /// The memory to take, the best first. A device always has the last.
        fileprivate var memory: [VK.MemoryPropertyFlags] {
            switch self {
            case .records: [[.hostVisibleBit, .hostCoherentBit]]
            // The CPU reads tens of times slower what its caches do not hold.
            case .rows:
                [
                    [.hostVisibleBit, .hostCoherentBit, .hostCachedBit],
                    [.hostVisibleBit, .hostCoherentBit],
                ]
            }
        }
    }

    let buffer: VkOwned<VK.Buffer>
    let bytes: Int
    private let memory: VkOwned<VK.DeviceMemory>
    private let start: UnsafeMutableRawPointer

    init(
        _ device: VulkanDeviceLifetime, for purpose: Purpose, bytes: Int
    ) throws(CompositionError) {
        guard let map = unsafe device.dispatch.vkMapMemory else { throw .missingCommands }
        var info = unsafe VkBufferCreateInfo()
        unsafe info.size = UInt64(bytes)
        unsafe info.usage = purpose.usage.rawValue
        unsafe info.sharingMode = VK_SHARING_MODE_EXCLUSIVE
        guard let buffer = unsafe device.createBuffer(info: info) else { throw .outOfMemory }
        let memory = try device.allocateMemory(for: buffer, preferring: purpose.memory)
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

    /// Returns what `body` makes of the first `count` bytes.
    func read(_ count: Int, _ body: (borrowing Span<UInt8>) -> Bool) -> Bool {
        precondition(count <= bytes, "more to read than there is")
        return withExtendedLifetime(self) {
            let rows = unsafe Span<UInt8>(
                _unsafeStart: start.assumingMemoryBound(to: UInt8.self), count: count)
            return body(rows)
        }
    }
}

/// The rows of an image of four bytes to a pixel, one right after the other.
package final class ImageRows: CopiedRows {
    let width: Int32
    let height: Int32
    let memory: MappedBuffer

    static func bytes(width: Int32, height: Int32) -> Int { Int(width) * Int(height) * 4 }

    init(_ width: Int32, _ height: Int32, in memory: MappedBuffer) {
        self.width = width
        self.height = height
        self.memory = memory
    }

    package var rowBytes: Int { Int(width) * 4 }

    package func withRows(_ body: (borrowing Span<UInt8>) -> Bool) -> Bool {
        memory.read(Self.bytes(width: width, height: height), body)
    }
}
#endif
