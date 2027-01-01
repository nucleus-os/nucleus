import Dispatch
import Glibc
import Testing
@testable import WaylandServer

private extension ShmFile {
    func snapshot(_ layout: ShmLayout) throws -> [UInt8] {
        let destination = ShmDestination(capacity: layout.metadata.byteCount)
        try snapshot(layout, into: destination, reader: ShmReader())
        return destination.withPixels { bytes in bytes.indices.map { bytes[$0] } }
    }
}

extension WaylandResourceOwnershipTests {
    @Test func shmRowsAndShortTransfers() throws {
        let layout = try ShmLayout(format: 1, offset: 2, width: 1, height: 2, stride: 6, extent: 14)
        var positions: [Int] = []
        let complete = layout.transfer(sourceStride: layout.metadata.stride) { _, count, offset in
            positions.append(offset)
            if positions.count == 1 { errno = EINTR; return -1 }
            return min(count, 3)
        }
        #expect(complete)
        #expect(positions == [2, 2, 5, 8, 11])
        for stop in 0..<8 {
            var transferred = 0
            let result = layout.transfer(sourceStride: layout.metadata.stride) { _, _, _ in
                if transferred == stop { return 0 }
                transferred += 1
                return 1
            }
            #expect(!result)
        }
        #expect(throws: ShmFailure.geometry) {
            _ = try ShmLayout(
                format: 1, offset: .max, width: .max, height: .max, stride: .max, extent: .max)
        }
        #expect(throws: ShmFailure.format) {
            _ = try ShmLayout(format: 2, offset: 0, width: 1, height: 1, stride: 4, extent: 4)
        }
    }

    @Test func shmPositionalCaptureAndSnapshot() throws {
        let fd = unsafe memfd_create("shm-rows", UInt32(MFD_CLOEXEC))
        try #require(fd >= 0)
        let file = ShmFile(WaylandOwnedFileDescriptor(fd))
        let layout = try ShmLayout(format: 0, offset: 2, width: 1, height: 2, stride: 6, extent: 14)
        let seed = [UInt8](repeating: 99, count: 16)
        let written = seed.withUnsafeBytes { unsafe write(fd, $0.baseAddress, 16) }
        try #require(written == 16)
        try file.capture(layout, pixels: Array(1...12))
        #expect(lseek(fd, 0, SEEK_CUR) == 16)
        let whole = try ShmLayout(format: 0, offset: 0, width: 4, height: 1, stride: 16, extent: 16)
        let bytes = try file.snapshot(whole)
        #expect(bytes == [99, 99, 1, 2, 3, 4, 99, 99, 7, 8, 9, 10, 99, 99, 99, 99])
        // Rows that do not start on a pixel are stored packed.
        #expect(try file.snapshot(layout) == [1, 2, 3, 4, 7, 8, 9, 10])
        try #require(fcntl(fd, F_SETFL, O_APPEND) == 0)
        #expect(throws: ShmFailure.backing) { try file.capture(layout, pixels: Array(1...12)) }
        #expect(fcntl(fd, F_GETFL) & O_APPEND != 0)
        try #require(ftruncate(fd, 8) == 0)
        #expect(throws: ShmFailure.backing) { _ = try file.snapshot(layout) }
        _ = file
    }
}

extension WaylandResourceOwnershipTests {
    @Test func stalledShmWorkerDoesNotHoldAnotherClient() throws {
        let scheduler = try #require(WaylandScheduler())
        let workers = try #require(scheduler.shmWorkers())
        let display = WaylandAccounts()
        let slow = WaylandAccounts(parent: display, limits: [.operations: 2])
        let fast = WaylandAccounts(parent: display)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        var delivered: [Int] = []
        var retired: [Int] = []
        let ticket = workers.submit(
            accounts: slow, bytes: 16, retire: { retired.append(1) },
            work: { _ in
                _ = gate.wait(timeout: .now() + 5)
                return .success([UInt8](repeating: 1, count: 16))
            }, finish: { _ in delivered.append(1) })
        let pending = try #require(ticket)
        pending.cancel()
        let queued = workers.submit(
            accounts: slow, bytes: 8, retire: { retired.append(2) },
            work: { _ in .failure(.backing) }, finish: { _ in delivered.append(2) })
        try #require(queued != nil)
        let overflow = workers.submit(
            accounts: slow, bytes: 4, work: { _ in .failure(.backing) },
            finish: { _ in delivered.append(2) })
        #expect(overflow == nil)
        #expect(display.used[.snapshots] == 24)
        queued?.cancel()
        queued?.cancel()
        #expect(retired == [2])
        #expect(display.used[.snapshots] == 16)
        var held: ShmWorkers.Image?
        let peer = workers.submit(
            accounts: fast, bytes: 4, work: { _ in .success([2, 3, 4, 5]) },
            finish: {
                held = try? $0.get()
                delivered.append(3)
            })
        try #require(peer != nil)
        let deadline = ContinuousClock.now + .seconds(3)
        while delivered.isEmpty && ContinuousClock.now < deadline {
            try scheduler.dispatch()
            usleep(100)
        }
        #expect(delivered == [3])
        #expect(held?.pixels == [2, 3, 4, 5])
        #expect(display.used[.snapshots] == 20)
        held = nil
        #expect(display.used[.snapshots] == 16)
        #expect(retired == [2])
        gate.signal()
        while display.used[.operations] != 0 && ContinuousClock.now < deadline {
            try scheduler.dispatch()
            usleep(100)
        }
        #expect(retired == [2, 1])
        #expect(display.used[.operations] == 0)
        #expect(display.used[.snapshots] == 0)
        #expect(delivered == [3])
    }
}

extension WaylandResourceOwnershipTests {
    @Test func shmPoolSurvivesResourcesThroughLastAccess() throws {
        let scheduler = try #require(WaylandScheduler())
        let workers = try #require(scheduler.shmWorkers())
        let accounts = WaylandAccounts(parent: WaylandAccounts(), limits: [.pools: 16])
        var order: [Int] = []
        var image: WaylandShmSnapshot?
        let fd = unsafe memfd_create("shm-pool", UInt32(MFD_CLOEXEC))
        try #require(fd >= 0)
        do {
            let pool = try ShmPool(
                accounts: accounts, descriptor: WaylandOwnedFileDescriptor(fd), size: 8)
            try #require(ftruncate(fd, 16) == 0)
            #expect(throws: ShmPool.Failure.invalidSize) { try pool.resize(7) }
            #expect(throws: ShmPool.Failure.exhausted) { try pool.resize(17) }
            #expect(pool.extent == 8)
            try pool.resize(16)
            let validation = pool.validate(on: workers) { result in
                if case .success = result { order.append(1) }
            }
            try #require(validation != nil)
            let buffer = try ShmBuffer(
                pool: pool, format: 1, offset: 8, width: 2, height: 1, stride: 8)
            let write = buffer.capture(on: workers, pixels: Array(1...8)) { result in
                if case .success = result { order.append(2) }
            }
            try #require(write != nil)
            let read = buffer.snapshot(on: workers) { result in
                image = try? result.get()
                order.append(3)
            }
            try #require(read != nil)
        }
        #expect(accounts.used[.pools] == 16)
        #expect(accounts.used[.rights] == 1)
        #expect(accounts.used[.snapshots] == 16)
        let deadline = ContinuousClock.now + .seconds(3)
        while order.count < 3 && ContinuousClock.now < deadline {
            try scheduler.dispatch()
            usleep(100)
        }
        #expect(order == [1, 2, 3])
        #expect(image?.withPixels { bytes in bytes.indices.map { bytes[$0] } } == Array(1...8))
        #expect(accounts.used[.pools] == 0)
        #expect(accounts.used[.rights] == 0)
        #expect(accounts.used[.snapshots] == 8)
        image = nil
        #expect(workers.snapshots.idleBytes(for: accounts) == 8)
        workers.cancelAll(accounts)
        #expect(accounts.used[.snapshots] == 0)
    }
}

extension WaylandResourceOwnershipTests {
    @Test func shmRejectsUnsuitableFilesAndAccessModes() throws {
        let layout = try ShmLayout(format: 1, offset: 0, width: 1, height: 1, stride: 4, extent: 4)
        let device = unsafe open("/dev/zero", O_RDWR | O_CLOEXEC)
        try #require(device >= 0)
        let zero = ShmFile(WaylandOwnedFileDescriptor(device))
        #expect(throws: ShmFailure.backing) { _ = try zero.snapshot(layout) }
        var ends = [Int32](repeating: -1, count: 2)
        let status = unsafe pipe(&ends)
        try #require(status == 0)
        let stream = ShmFile(WaylandOwnedFileDescriptor(ends[0]))
        defer { _ = close(ends[1]) }
        #expect(throws: ShmFailure.backing) { _ = try stream.snapshot(layout) }

        let name = "/bitmeadow-shm-\(getpid())-\(UInt64.random(in: 0 ... .max))"
        let fd = unsafe shm_open(name, O_CREAT | O_EXCL | O_RDWR, 0o600)
        try #require(fd >= 0)
        defer { _ = unsafe shm_unlink(name) }
        let file = ShmFile(WaylandOwnedFileDescriptor(fd))
        try #require(ftruncate(fd, 4) == 0)
        let readFD = unsafe shm_open(name, O_RDONLY, 0)
        try #require(readFD >= 0)
        let reader = ShmFile(WaylandOwnedFileDescriptor(readFD))
        let writeFD = unsafe shm_open(name, O_WRONLY, 0)
        try #require(writeFD >= 0)
        let writer = ShmFile(WaylandOwnedFileDescriptor(writeFD))
        let pixels: [UInt8] = [1, 2, 3, 4]
        try file.capture(layout, pixels: pixels)
        let result = try reader.snapshot(layout)
        #expect(result == pixels)
        #expect(throws: ShmFailure.backing) { try reader.capture(layout, pixels: pixels) }
        #expect(throws: ShmFailure.backing) { _ = try writer.snapshot(layout) }
    }

    @Test func growingPoolAndNewSourceNeverReuseStalePixels() throws {
        let reader = ShmReader()
        let destination = ShmDestination(capacity: 4)
        let page = Int(getpagesize())
        for seed: UInt8 in [7, 31] {
            let fd = unsafe memfd_create("shm-grow", UInt32(MFD_CLOEXEC))
            try #require(fd >= 0)
            let pool = try ShmPool(
                accounts: WaylandAccounts(), descriptor: WaylandOwnedFileDescriptor(fd), size: 4)
            for offset in [0, page] {
                try #require(ftruncate(fd, offset + 4) == 0)
                if offset > 0 { try pool.resize(Int32(offset + 4)) }
                let buffer = try ShmBuffer(
                    pool: pool, format: 0, offset: Int32(offset), width: 1, height: 1, stride: 4)
                let pixels: [UInt8] = [seed, 2, 3, offset == 0 ? 4 : 5]
                try pool.file.capture(buffer.layout, pixels: pixels)
                try pool.file.snapshot(buffer.layout, into: destination, reader: reader)
                let result = destination.withPixels { bytes in bytes.indices.map { bytes[$0] } }
                #expect(result == pixels)
            }
        }
    }

    @Test func mappingsRebindAfterTheirCopierExits() throws {
        let fd = unsafe memfd_create("shm-rebind", UInt32(MFD_CLOEXEC))
        try #require(fd >= 0)
        let file = ShmFile(WaylandOwnedFileDescriptor(fd))
        try #require(ftruncate(fd, 4) == 0)
        let layout = try ShmLayout(format: 0, offset: 0, width: 1, height: 1, stride: 4, extent: 4)
        let destination = ShmDestination(capacity: 4)
        for seed: UInt8 in 1...8 {
            let pixels: [UInt8] = [seed, 2, 3, 255]
            try file.capture(layout, pixels: pixels)
            // Keep both mappings across replacement. The old token must
            // never retire a mapping on the new copier's socket.
            try file.snapshot(layout, into: destination, reader: ShmReader())
            let result = destination.withPixels { bytes in bytes.indices.map { bytes[$0] } }
            #expect(result == pixels)
        }
    }

    @Test func shmTruncationWithinPageAndPermanentWriteFailure() throws {
        let fd = unsafe memfd_create("shm-shrink", UInt32(MFD_CLOEXEC | MFD_ALLOW_SEALING))
        try #require(fd >= 0)
        let file = ShmFile(WaylandOwnedFileDescriptor(fd))
        let layout = try ShmLayout(format: 1, offset: 0, width: 1, height: 3, stride: 8, extent: 24)
        let destination = ShmDestination(capacity: 24)
        let reader = ShmReader()
        let source = ShmMapping()
        for stop in [1, 4, 8, 15, 20, 23] {
            try #require(ftruncate(fd, 24) == 0)
            try file.validate(extent: 24, writing: false)
            try #require(ftruncate(fd, stop) == 0)
            #expect(throws: ShmFailure.interruptedTransfer) {
                try destination.fill(layout, fd: fd, source: source, reader: reader)
            }
        }
        try #require(ftruncate(fd, 24) == 0)
        try #require(fcntl(fd, F_ADD_SEALS, Int32(F_SEAL_WRITE)) == 0)
        #expect(throws: ShmFailure.interruptedTransfer) {
            try file.capture(layout, pixels: [UInt8](repeating: 1, count: 24))
        }
    }
}

extension WaylandResourceOwnershipTests {
    @Test func failedWorkerNotificationUsesSchedulerReadiness() async throws {
        let scheduler = try #require(WaylandScheduler())
        let source = ShmWorkers(scheduler: scheduler, counter: WaylandCounter(write: { _ in EIO }))
        let workers = try #require(source)
        let accounts = WaylandAccounts()
        var deliveries = 0
        var retirements = 0
        let ticket = workers.submit(
            accounts: accounts, bytes: 4, retire: { retirements += 1 },
            work: { _ in .success([1, 2, 3, 4]) },
            finish: { result in
                deliveries += 1
                #expect((try? result.get().pixels) == [1, 2, 3, 4])
            })
        try #require(ticket != nil)
        let deadline = ContinuousClock.now + .seconds(5)
        while !scheduler.hasRunnableWork && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        try #require(scheduler.hasRunnableWork)
        var event = pollfd(fd: scheduler.descriptor, events: Int16(POLLIN), revents: 0)
        try #require(unsafe poll(&event, 1, 0) == 1)
        try scheduler.dispatch()
        try scheduler.dispatch()
        #expect(deliveries == 1)
        #expect(retirements == 1)
        #expect(accounts.used[.operations] == 0)
        #expect(accounts.used[.snapshots] == 0)
        #expect(!scheduler.hasRunnableWork)
    }

    @Test(arguments: [false, true])
    func terminalMailboxFailureRetiresWithoutDelivery(failRead: Bool) async throws {
        let broken = WaylandCounter(write: { _ in EIO })
        let scheduler = try #require(WaylandScheduler(counter: broken))
        let counter = failRead ? WaylandCounter(read: { _ in EIO }) : broken
        let workers = try #require(ShmWorkers(scheduler: scheduler, counter: counter))
        let accounts = WaylandAccounts()
        var retired = 0
        let job = workers.submit(
            accounts: accounts, bytes: 4, retire: { retired += 1 },
            work: { _ in .success([1, 2, 3, 4]) },
            finish: { _ in Issue.record("delivered after terminal notification failure") })
        try #require(job != nil)
        let deadline = ContinuousClock.now + .seconds(5)
        if failRead {
            var event = pollfd(fd: scheduler.descriptor, events: Int16(POLLIN), revents: 0)
            while unsafe poll(&event, 1, 0) == 0 && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(1))
            }
            #expect(throws: WaylandPoller.Failure.self) { try scheduler.dispatch() }
        }
        while retired == 0 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        try scheduler.dispatch()
        #expect(retired == 1)
        #expect(accounts.used[.operations] == 0)
        #expect(accounts.used[.snapshots] == 0)
        #expect(!scheduler.hasRunnableWork)
    }

    @Test func eachDeliveredTransferRestoresCreditWithoutYieldingTheMainActor() throws {
        let scheduler = try #require(WaylandScheduler())
        let workers = try #require(scheduler.shmWorkers())
        let accounts = WaylandAccounts(
            parent: WaylandAccounts(), limits: [.operations: 1, .snapshots: 4])
        let deadline = ContinuousClock.now + .seconds(5)
        for sequence in 0..<1000 {
            var done = false
            let job = workers.submit(
                accounts: accounts, bytes: 4, work: { _ in .success([1, 2, 3, 4]) },
                finish: { _ in done = true })
            try #require(job != nil)
            while !done && ContinuousClock.now < deadline { try scheduler.dispatch() }
            try #require(done)
            try #require(
                accounts.used[.operations] == 0,
                "operation still charged after delivery \(sequence)")
            try #require(
                accounts.used[.snapshots] == 0, "pixels still charged after delivery \(sequence)")
        }
    }
}

extension WaylandResourceOwnershipTests {
    @Test func schedulerShutdownRetiresQueuedAndActiveUsesExactlyOnce() async throws {
        var scheduler = WaylandScheduler()
        let workers = try #require(scheduler?.shmWorkers())
        let accounts = WaylandAccounts(parent: WaylandAccounts())
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        var retired: [Int] = []
        for number in 1...2 {
            let ticket = workers.submit(
                accounts: accounts, bytes: 4, retire: { retired.append(number) },
                work: { _ in
                    _ = gate.wait(timeout: .now() + 5)
                    return .success([1, 2, 3, 4])
                },
                finish: { _ in Issue.record("Delivered after scheduler shutdown") })
            try #require(ticket != nil)
        }
        scheduler = nil
        #expect(retired == [2])
        #expect(accounts.used[.snapshots] == 4)
        gate.signal()
        let deadline = ContinuousClock.now + .seconds(3)
        while retired.count < 2 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(retired == [2, 1])
        #expect(accounts.used[.operations] == 0)
        #expect(accounts.used[.snapshots] == 0)
        withExtendedLifetime(workers) {}
    }
}

extension WaylandResourceOwnershipTests {
    @Test func schedulerShutdownRetiresPostedTransferWithoutDelivery() throws {
        var scheduler = WaylandScheduler()
        let workers = try #require(scheduler?.shmWorkers())
        let accounts = WaylandAccounts(parent: WaylandAccounts())
        var retired = 0
        let ticket = workers.submit(
            accounts: accounts, bytes: 4, retire: { retired += 1 },
            work: { _ in .success([1, 2, 3, 4]) },
            finish: { _ in Issue.record("Delivered after scheduler shutdown") })
        try #require(ticket != nil)
        var wakeup = pollfd(fd: workers.descriptor, events: Int16(POLLIN), revents: 0)
        let ready = unsafe poll(&wakeup, 1, 3000)
        try #require(ready == 1)
        #expect(retired == 0)
        scheduler = nil
        #expect(retired == 1)
        #expect(accounts.used[.operations] == 0)
        #expect(accounts.used[.snapshots] == 0)
        withExtendedLifetime(workers) {}
    }
}

extension WaylandResourceOwnershipTests {
    @Test(arguments: [false, true])
    func captureRechecksBackingAfterPoolValidation(seal: Bool) throws {
        let scheduler = try #require(WaylandScheduler())
        let workers = try #require(scheduler.shmWorkers())
        let accounts = WaylandAccounts(parent: WaylandAccounts())
        let fd = unsafe memfd_create("capture-failure", UInt32(MFD_CLOEXEC | MFD_ALLOW_SEALING))
        try #require(fd >= 0)
        let pool = try ShmPool(
            accounts: accounts, descriptor: WaylandOwnedFileDescriptor(fd), size: 4)
        try #require(ftruncate(fd, 4) == 0)
        let buffer = try ShmBuffer(
            pool: pool, format: 1, offset: 0, width: 1, height: 1, stride: 4)
        var validated = false
        let validation = pool.validate(on: workers) { result in
            if case .success = result { validated = true }
        }
        try #require(validation != nil)
        let deadline = ContinuousClock.now + .seconds(3)
        while !validated && ContinuousClock.now < deadline {
            try scheduler.dispatch()
            usleep(100)
        }
        try #require(validated)
        if seal {
            try #require(fcntl(fd, F_ADD_SEALS, Int32(F_SEAL_WRITE)) == 0)
        } else {
            try #require(ftruncate(fd, 3) == 0)
        }
        var retired = 0
        var failures: [ShmFailure] = []
        let ticket = buffer.capture(
            on: workers, pixels: [1, 2, 3, 4], retire: { retired += 1 },
            finish: { result in
                #expect(retired == 1)
                switch result {
                case .failure(let error): failures.append(error)
                case .success: Issue.record("Failed destination reported ready")
                }
            })
        try #require(ticket != nil)
        while retired == 0 && ContinuousClock.now < deadline {
            try scheduler.dispatch()
            usleep(100)
        }
        #expect(retired == 1)
        #expect(failures == [seal ? .interruptedTransfer : .backing])
        #expect(accounts.used[.operations] == 0)
        #expect(accounts.used[.snapshots] == 0)
    }
}
