/// The protocol resource is one reference. Each buffer and each queued
/// access retains the same backing and the full declared pool reservation.
@MainActor
package final class ShmPool {
    enum Failure: Error { case invalidSize, exhausted }
    let accounts: WaylandAccounts
    let file: ShmFile
    private let right: WaylandCharge
    private(set) var extent: Int32

    init(accounts: WaylandAccounts, descriptor: consuming WaylandOwnedFileDescriptor, size: Int32)
        throws(Failure)
    {
        guard size > 0 else { throw .invalidSize }
        guard let right = WaylandCharge(accounts, .rights), accounts.reserve(.pools, Int(size))
        else { throw .exhausted }
        self.accounts = accounts
        self.right = right
        extent = size
        file = ShmFile(descriptor)
    }

    isolated deinit { accounts.release(.pools, Int(extent)) }

    func resize(_ size: Int32) throws(Failure) {
        guard size > extent else { throw .invalidSize }
        guard accounts.reserve(.pools, Int(size - extent)) else { throw .exhausted }
        extent = size
    }

    func validate(
        on workers: ShmWorkers,
        finish: @escaping @MainActor @Sendable (Result<Void, ShmFailure>) -> Void
    ) -> ShmWorkers.Ticket? {
        workers.submit(
            accounts: accounts, bytes: 0, pool: self,
            work: { [file, extent] _ in
                do throws(ShmFailure) {
                    try file.validate(extent: Int(extent), writing: false)
                    return .success([])
                } catch { return .failure(error) }
            },
            finish: { result in
                finish(result.map { _ in () })
            })
    }
}

@MainActor
struct ShmBuffer {
    private let pool: ShmPool
    let layout: ShmLayout
    var disconnected: Bool { pool.accounts.disconnected }

    init(pool: ShmPool, format: UInt32, offset: Int32, width: Int32, height: Int32, stride: Int32)
        throws(ShmFailure)
    {
        self.pool = pool
        layout = try ShmLayout(
            format: format, offset: offset, width: width, height: height, stride: stride,
            extent: pool.extent)
    }

    func snapshot(
        on workers: ShmWorkers, update: WaylandShmUpdate? = nil,
        retire: @escaping @MainActor () -> Void = {},
        finish: @escaping @MainActor @Sendable (Result<WaylandShmSnapshot, ShmFailure>) -> Void
    ) -> ShmWorkers.Ticket? {
        guard update == nil || update?.metadata == layout.metadata,
            let image = workers.snapshots.acquire(pool.accounts, layout: layout)
        else {
            return nil
        }
        let rows = image.begin(update)
        return workers.submit(
            accounts: pool.accounts, bytes: 0, pool: pool, readsSnapshot: true,
            // The mailbox holds the reservation across scheduler shutdown.
            retire: { withExtendedLifetime(image) { retire() } },
            work: { [file = pool.file, layout, destination = image.destination] reader in
                do throws(ShmFailure) {
                    try file.snapshot(layout, into: destination, reader: reader, rows: rows)
                    return .success([])
                } catch { return .failure(error) }
            },
            finish: { result in
                finish(
                    result.map { _ in
                        image.filled(update)
                        return image
                    })
            })
    }

    func capture(
        on workers: ShmWorkers, pixels: [UInt8], retire: @escaping @MainActor () -> Void = {},
        finish: @escaping @MainActor @Sendable (Result<Void, ShmFailure>) -> Void
    ) -> ShmWorkers.Ticket? {
        guard pixels.count == layout.metadata.byteCount else { return nil }
        return capture(
            on: workers, sourceStride: layout.metadata.stride,
            rows: { $0(pixels.span) }, retire: retire, finish: finish)
    }

    func capture(
        on workers: ShmWorkers, sourceStride: Int,
        rows: @escaping @Sendable ((borrowing Span<UInt8>) -> Bool) -> Bool,
        retire: @escaping @MainActor () -> Void = {},
        finish: @escaping @MainActor @Sendable (Result<Void, ShmFailure>) -> Void
    ) -> ShmWorkers.Ticket? {
        guard sourceStride >= layout.rowBytes, sourceStride <= Int.max / layout.metadata.height
        else { return nil }
        return workers.submit(
            accounts: pool.accounts, bytes: sourceStride * layout.metadata.height, pool: pool,
            retire: { withExtendedLifetime(rows) { retire() } },
            work: { [file = pool.file, layout] _ in
                var failure = ShmFailure.geometry
                let written = rows { pixels in
                    do throws(ShmFailure) {
                        try file.capture(layout, pixels: pixels, sourceStride: sourceStride)
                        return true
                    } catch {
                        failure = error
                        return false
                    }
                }
                return written ? .success([]) : .failure(failure)
            },
            finish: { result in
                finish(result.map { _ in () })
            })
    }
}

/// The transaction holds one read identity per attachment. Retiring the
/// client's storage and presenting the owned pixels are independent.
@MainActor
package final class WaylandShmRead {
    package let metadata: WaylandShmMetadata
    private var ticket: ShmWorkers.Ticket?
    package private(set) var image: WaylandShmSnapshot?
    package var isReady: Bool { image != nil }
    package private(set) var failed = false

    init?(
        buffer: ShmBuffer, on workers: ShmWorkers, update: WaylandShmUpdate? = nil,
        retire: @escaping @MainActor () -> Void,
        completed: @escaping @MainActor () -> Void = {},
        failed: @escaping @MainActor (ShmFailure) -> Void
    ) {
        metadata = buffer.layout.metadata
        let start = ContinuousClock.now
        ticket = buffer.snapshot(on: workers, update: update, retire: retire) {
            [weak self] result in
            guard let self, ticket != nil else { return }
            ticket = nil
            WaylandDiagnostics.snapshotWait(start.duration(to: .now))
            switch result {
            case .success(let snapshot): image = snapshot
            case .failure(let reason):
                self.failed = true
                failed(reason)
            }
            completed()
        }
        if ticket == nil { return nil }
    }

    /// The snapshot charge follows this owner. Borrowing a span cannot
    /// extend the image allocation beyond the charge.
    package func withPixels<T>(_ body: (borrowing Span<UInt8>) -> T) -> T? {
        guard let image else { return nil }
        return image.withPixels(body)
    }

    package func discard() {
        let pending = ticket
        ticket = nil
        image = nil
        pending?.cancel()
    }

    isolated deinit { ticket?.cancel() }
}

extension ShmPool {
    package static func create<I>(
        request: WaylandRequest<I>, fd: consuming WaylandOwnedFileDescriptor, size: Int32
    ) -> ShmPool? {
        let key = request.key
        guard let client = key.connection else { return nil }
        do {
            let pool = try ShmPool(accounts: client.accounts, descriptor: fd, size: size)
            guard pool.check(client, origin: .createPool(key)) else { return nil }
            return pool
        } catch {
            if error == .invalidSize {
                ShmRequestOrigin.createPool(key).fail(client, .geometry)
            } else {
                client.fail(.capacity)
            }
            return nil
        }
    }

    private func check(_ client: WaylandServerConnection, origin: ShmRequestOrigin) -> Bool {
        guard let workers = client.workers(),
            validate(
                on: workers,
                finish: { [weak client] result in
                    if case .failure(let reason) = result, let client {
                        origin.fail(client, reason)
                    }
                }) != nil
        else {
            client.fail(.capacity)
            return false
        }
        return true
    }

    package func resize<I>(request: WaylandRequest<I>, size: Int32) {
        let key = request.key
        guard let client = key.connection else { return }
        do {
            try resize(size)
            _ = check(client, origin: .resize(key))
        } catch {
            if error == .invalidSize {
                ShmRequestOrigin.resize(key).fail(client, .geometry)
            } else {
                client.fail(.capacity)
            }
        }
    }

    package func buffer<I>(
        request: WaylandRequest<I>, format: UInt32, offset: Int32, width: Int32, height: Int32,
        stride: Int32
    ) -> WaylandShmBuffer? {
        let key = request.key
        guard let client = key.connection else { return nil }
        guard let workers = client.workers() else { client.fail(.capacity); return nil }
        let origin = ShmRequestOrigin.createBuffer(key)
        do {
            let buffer = try ShmBuffer(
                pool: self, format: format, offset: offset, width: width, height: height,
                stride: stride)
            return WaylandShmBuffer(buffer, workers: workers) { [weak client] error in
                if let client { origin.fail(client, error) }
            }
        } catch {
            origin.fail(client, error)
            return nil
        }
    }
}
