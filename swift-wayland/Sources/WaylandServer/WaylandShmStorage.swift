import Glibc
import WaylandSocketC

enum ShmFailure: Error, Equatable {
    case format, geometry, backing, interruptedTransfer
}

/// XML arguments are signed 32-bit. Widen before arithmetic. Both products
/// and their sum with the offset fit in a Linux x86_64 Int.
struct ShmLayout: Sendable {
    let offset: Int
    let metadata: WaylandShmMetadata
    var rowBytes: Int { metadata.width * 4 }
    var end: Int { offset + metadata.byteCount }

    init(format: UInt32, offset: Int32, width: Int32, height: Int32, stride: Int32, extent: Int32)
        throws(ShmFailure)
    {
        guard format == 0 || format == 1 else { throw .format }
        guard offset >= 0, Int(stride) >= Int(width) * 4,
            let metadata = WaylandShmMetadata(
                format: format, width: width, height: height, stride: stride),
            Int(offset) + metadata.byteCount <= Int(extent)
        else { throw .geometry }
        self.offset = Int(offset)
        self.metadata = metadata
    }
}

/// Only worker code touches the file. A buffer retains this independently
/// of the protocol pool and each transfer retains it independently of the buffer.
final class ShmFile: Sendable {
    private let fd: Int32
    @MainActor init(_ descriptor: consuming WaylandOwnedFileDescriptor) {
        fd = descriptor.take()
    }
    deinit { _ = close(fd) }

    func validate(extent: Int, writing: Bool) throws(ShmFailure) {
        var info = stat()
        var fs = statfs()
        let flags = fcntl(fd, F_GETFL)
        guard extent > 0, flags >= 0, flags & O_PATH == 0,
            writing
                ? (flags & O_ACCMODE != O_RDONLY && flags & O_APPEND == 0)
                : flags & O_ACCMODE != O_WRONLY,
            unsafe fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            info.st_size >= extent, unsafe fstatfs(fd, &fs) == 0, fs.f_type == TMPFS_MAGIC
        else { throw .backing }
    }

    func snapshot(_ layout: ShmLayout) throws(ShmFailure) -> [UInt8] {
        try validate(extent: layout.end, writing: false)
        var pixels = [UInt8](repeating: 0, count: layout.metadata.byteCount)
        let ok = pixels.withUnsafeMutableBytes { bytes in
            layout.transfer { index, count, position in
                unsafe pread(fd, bytes.baseAddress!.advanced(by: index), count, position)
            }
        }
        guard ok else { throw .interruptedTransfer }
        return pixels
    }

    func capture(_ layout: ShmLayout, pixels: [UInt8]) throws(ShmFailure) {
        guard pixels.count == layout.metadata.byteCount else { throw .geometry }
        try validate(extent: layout.end, writing: true)
        let ok = pixels.withUnsafeBytes { bytes in
            layout.transfer { index, count, position in
                // F_SETFL on another copy of this file description can
                // enable append after validation. Override it per syscall.
                var vector = unsafe iovec(
                    iov_base: UnsafeMutableRawPointer(
                        mutating: bytes.baseAddress!.advanced(by: index)), iov_len: count)
                return unsafe pwritev2(fd, &vector, 1, position, RWF_NOAPPEND)
            }
        }
        guard ok else { throw .interruptedTransfer }
        try validate(extent: layout.end, writing: true)
    }
}

extension ShmLayout {
    /// Contiguous images take one syscall in the common case. Never read
    /// client padding or overwrite bytes outside the capture rectangle.
    func transfer(_ step: (Int, Int, Int) -> Int) -> Bool {
        let stride = metadata.stride
        let size = rowBytes == stride ? metadata.byteCount : rowBytes
        var row = 0
        while row < metadata.byteCount {
            var index = row
            while index < row + size {
                let remaining = row + size - index
                let n = step(index, remaining, offset + index)
                if n == -1 && errno == EINTR { continue }
                guard n > 0, n <= remaining else { return false }
                index += n
            }
            if size == metadata.byteCount { break }
            row += stride
        }
        return true
    }
}
