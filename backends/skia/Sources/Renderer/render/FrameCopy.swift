package import NucleusRendering
// Frame copies: an output's next presented frame copied, in that frame's own
// GPU submission, into a destination a consumer gave. A composited frame
// draws its copies after composing, in the recording that composes it; a
// frame scanned out directly copies the client buffer it showed, waiting on
// that buffer's acquire; and a frame that changes nothing copies what the
// output already shows. The GPU scales each copy to its destination's size.
// Pixels reach mapped memory on a worker, never on the renderer's thread.

internal import FrameExecution
package import FramePlanning
import RenderModel
import SkiaGraphiteBridge

#if canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif canImport(Darwin)
import Darwin
#endif

/// Where a frame copy puts its pixels.
package enum FrameCopyDestination<Target> {
    /// A GPU image the frame's submission draws the copy into. `retaining`
    /// owns the image's import and stays alive until the copy completes.
    case target(Target, retaining: AnyObject)
    /// Shared memory that a worker writes the copy's BGRA rows into once the
    /// GPU finishes it.
    case memory(FrameCopyMemory)
    /// BGRA rows the completion hands over, for a destination only the main
    /// actor may write, such as a `wl_shm` buffer under libwayland's access
    /// guard.
    case pixels
}

/// What a copy's target already shows, so that the copy draws only the rest.
package struct FrameCopyContents: Equatable, Sendable {
    /// The number of the output's frame the target holds.
    package var frame: UInt64
    /// The target's pixels that hold something else.
    package var stale: [FrameCopyRegion]

    package init(frame: UInt64, stale: [FrameCopyRegion]) {
        self.frame = frame
        self.stale = stale
    }
}

/// An image copies are drawn from: the output's frame it is, and what that
/// frame changed since the one before, in output pixels; nil for anything.
struct FrameCopySource {
    var frame: UInt64
    var changed: [FrameCopyRegion]?
}

/// A copy of an output's next frame.
package struct FrameCopyRequest<Target> {
    package var outputID: UInt64
    /// The output pixels the copy shows; nil for the whole output.
    package var source: FrameCopyRegion?
    /// The destination's size. The GPU scales `source` to fill it.
    package var width: Int32
    package var height: Int32
    package var destination: FrameCopyDestination<Target>
    /// The pointer image drawn over the copy, at its position in output
    /// pixels; nil for a copy without the pointer.
    package var cursor: OutputCursor?
    /// Whether the copy waits for a frame that changes what the output shows,
    /// rather than asking for a frame: a frame that draws nothing new leaves
    /// it waiting. `releaseWaitingFrameCopy` makes it take the next frame.
    package var waitsForChange: Bool
    /// What a `.target` destination holds already; nil when that is unknown.
    package var contents: FrameCopyContents?
    /// The lock generation in force when the copy was asked for. A frame of a
    /// scene published under an earlier one leaves the copy waiting: a frame
    /// asked for before the session locked can still be drawn after it.
    package var lockGeneration: UInt64

    package init(
        outputID: UInt64, source: FrameCopyRegion? = nil, width: Int32, height: Int32,
        destination: FrameCopyDestination<Target>, cursor: OutputCursor? = nil,
        waitsForChange: Bool = false, contents: FrameCopyContents? = nil,
        lockGeneration: UInt64 = 0
    ) {
        self.lockGeneration = lockGeneration
        self.outputID = outputID
        self.source = source
        self.width = width
        self.height = height
        self.destination = destination
        self.cursor = cursor
        self.waitsForChange = waitsForChange
        self.contents = contents
    }

    /// The target's pixels a copy of `shown` has to draw; nil for all of
    /// them.
    func repair(copying shown: FrameCopySource?) -> Region? {
        guard case .target = destination, let contents, let shown else { return nil }
        var changed: [FrameCopyRegion] = []
        if contents.frame != shown.frame {
            guard contents.frame &+ 1 == shown.frame, let latest = shown.changed else { return nil }
            changed = latest
        }
        if let cursor {
            changed.append(
                FrameCopyRegion(
                    x: cursor.x, y: cursor.y, width: cursor.width, height: cursor.height))
        }
        if let source {
            guard source.width == width, source.height == height else { return nil }
            for index in changed.indices {
                changed[index].x &-= source.x
                changed[index].y &-= source.y
            }
        }
        let whole = RegionRect(x: 0, y: 0, width: width, height: height)
        return Region(
            rectangles: (contents.stale + changed).compactMap {
                RegionRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
                    .intersection(whole)
            }
        ).bounded(to: FrameDamage.maximumRectangles)
    }
}

/// What became of a frame copy, which it reports once.
package enum FrameCopyOutcome {
    /// The copy's pixels are in place: in its target or memory, or, for a
    /// `.pixels` destination, in the rows given here.
    case copied(FrameCopyPixels?)
    /// The copy will not complete.
    case failed
}

/// Shared memory a frame copy writes rows into, mapped until the rows are
/// written: the owner can then seal it against writes. A worker writes it
/// while the GPU's readback holds the copy's rows; nothing else touches the
/// mapping meanwhile, and the writer's completion orders the unmap before the
/// copy reports.
@safe package final class FrameCopyMemory: @unchecked Sendable {
    private var mapping: UnsafeMutableRawPointer?
    private let mappedLength: Int
    private let offset: Int
    /// The bytes between the starts of consecutive rows.
    package let stride: Int
    /// The rows the memory holds.
    package let height: Int

    /// Map `stride * height` bytes of `fd` at `offset` for writing. Nil when
    /// the mapping fails or the sizes overflow.
    package init?(fd: Int32, offset: Int, stride: Int, height: Int) {
        guard offset >= 0, stride > 0, height > 0 else { return nil }
        let rows = stride.multipliedReportingOverflow(by: height)
        guard !rows.overflow else { return nil }
        let length = offset.addingReportingOverflow(rows.partialValue)
        guard !length.overflow else { return nil }
        #if os(Windows)
        // Windows has no descriptor-backed shared memory to copy into.
        return nil
        #else
        // Glibc imports the result as optional and Bionic as not, and Bionic
        // does not import `MAP_FAILED`: (void *)-1 on both.
        let result: UnsafeMutableRawPointer? = unsafe mmap(
            nil, length.partialValue, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0)
        guard let mapped = unsafe result,
            unsafe mapped != UnsafeMutableRawPointer(bitPattern: -1)
        else { return nil }
        unsafe self.mapping = mapped
        self.mappedLength = length.partialValue
        self.offset = offset
        self.stride = stride
        self.height = height
        #endif
    }

    deinit {
        unmap()
    }

    private func unmap() {
        guard let mapping = unsafe mapping else { return }
        #if !os(Windows)
        unsafe munmap(mapping, mappedLength)
        #endif
        unsafe self.mapping = nil
    }

    /// Write `pixels`' rows, then unmap. False when the rows do not fit or
    /// the memory was written already.
    fileprivate func write(_ pixels: FrameCopyPixels) -> Bool {
        defer { unmap() }
        guard let mapping = unsafe mapping, pixels.height <= height, pixels.width * 4 <= stride
        else { return false }
        let rows = unsafe UnsafeMutableRawBufferPointer(
            start: mapping.advanced(by: offset), count: stride * height)
        return unsafe pixels.copy(into: rows, stride: stride)
    }
}

/// Rows that Graphite read back.
///
/// Unchecked because it owns a C++ value. A completed readback publishes
/// immutable rows and retains its context, so only the scoped borrow crosses
/// into worker I/O.
@safe final class GraphiteRows: CopiedRows, @unchecked Sendable {
    private let readback: nucleus.skia.SurfaceReadback

    init(_ readback: nucleus.skia.SurfaceReadback) { unsafe self.readback = unsafe readback }

    var isComplete: Bool { unsafe readback.isComplete() }

    var rowBytes: Int { unsafe readback.rowBytes() }

    func withRows(_ body: (borrowing Span<UInt8>) -> Bool) -> Bool {
        withExtendedLifetime(self) {
            // Graphite bounds the borrowed span to the last visible byte.
            let rows = unsafe readback.rows()
            let pixels = unsafe Span<UInt8>(_unsafeStart: rows.__dataUnsafe(), count: rows.size())
            return !pixels.isEmpty && body(pixels)
        }
    }
}

/// Rows on their way into memory, and when they are there.
@safe enum PendingRows {
    /// Graphite reads them back in a submission of its own.
    case graphite(GraphiteRows)
    /// The composer's submission of `serial` writes them.
    case composed(any CopiedRows, serial: UInt64)

    func isComplete(completedSerial: UInt64) -> Bool {
        switch self {
        case .graphite(let rows): rows.isComplete
        case .composed(_, let serial): serial <= completedSerial
        }
    }

    var rows: any CopiedRows {
        switch self {
        case .graphite(let rows): rows
        case .composed(let rows, serial: _): rows
        }
    }
}

/// A finished copy's BGRA rows, premultiplied.
package final class FrameCopyPixels: Sendable {
    private let rows: any CopiedRows
    package let width: Int
    package let height: Int

    init(_ rows: any CopiedRows, width: Int, height: Int) {
        self.rows = rows
        self.width = width
        self.height = height
    }

    package var rowBytes: Int { rows.rowBytes }

    package func withRows(_ body: (borrowing Span<UInt8>) -> Bool) -> Bool { rows.withRows(body) }

    /// Copy the rows into `destination`, `stride` bytes apart. False when
    /// they do not fit or the device could not write them.
    package func copy(into destination: UnsafeMutableRawBufferPointer, stride: Int) -> Bool {
        let (width, height, rowBytes) = (width * 4, height, rowBytes)
        guard width > 0, height > 0, stride >= width, rowBytes >= width,
            destination.count >= stride * (height - 1) + width,
            let start = destination.baseAddress
        else { return false }
        return withRows { pixels in
            guard pixels.count >= rowBytes * (height - 1) + width else { return false }
            pixels.withUnsafeBytes { source in
                guard let from = source.baseAddress else { return }
                for row in 0..<height {
                    unsafe (start + row * stride).copyMemory(
                        from: from + row * rowBytes, byteCount: width)
                }
            }
            return true
        }
    }

    /// The rows tightly packed, for a consumer that keeps them.
    package func bytes() -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let copied = pixels.withUnsafeMutableBytes {
            unsafe copy(into: $0, stride: width * 4)
        }
        return copied ? pixels : nil
    }
}

/// Writes finished copies into their memory off the renderer's thread. A write
/// runs on the global executor; the render core collects what finished when
/// it polls its copies.
@safe final class FrameCopyWriter: @unchecked Sendable {
    private let synchronization = BlockingSynchronization()
    private var finished: [(id: UInt64, written: Bool)] = []

    func write(_ pixels: FrameCopyPixels, into memory: FrameCopyMemory, id: UInt64) {
        Task.detached(priority: .userInitiated) { [self] in
            let written = memory.write(pixels)
            synchronization.withLock { finished.append((id, written)) }
        }
    }

    /// The copies whose writes finished since the last call.
    func takeFinished() -> [(id: UInt64, written: Bool)] {
        synchronization.withLock {
            let taken = finished
            finished.removeAll()
            return taken
        }
    }
}
