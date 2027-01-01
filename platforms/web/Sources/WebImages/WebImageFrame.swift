// Textures for `ExternalImageView`. A producer draws on the page's own GPU
// device and queue, so the window samples its texture directly: the browser
// runs both in the order they were submitted.
package import NucleusUI
internal import WebGPUC

#if NUCLEUS_WASM_PTHREADS
/// A document-side identity. A device handle only exists on the render worker.
package final class WebWindowDevice: Equatable, Sendable {
    package init() {}
    package static func == (a: WebWindowDevice, b: WebWindowDevice) -> Bool { a === b }
}

/// A factory crosses with immutable content. Its result lives exclusively
/// on the worker for the lifetime of a GPU view on one device.
package final class WebImageFactory: Sendable {
    package let create: @Sendable (sending OpaquePointer) throws -> AnyObject
    package init(_ create: @escaping @Sendable (sending OpaquePointer) throws -> AnyObject) {
        self.create = create
    }
}

package struct WebImageFrame: Sendable {
    package let width: Int
    package let height: Int
    package let factory: WebImageFactory
    package let draw: @Sendable (AnyObject) throws -> OpaquePointer

    package init(
        width: Int, height: Int, factory: WebImageFactory,
        draw: @escaping @Sendable (AnyObject) throws -> OpaquePointer
    ) {
        self.width = width
        self.height = height
        self.factory = factory
        self.draw = draw
    }
}
#else
/// One generation of the page's GPU device. A lost device ends it, and the
/// page opens another.
package final class WebWindowDevice: Equatable, @unchecked Sendable {
    /// The `WGPUDevice`, alive while this object is. The page has one thread.
    package let handle: OpaquePointer

    /// Takes a reference of its own.
    package init(retaining handle: OpaquePointer) {
        wgpuDeviceAddRef(handle)
        self.handle = handle
    }

    deinit { wgpuDeviceRelease(handle) }

    package static func == (a: WebWindowDevice, b: WebWindowDevice) -> Bool { a === b }
}

/// One frame a producer lends the window.
package struct WebImageFrame {
    package var width: Int
    package var height: Int
    /// An RGBA8 `WGPUTexture` of encoded, premultiplied color.
    package var texture: OpaquePointer
    /// Keeps `texture` alive while the window shows it.
    package var owner: AnyObject
    /// Runs once no later work of the window samples the texture.
    package var onRelease: @MainActor () -> Void

    package init(
        width: Int, height: Int, texture: OpaquePointer, owner: AnyObject,
        onRelease: @escaping @MainActor () -> Void
    ) {
        self.width = width
        self.height = height
        self.texture = texture
        self.owner = owner
        self.onRelease = onRelease
    }
}

#endif

/// An external-image service whose window draws on the page's GPU device.
@MainActor
package protocol WebImageService: ExternalImageService {
    /// Nil while the page has no device.
    var device: WebWindowDevice? { get }
    /// Run `body` when the device is lost, until it returns false.
    func whenDeviceIsLost(_ body: @escaping @MainActor () -> Bool)
    func present(_ frame: WebImageFrame, on surfaceID: UInt64)
}

extension ExternalImageView {
    package var webImageService: (any WebImageService)? {
        externalImageService as? any WebImageService
    }

    /// Display `frame`, drawn on `device`, from the next composition on. On
    /// failure the window took nothing.
    package func present(_ frame: WebImageFrame, from device: WebWindowDevice)
        throws(ExternalImageError)
    {
        guard let service = webImageService else { throw .unavailable }
        guard service.device == device else { throw .rejected }
        try validatePixelSize(PixelSize(width: frame.width, height: frame.height))
        service.present(frame, on: try surfaceForPresentation())
        frameDidArrive()
    }
}
