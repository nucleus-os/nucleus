// Textures for `ExternalImageView`. A producer draws on the page's own GPU
// device and queue, so the window samples its texture directly: the browser
// runs both in the order they were submitted.
package import BitmeadowUI

/// A document-side identity. A device handle only exists on the render worker.
package final class WebWindowDevice: Equatable, Sendable {
    package init() {}
    package static func == (a: WebWindowDevice, b: WebWindowDevice) -> Bool { a === b }
}

/// A factory crosses with immutable content. Its result lives exclusively
/// on the worker for the lifetime of a GPU view on one device.
package final class WebImageFactory: Sendable {
    package let create: @Sendable (sending OpaquePointer) throws -> AnyObject
    package let validated: @Sendable (AnyObject) throws -> Bool
    package init(
        create: @escaping @Sendable (sending OpaquePointer) throws -> AnyObject,
        validated: @escaping @Sendable (AnyObject) throws -> Bool
    ) {
        self.validated = validated
        self.create = create
    }
}

package struct WebImageFrame: Sendable {
    package let width: Int
    package let height: Int
    package let factory: WebImageFactory
    package let completed: @MainActor @Sendable (Result<Void, any Error>) -> Void
    package let draw: @Sendable (AnyObject) throws -> OpaquePointer

    package init(
        width: Int, height: Int, factory: WebImageFactory,
        completed: @escaping @MainActor @Sendable (Result<Void, any Error>) -> Void,
        draw: @escaping @Sendable (AnyObject) throws -> OpaquePointer
    ) {
        self.width = width
        self.height = height
        self.factory = factory
        self.completed = completed
        self.draw = draw
    }
}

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
