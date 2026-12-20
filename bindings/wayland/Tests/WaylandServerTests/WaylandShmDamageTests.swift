import Glibc
import Testing
@testable import WaylandServer

extension WaylandResourceOwnershipTests {
    /// Six bytes of padding put every other row off a pixel's start, so those
    /// snapshots are packed.
    @Test(arguments: [0, 6, 8])
    func alternatingSnapshotsMatchEveryByteOfAFullImage(padding: Int) throws {
        let scheduler = try #require(WaylandScheduler())
        let workers = try #require(scheduler.shmWorkers())
        let accounts = WaylandAccounts()
        let width = 48, height = 96
        let stride = width * 4 + padding
        let size = height * stride
        let fd = unsafe memfd_create("alternating", UInt32(MFD_CLOEXEC))
        try #require(fd >= 0)
        let pool = try ShmPool(
            accounts: accounts, descriptor: WaylandOwnedFileDescriptor(fd), size: Int32(size * 2))
        try #require(ftruncate(fd, size * 2) == 0)
        let buffers = try [0, size].map {
            try ShmBuffer(
                pool: pool, format: 1, offset: Int32($0), width: Int32(width),
                height: Int32(height), stride: Int32(stride))
        }
        var current: WaylandShmSnapshot?
        var previous: WaylandShmUpdate?
        var oracle = [UInt8](repeating: 0, count: size)
        for frame in 0..<20 {
            let buffer = buffers[frame % 2]
            let rows: [Range<Int>]
            switch frame {
            case 0, 1, 16: rows = [0..<height]
            case 2...5: rows = [3..<7]
            case 6...9: rows = [10..<11, 78..<82]
            case 10...13: rows = [12..<36]
            case 14: rows = []
            case 15: rows = (0..<33).map { ($0 * 2)..<($0 * 2 + 1) }
            default: rows = [frame..<(frame + 1)]
            }
            if (10...13).contains(frame) {
                for y in 12..<35 {
                    for x in 0..<(width * 4) {
                        oracle[y * stride + x] = oracle[(y + 1) * stride + x]
                    }
                }
            }
            for band in rows.isEmpty ? [0..<height] : rows {
                for y in band {
                    if (10...13).contains(frame) && y != 35 { continue }
                    let columns = (2...5).contains(frame) ? 8..<12 : 0..<(width * 4)
                    for x in columns {
                        oracle[y * stride + x] = UInt8(truncatingIfNeeded: x + 7 * y + frame)
                    }
                }
            }
            var input = oracle
            for y in 0..<height {
                for x in (width * 4)..<stride { input[y * stride + x] = 0xee }
            }
            let count = input.withUnsafeBytes {
                unsafe pwrite(fd, $0.baseAddress, $0.count, buffer.layout.offset)
            }
            try #require(count == size)
            let update = WaylandShmUpdate(
                metadata: buffer.layout.metadata, rows: rows, after: previous)
            previous = update
            var result: Result<WaylandShmSnapshot, ShmFailure>?
            let ticket = buffer.snapshot(on: workers, update: update) { result = $0 }
            try #require(ticket != nil)
            let deadline = ContinuousClock.now + .seconds(3)
            while result == nil && ContinuousClock.now < deadline { try scheduler.dispatch() }
            let next = try #require(result).get()
            withExtendedLifetime(current) {
                let stored = next.metadata.stride
                #expect(stored == (padding == 6 ? width * 4 : stride))
                let equal = next.withPixels { pixels in
                    pixels.count == height * stored
                        && pixels.indices.allSatisfy {
                            pixels[$0] == oracle[$0 / stored * stride + $0 % stored]
                        }
                }
                #expect(equal)
                let expectedRows =
                    switch frame {
                    case 3...5: 4
                    case 6: 9
                    case 7...9: 5
                    case 10: 29
                    case 11...13: 24
                    case 18, 19: 2
                    default: height
                    }
                #expect(next.bytesRead == expectedRows * width * 4)
            }
            current = next
        }
    }

    @Test func onlyCompletedMatchingGenerationsCanRepairASlot() throws {
        let cache = ShmSnapshotCache()
        let accounts = WaylandAccounts()
        let layout = try ShmLayout(format: 1, offset: 0, width: 1, height: 4, stride: 4, extent: 16)
        let metadata = layout.metadata
        let first = WaylandShmUpdate(metadata: metadata, rows: [], after: nil)
        let second = WaylandShmUpdate(metadata: metadata, rows: [0..<1], after: first)
        let third = WaylandShmUpdate(metadata: metadata, rows: [2..<3], after: second)
        let fourth = WaylandShmUpdate(metadata: metadata, rows: [1..<3], after: third)
        #expect(third.repair(since: first.generation) == [0..<1, 2..<3])
        #expect(fourth.repair(since: first.generation) == nil)
        #expect(fourth.repair(since: second.generation) == [1..<3])
        let other = WaylandShmUpdate(metadata: metadata, rows: [0..<1], after: nil)
        #expect(second.repair(since: other.generation) == nil)
        let changed = try ShmLayout(
            format: 0, offset: 0, width: 1, height: 4, stride: 4, extent: 16)
        let reset = WaylandShmUpdate(metadata: changed.metadata, rows: [1..<3], after: first)
        #expect(reset.repair(since: first.generation) == nil)
        let fd = unsafe memfd_create("partial-read", UInt32(MFD_CLOEXEC))
        try #require(fd >= 0)
        let file = ShmFile(WaylandOwnedFileDescriptor(fd))
        try #require(ftruncate(fd, 16) == 0)
        do {
            let snapshot = try #require(cache.acquire(accounts, layout: layout))
            #expect(snapshot.begin(first) == nil)
            try file.snapshot(layout, into: snapshot.destination, reader: ShmReader())
            snapshot.filled(first)
        }
        do {
            let snapshot = try #require(cache.acquire(accounts, layout: layout))
            let rows = try #require(snapshot.begin(second))
            #expect(rows == [0..<1])
            try file.validate(extent: layout.end, writing: false)
            try #require(ftruncate(fd, 2) == 0)
            #expect(throws: ShmFailure.interruptedTransfer) {
                try snapshot.destination.fill(
                    layout, fd: fd, source: ShmMapping(), reader: ShmReader(), rows: rows)
            }
        }
        let snapshot = try #require(cache.acquire(accounts, layout: layout))
        #expect(snapshot.begin(third) == nil)
        try #require(ftruncate(fd, 16) == 0)
        try file.capture(layout, pixels: Array(1...16))
        try file.snapshot(layout, into: snapshot.destination, reader: ShmReader())
        #expect(snapshot.withPixels { bytes in bytes.indices.map { bytes[$0] } } == Array(1...16))
    }
}
