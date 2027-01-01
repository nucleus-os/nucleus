// Shared images for `ExternalImageView`. A producer draws to an image on the
// GPU its window draws on, and lends it for one frame at a time. The window's
// renderer waits for the drawing on the GPU.

#if os(Windows)
package import BitmeadowUI

/// One frame a producer lends its window.
///
/// The NT handles are the process's, and `owner` keeps them open, so any
/// thread may use the frame.
@unsafe package struct SharedImageFrame: @unchecked Sendable {
    package let width: Int
    package let height: Int
    /// The handle of a BGRA8 image's memory, in Vulkan's opaque Win32 form.
    package let memory: UnsafeMutableRawPointer
    /// The handle of the timeline semaphore the producer's queue signals.
    package let timeline: UnsafeMutableRawPointer
    /// The value the timeline reaches once the image is drawn.
    package let drawn: UInt64
    /// Keeps both handles open while it lives.
    package let owner: any AnyObject & Sendable
    /// Runs on any thread, once nothing of the window's samples the image
    /// again.
    package let onRelease: @Sendable () -> Void

    package init(
        width: Int, height: Int, memory: UnsafeMutableRawPointer,
        timeline: UnsafeMutableRawPointer, drawn: UInt64, owner: any AnyObject & Sendable,
        onRelease: @escaping @Sendable () -> Void
    ) {
        unsafe self.width = width
        unsafe self.height = height
        unsafe self.memory = memory
        unsafe self.timeline = timeline
        unsafe self.drawn = drawn
        unsafe self.owner = owner
        unsafe self.onRelease = onRelease
    }
}

/// The GPU a window draws on, for as long as its device works.
package struct WindowsWindowDevice: Equatable, Sendable {
    /// The identifier the GPU's driver gives it.
    package let uuid: [UInt8]
    /// Counts the devices the host has opened. A lost one's images are gone.
    package let generation: UInt64

    package init(uuid: [UInt8], generation: UInt64) {
        self.uuid = uuid
        self.generation = generation
    }
}

/// An external-image service whose renderer takes shared images.
@MainActor
package protocol SharedImageService: ExternalImageService {
    /// False once the host knows its windows cannot show shared images.
    var isSupported: Bool { get }
    /// Nil until the host has chosen a device, and while it replaces one.
    var device: WindowsWindowDevice? { get }
    /// Run `action` each time `device` changes, until it returns false.
    func whenDeviceChanges(_ action: @escaping @MainActor () -> Bool)
    /// Show `frame`, drawn for `device`. False when the host did not take it.
    func present(_ frame: SharedImageFrame, from device: WindowsWindowDevice, on surfaceID: UInt64)
        -> Bool
}

extension ExternalImageView {
    package var sharedImageService: (any SharedImageService)? {
        externalImageService as? any SharedImageService
    }

    /// Display `frame` from the next composition on. On failure the window
    /// took nothing.
    package func present(_ frame: SharedImageFrame, from device: WindowsWindowDevice)
        throws(ExternalImageError)
    {
        guard let service = sharedImageService else { throw .unavailable }
        try validatePixelSize(unsafe PixelSize(width: frame.width, height: frame.height))
        let surfaceID = try surfaceForPresentation()
        guard unsafe service.present(frame, from: device, on: surfaceID) else { throw .rejected }
        frameDidArrive()
    }
}
#endif
