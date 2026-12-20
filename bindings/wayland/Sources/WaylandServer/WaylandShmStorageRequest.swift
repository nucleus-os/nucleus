/// Supplies the memory snapshots are copied into, and frees it. Both take
/// time, which the display's owner never waits for.
package struct WaylandShmStorageSupplier {
    /// Answers each request once, at once or later, with `byteCount` bytes or
    /// with nil when it has none. An answer nobody waits for any more still
    /// comes, and the display reuses or releases the memory.
    package typealias Request =
        @MainActor (
            _ byteCount: Int, _ answer: @escaping @MainActor ((any WaylandShmStorage)?) -> Void
        ) -> Void
    /// Runs `free` once, which lets go of memory this supplied, where the
    /// supplier frees memory. Then calls `freed`, never before this returns.
    package typealias Release =
        @MainActor (
            _ free: @escaping @Sendable () -> Void, _ freed: @escaping @MainActor () -> Void
        ) -> Void

    let request: Request
    let release: Release

    package init(request: @escaping Request, release: @escaping Release) {
        self.request = request
        self.release = release
    }
}

/// What a job needs before its copy can start.
enum ShmStorageNeed {
    /// Credit alone, for bytes its producer already holds.
    case credit(Int)
    /// A slot for the image of this layout.
    case image(ShmLayout)
}

/// What a job holds from then until its worker is done.
enum ShmStorageHolding {
    case credit(WaylandCharge)
    case image(WaylandShmSnapshot)

    /// The slot of a job that asked for one.
    var image: WaylandShmSnapshot {
        guard case .image(let image) = self else {
            preconditionFailure("a job that asked for credit has no image")
        }
        return image
    }
}

enum ShmStorageAdmission {
    case held(ShmStorageHolding)
    /// The credit is taken and the supplier owes the memory.
    case asked(ShmStorageRequest)
    /// Storage being freed returns enough credit for this.
    case short(ShmStorageShortage)
    /// More than may be held beside what is in use.
    case refused
}

/// Whose limit a job waits under.
enum ShmStorageShortage { case client, display }

/// One slot's share of its client's and the display's limits, from the
/// request for its memory until that memory is freed.
struct ShmStorageCredit {
    let accounts: WaylandAccounts
    let bytes: Int
    private let storage: WaylandCharge
    private let slot: WaylandCharge

    @MainActor
    init?(_ accounts: WaylandAccounts, bytes: Int) {
        guard let storage = WaylandCharge(accounts, .snapshots, bytes),
            let slot = WaylandCharge(accounts, .snapshotSlots)
        else { return nil }
        self.accounts = accounts
        self.bytes = bytes
        self.storage = storage
        self.slot = slot
    }
}

/// Memory asked of the supplier. It holds the credit until the answer, also
/// once the job that asked is gone.
@MainActor
final class ShmStorageRequest {
    /// Nil once answered.
    var credit: ShmStorageCredit?
    let metadata: WaylandShmMetadata
    /// Takes the slot when the answer comes.
    var answered: (@MainActor (WaylandShmSnapshot) -> Void)?
    /// The slot of an answer given before the request returned.
    var image: WaylandShmSnapshot?

    init(credit: ShmStorageCredit, metadata: WaylandShmMetadata) {
        self.credit = credit
        self.metadata = metadata
    }
}
