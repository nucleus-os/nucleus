// Client pixels on their way to a texture the GPU backend owns. A writer
// outside the renderer fills backend storage; the backend transfers the rows
// that changed into the surface's texture ahead of the frame that samples it.

package import BitmeadowGraphics
internal import BitmeadowSynchronization

/// Backend storage a client image is staged in. A writer maps `descriptor`
/// and fills rows; the backend reads them in a transfer. The renderer makes
/// it and the producer keeps it, so either may be the last to let go. It
/// outlives the device that made it: a device that replaces a lost one
/// reads the same storage.
package protocol ClientStaging: AnyObject, Sendable {
    /// The storage's file descriptor, which the storage keeps open.
    var descriptor: Int32 { get }
    var byteCount: Int { get }
}

/// What became of an upload. A producer names each upload's rows against an
/// image an accepted upload carried, never against one still pending, so the
/// renderer may drop a pending upload for a newer one. After a refusal the
/// producer sends every row. The renderer resolves it while the producer may
/// be reading it: a producer that still reads `pending` only sends more rows.
///
/// Each GPU that shows the surface resolves the same receipt. A refusal
/// stands once any of them refused, so every one of them gets every row.
package final class ClientUploadReceipt: Sendable {
    package enum State: Sendable {
        /// Not yet in the surface's texture, and it may never be.
        case pending
        /// Submitted into the surface's texture.
        case accepted
        /// Dropped: the renderer holds no image its rows could update, or no
        /// texture for it.
        case refused
    }
    private let current = Lock(State.pending)
    package var state: State { current.withLock { $0 } }

    package init() {}

    package func resolve(_ state: State) {
        current.withLock { if $0 != .refused { $0 = state } }
    }
}

/// Little-endian BGRA with premultiplied alpha, or BGRX with ignored X, staged
/// in backend storage at `stride` bytes a row.
package struct ClientUpload: Sendable {
    package let staging: any ClientStaging
    package let width: Int32
    package let height: Int32
    package let stride: Int
    package let opaque: Bool
    /// The rows to transfer: those that differ from an image the surface's
    /// texture already holds. Nil transfers every row. The staging holds
    /// the whole image either way.
    package private(set) var rows: [Range<Int>]?
    /// Kept alive while the renderer may read the staging: until the
    /// transfer that reads it completes, and while the image is the
    /// surface's newest, which a device replacing a lost one uploads again.
    /// Its owner reuses the staging after that.
    package let lease: (any AnyObject & Sendable)?
    package let receipt: ClientUploadReceipt

    package init?(
        staging: any ClientStaging, width: Int, height: Int, stride: Int, format: ClientPixelFormat,
        rows: [Range<Int>]?, lease: (any AnyObject & Sendable)?, receipt: ClientUploadReceipt
    ) {
        guard let w = Int32(exactly: width), let h = Int32(exactly: height),
            UInt32(exactly: stride / 4) != nil,
            PixelStorageLayout(
                width: width, height: height, stride: stride, order: .bgra,
                alignment: 4, capacity: staging.byteCount, paddedLastRow: true) != nil
        else { return nil }
        if let rows {
            guard !rows.isEmpty else { return nil }
            var end = 0
            for row in rows {
                guard row.lowerBound >= end, !row.isEmpty, row.upperBound <= height else {
                    return nil
                }
                end = row.upperBound
            }
        }
        self.staging = staging
        self.width = w
        self.height = h
        self.stride = stride
        self.opaque = format == .opaqueBGRX
        self.rows = rows
        self.lease = lease
        self.receipt = receipt
    }

    /// The same image as an upload of every row, for a texture that holds
    /// none of it. It keeps the lease and the receipt.
    package var everyRow: ClientUpload {
        var whole = self
        whole.rows = nil
        return whole
    }

    /// This image as an upload of its own rows and those of `earlier`, which
    /// it replaces before `earlier` reached the texture. Another GPU may have
    /// accepted `earlier`, and the producer then names rows against it, so
    /// the texture takes every row either changed. It keeps this lease and
    /// receipt.
    package func replacing(_ earlier: ClientUpload) -> ClientUpload {
        var merged = self
        guard let rows, let earlierRows = earlier.rows else {
            merged.rows = nil
            return merged
        }
        var union: [Range<Int>] = []
        for row in (rows + earlierRows).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = union.last, row.lowerBound <= last.upperBound {
                union[union.count - 1] = last.lowerBound..<max(last.upperBound, row.upperBound)
            } else {
                union.append(row)
            }
        }
        merged.rows = union
        return merged
    }

    /// The bytes the transfer reads.
    package var transferBytes: UInt64 {
        let count = rows?.reduce(0) { $0 + $1.count } ?? Int(height)
        return UInt64(count) * UInt64(width) * 4
    }
}
