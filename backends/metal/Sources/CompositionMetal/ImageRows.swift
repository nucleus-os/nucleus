internal import FrameExecution
package import Metal

/// Memory that a submission copies pixels into for the CPU to read.
package final class RowMemory {
    let buffer: any MTLBuffer

    /// Nil when there is no memory for `bytes`.
    package init?(_ bytes: Int, on device: any MTLDevice) {
        guard let buffer = device.makeBuffer(length: bytes, options: .storageModeShared)
        else { return nil }
        self.buffer = buffer
    }
}

/// The rows of an image that a submission copies: 8-bit pixels, blue first.
/// Whoever holds this keeps others from the memory. The GPU alone writes that,
/// before the submission completes, and any thread may read it afterwards.
package final class ImageRows: CopiedRows, @unchecked Sendable {
    let width: Int
    let height: Int
    private let memory: RowMemory
    var buffer: any MTLBuffer { memory.buffer }

    package var rowBytes: Int { width * 4 }

    /// `memory` has room for them, and nobody else uses it.
    package init(_ width: Int32, _ height: Int32, in memory: RowMemory) {
        precondition(memory.buffer.length >= Self.bytes(width: width, height: height))
        self.width = Int(width)
        self.height = Int(height)
        self.memory = memory
    }

    package static func bytes(width: Int32, height: Int32) -> Int { Int(width) * Int(height) * 4 }

    package func withRows(_ body: (borrowing Span<UInt8>) -> Bool) -> Bool {
        withExtendedLifetime(memory) {
            let rows = unsafe Span<UInt8>(
                _unsafeStart: buffer.contents().assumingMemoryBound(to: UInt8.self),
                count: height * rowBytes)
            return body(rows)
        }
    }
}
