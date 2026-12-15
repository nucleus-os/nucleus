// Client pixels on their way to a texture the GPU backend owns. A writer
// outside the renderer fills backend storage; the backend transfers the rows
// that changed into the surface's texture ahead of the frame that samples it.

package import NucleusGraphics

/// Backend storage a client image is staged in. A writer maps `descriptor`
/// and fills rows; the backend reads them in a transfer.
@MainActor
package protocol ClientStaging: AnyObject {
    /// The storage's file descriptor, which the storage keeps open.
    var descriptor: Int32 { get }
    var byteCount: Int { get }
}

/// What became of an upload. A producer names each upload's rows against an
/// image an accepted upload carried, never against one still pending, so the
/// renderer may drop a pending upload for a newer one. After a refusal the
/// producer sends every row.
@MainActor
package final class ClientUploadReceipt {
    package enum State: Sendable {
        /// Not yet in the surface's texture, and it may never be.
        case pending
        /// Submitted into the surface's texture.
        case accepted
        /// Dropped: the renderer holds no image its rows could update, or no
        /// texture for it.
        case refused
    }
    package private(set) var state = State.pending

    package init() {}

    package func resolve(_ state: State) { self.state = state }
}

/// Little-endian BGRA with premultiplied alpha, or BGRX with ignored X, staged
/// in backend storage at `stride` bytes a row.
@MainActor
package struct ClientUpload {
    package let staging: any ClientStaging
    package let width: Int32
    package let height: Int32
    package let stride: Int
    package let opaque: Bool
    /// The rows to transfer, which the staging holds: those that differ
    /// from an image the surface's texture already holds. Nil transfers
    /// every row.
    package let rows: [Range<Int>]?
    /// Kept alive until the transfer that reads the staging completes, or
    /// until the upload is dropped. Its owner reuses the staging after that.
    package let lease: AnyObject?
    package let receipt: ClientUploadReceipt

    package init?(
        staging: any ClientStaging, width: Int, height: Int, stride: Int, format: ClientPixelFormat,
        rows: [Range<Int>]?, lease: AnyObject?, receipt: ClientUploadReceipt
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

    /// The bytes the transfer reads.
    package var transferBytes: UInt64 {
        // A main-actor reduction closure pulls the executor into portable
        // frame clients even when they never stage an upload.
        var count = Int(height)
        if let rows {
            count = 0
            for row in rows { count += row.count }
        }
        return UInt64(count) * UInt64(width) * 4
    }
}
