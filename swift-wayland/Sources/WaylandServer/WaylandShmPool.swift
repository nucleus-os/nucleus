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
            accounts: accounts, bytes: 0,
            work: { [file, extent] in
                do throws(ShmFailure) {
                    try file.validate(extent: Int(extent), writing: false)
                    return .success([])
                } catch { return .failure(error) }
            },
            finish: { [self] result in
                defer { withExtendedLifetime(self) {} }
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
        on workers: ShmWorkers,
        finish: @escaping @MainActor @Sendable (Result<ShmWorkers.Image, ShmFailure>) -> Void
    ) -> ShmWorkers.Ticket? {
        workers.submit(
            accounts: pool.accounts, bytes: layout.metadata.byteCount,
            work: { [file = pool.file, layout] in
                do throws(ShmFailure) { return .success(try file.snapshot(layout)) } catch {
                    return .failure(error)
                }
            },
            finish: { [pool] result in
                defer { withExtendedLifetime(pool) {} }
                finish(result)
            })
    }

    func capture(
        on workers: ShmWorkers, pixels: [UInt8],
        finish: @escaping @MainActor @Sendable (Result<Void, ShmFailure>) -> Void
    ) -> ShmWorkers.Ticket? {
        guard pixels.count == layout.metadata.byteCount else { return nil }
        return workers.submit(
            accounts: pool.accounts, bytes: pixels.count,
            work: { [file = pool.file, layout] in
                do throws(ShmFailure) {
                    try file.capture(layout, pixels: pixels)
                    return .success([])
                } catch { return .failure(error) }
            },
            finish: { [pool] result in
                defer { withExtendedLifetime(pool) {} }
                finish(result.map { _ in () })
            })
    }
}
