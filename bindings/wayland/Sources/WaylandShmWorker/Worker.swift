import Glibc
import WaylandSocketC

/// Only this process dereferences client storage. A mapping is identified
/// by a parent-issued lifetime, independently of descriptor and wire IDs.
@safe private final class Mapping {
    let token: UInt64
    let size: Int
    @unsafe let base: UnsafeMutableRawPointer

    init?(_ token: UInt64, fd: Int32, size: Int, writable: Bool) {
        let protection = writable ? PROT_WRITE : PROT_READ
        guard let start = unsafe mmap(nil, size, protection, MAP_SHARED, fd, 0),
            unsafe start != MAP_FAILED
        else { return nil }
        unsafe base = start
        self.token = token
        self.size = size
    }

    deinit { _ = unsafe munmap(base, size) }
}

/// Keep one source and the two most recently used destinations hot.
/// A replacement pool, resize or slot eviction retires the old mapping.
private struct Copier {
    private var source: Mapping?
    private var current: Mapping?
    private var previous: Mapping?

    mutating func drop(_ token: UInt64) {
        if source?.token == token { source = nil }
        if current?.token == token { current = nil }
        if previous?.token == token { previous = nil }
    }

    mutating func copy(_ job: inout WaylandShmRequest, from input: Int32, to output: Int32) -> Bool
    {
        defer {
            _ = close(input)
            _ = close(output)
        }
        let offset = Int(job.offset)
        let stride = Int(job.stride)
        let outputStride = Int(job.destination_stride)
        let width = Int(job.row_bytes)
        let height = Int(job.height)
        guard width > 0, width <= outputStride, outputStride <= stride, height > 0,
            height <= (Int(Int32.max) - offset) / stride
        else { return false }
        let size = height * stride
        let outputSize = height * outputStride
        if source?.token != job.source || (source?.size ?? 0) < offset + size {
            source = Mapping(job.source, fd: input, size: offset + size, writable: false)
        }
        if previous?.token == job.destination { swap(&current, &previous) }
        if current?.token != job.destination {
            previous = current
            current = nil
        }
        // A different worker may first have used this storage for a
        // larger image. Grow this process's mapping on demand.
        if (current?.size ?? 0) < outputSize {
            current = Mapping(job.destination, fd: output, size: outputSize, writable: true)
        }
        guard let source, let current else { return false }
        // The parent has checked file type, access and extent. The bounded
        // ranges below fit both mappings; a racing shrink ends this process.
        let src = unsafe source.base.advanced(by: offset)
        let dst = unsafe current.base
        func transfer(_ first: Int, _ end: Int) {
            if width == stride {
                let start = first * stride
                unsafe memcpy(
                    dst.advanced(by: start), src.advanced(by: start), (end - first) * stride)
            } else {
                for row in first..<end {
                    let start = row * outputStride
                    unsafe memcpy(dst.advanced(by: start), src.advanced(by: row * stride), width)
                    unsafe memset(dst.advanced(by: start + width), 0, outputStride - width)
                }
            }
        }
        if job.count == 0 {
            transfer(0, height)
        } else {
            var last = 0
            for index in 0..<job.count {
                let band = unsafe wayland_shm_band(&job, index)
                let first = Int(band.first)
                let end = Int(band.end)
                guard last <= first, first < end, end <= height else { return false }
                transfer(first, end)
                last = end
            }
        }
        // A shrink within the final page need not raise SIGBUS.
        var info = stat()
        return unsafe fstat(input, &info) == 0 && info.st_size >= offset + size
    }
}

@main
private enum Worker {
    static func main() {
        guard wayland_shm_prepare() != 0 else { return }
        var copier = Copier()
        var job = WaylandShmRequest()
        var reply = WaylandShmReply()
        var input: Int32 = -1
        var output: Int32 = -1
        while unsafe wayland_shm_take(&job, &input, &output, &reply) != 0 {
            if job.destination == 0 {
                copier.drop(job.source)
            } else if !copier.copy(&job, from: input, to: output)
                || wayland_shm_finish(reply) == 0
            {
                return
            }
        }
    }
}
