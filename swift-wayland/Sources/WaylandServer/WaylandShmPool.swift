/// The protocol resource is one reference. Each buffer and each queued
/// access retains the same backing and the full declared pool reservation.
@MainActor
final class ShmPool {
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
            work: { [file, extent] in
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

    init(pool: ShmPool, format: UInt32, offset: Int32, width: Int32, height: Int32, stride: Int32)
        throws(ShmFailure)
    {
        self.pool = pool
        layout = try ShmLayout(
            format: format, offset: offset, width: width, height: height, stride: stride,
            extent: pool.extent)
    }

    func snapshot(
        on workers: ShmWorkers, retire: @escaping @MainActor () -> Void = {},
        finish: @escaping @MainActor @Sendable (Result<WaylandShmSnapshot, ShmFailure>) -> Void
    ) -> ShmWorkers.Ticket? {
        guard let image = workers.snapshots.acquire(pool.accounts, layout: layout) else {
            return nil
        }
        return workers.submit(
            accounts: pool.accounts, bytes: 0, pool: pool,
            // The mailbox holds the reservation across scheduler shutdown.
            retire: { withExtendedLifetime(image) { retire() } },
            work: { [file = pool.file, layout, destination = image.destination] in
                do throws(ShmFailure) {
                    try file.snapshot(layout, into: destination)
                    return .success([])
                } catch { return .failure(error) }
            },
            finish: { result in finish(result.map { _ in image }) })
    }

    func capture(
        on workers: ShmWorkers, pixels: [UInt8], retire: @escaping @MainActor () -> Void = {},
        finish: @escaping @MainActor @Sendable (Result<Void, ShmFailure>) -> Void
    ) -> ShmWorkers.Ticket? {
        guard pixels.count == layout.metadata.byteCount else { return nil }
        return workers.submit(
            accounts: pool.accounts, bytes: pixels.count, pool: pool, retire: retire,
            work: { [file = pool.file, layout] in
                do throws(ShmFailure) {
                    try file.capture(layout, pixels: pixels)
                    return .success([])
                } catch { return .failure(error) }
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

    init?(
        buffer: ShmBuffer, on workers: ShmWorkers,
        retire: @escaping @MainActor () -> Void,
        failed: @escaping @MainActor (ShmFailure) -> Void
    ) {
        metadata = buffer.layout.metadata
        ticket = buffer.snapshot(on: workers, retire: retire) { [weak self] result in
            guard let self, ticket != nil else { return }
            ticket = nil
            switch result {
            case .success(let snapshot): image = snapshot
            case .failure(let reason): failed(reason)
            }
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
