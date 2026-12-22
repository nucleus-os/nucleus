// Direct3D 12 frames for `ExternalImageView`. A producer draws to a shared
// texture on the GPU its window composites on, and lends it for one frame at a
// time. The window's renderer waits for the drawing on the GPU, and returns the
// texture through a fence.

#if os(Windows)
package import NucleusUI

/// One frame a producer lends its window. The window takes references of its
/// own before `present` returns.
@unsafe package struct D3D12ImageFrame {
    package var width: Int
    package var height: Int
    /// An `ID3D12Resource` of BGRA8 with simultaneous access.
    package var texture: UnsafeMutableRawPointer
    /// The `ID3D12Fence` and value the producer's drawing reaches.
    package var drawn: (fence: UnsafeMutableRawPointer, value: UInt64)
    /// The `ID3D12Fence` and value the window signals once nothing of its own
    /// samples the texture again.
    package var returned: (fence: UnsafeMutableRawPointer, value: UInt64)

    package init(
        width: Int, height: Int, texture: UnsafeMutableRawPointer,
        drawn: (fence: UnsafeMutableRawPointer, value: UInt64),
        returned: (fence: UnsafeMutableRawPointer, value: UInt64)
    ) {
        unsafe self.width = width
        unsafe self.height = height
        unsafe self.texture = texture
        unsafe self.drawn = drawn
        unsafe self.returned = returned
    }
}

/// The device a window composites on, for as long as it works.
package struct D3D12WindowDevice: Equatable, Sendable {
    /// The adapter's locally unique identifier.
    package let adapter: UInt64
    /// Counts the devices the host has opened. A lost one's images are gone.
    package let generation: UInt64

    package init(adapter: UInt64, generation: UInt64) {
        self.adapter = adapter
        self.generation = generation
    }
}

/// An external-image service whose renderer takes Direct3D 12 textures.
@MainActor
package protocol D3D12ExternalImageService: ExternalImageService {
    /// False once the host knows its windows cannot show these textures.
    var isSupported: Bool { get }
    /// Nil until the host has chosen a device, and while it replaces one.
    var device: D3D12WindowDevice? { get }
    /// Run `action` each time `device` changes, until it returns false. The
    /// producer must then release every object of its lost device at once:
    /// Windows opens no working one on that adapter before.
    func whenDeviceChanges(_ action: @escaping @MainActor () -> Bool)
    /// Show `frame`, drawn on `device`. False when the host did not take it.
    func present(_ frame: D3D12ImageFrame, from device: D3D12WindowDevice, on surfaceID: UInt64)
        -> Bool
}

extension ExternalImageView {
    package var d3d12Service: (any D3D12ExternalImageService)? {
        externalImageService as? any D3D12ExternalImageService
    }

    /// Display `frame` from the next composition on. On failure the window
    /// took nothing.
    package func present(_ frame: D3D12ImageFrame, from device: D3D12WindowDevice)
        throws(ExternalImageError)
    {
        guard let service = d3d12Service else { throw .unavailable }
        try validatePixelSize(unsafe PixelSize(width: frame.width, height: frame.height))
        let surfaceID = try surfaceForPresentation()
        guard unsafe service.present(frame, from: device, on: surfaceID) else { throw .rejected }
        frameDidArrive()
    }
}
#endif
