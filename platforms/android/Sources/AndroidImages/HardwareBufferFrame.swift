// Hardware buffers for `ExternalImageView`. A producer draws to a buffer on the
// GPU its window draws on, and lends it for one frame at a time.
#if os(Android)
package import BitmeadowUI

/// One frame a producer lends its window. The window takes references of its
/// own before `present` returns.
@unsafe package struct HardwareBufferFrame {
    package var width: Int
    package var height: Int
    /// An RGBA8 `AHardwareBuffer`, owned by the foreign queue family.
    package var buffer: UnsafeMutableRawPointer
    /// The sync file the producer's drawing signals, or nil once it completed.
    package var ready: Int32?
    /// Runs once nothing of the window's samples the buffer again.
    package var onRelease: @MainActor @Sendable () -> Void

    package init(
        width: Int, height: Int, buffer: UnsafeMutableRawPointer, ready: Int32?,
        onRelease: @escaping @MainActor @Sendable () -> Void
    ) {
        unsafe self.width = width
        unsafe self.height = height
        unsafe self.buffer = buffer
        unsafe self.ready = ready
        unsafe self.onRelease = onRelease
    }
}

/// The GPU a window draws on, by the identifier its driver gives it. It stays
/// the same when Android replaces the window's surface.
package struct AndroidWindowDevice: Equatable, Sendable {
    package let uuid: [UInt8]

    package init(uuid: [UInt8]) { self.uuid = uuid }
}

package enum AndroidWindowDeviceState: Equatable, Sendable {
    /// The window has not drawn yet.
    case pending
    case opened(AndroidWindowDevice)
    /// The window's GPU cannot show hardware buffers.
    case unsupported
}

/// An external-image service whose renderer takes hardware buffers.
@MainActor
package protocol HardwareBufferImageService: ExternalImageService {
    var device: AndroidWindowDeviceState { get }
    /// Show `frame`. False when the host did not take it.
    func present(_ frame: HardwareBufferFrame, on surfaceID: UInt64) -> Bool
}

extension ExternalImageView {
    package var hardwareBufferService: (any HardwareBufferImageService)? {
        externalImageService as? any HardwareBufferImageService
    }

    /// Display `frame` from the next composition on. On failure the window
    /// took nothing.
    package func present(_ frame: HardwareBufferFrame) throws(ExternalImageError) {
        guard let service = hardwareBufferService else { throw .unavailable }
        try validatePixelSize(unsafe PixelSize(width: frame.width, height: frame.height))
        let surfaceID = try surfaceForPresentation()
        guard unsafe service.present(frame, on: surfaceID) else { throw .rejected }
        frameDidArrive()
    }
}
#endif
