import Glibc
package import BitmeadowGraphics

/// A file descriptor handed to the renderer. It closes with its last
/// reference, so a request holds everything it needs whenever the renderer
/// reads it.
package final class RenderDescriptor: Sendable, Equatable {
    package let rawValue: Int32

    /// Take ownership of `rawValue`.
    package init(adopting rawValue: Int32) {
        self.rawValue = rawValue
    }

    deinit {
        if rawValue >= 0 { close(rawValue) }
    }

    package static func == (lhs: RenderDescriptor, rhs: RenderDescriptor) -> Bool { lhs === rhs }
}

/// One DMA-BUF plane.
package struct RenderDmabufPlane: Sendable {
    package let descriptor: RenderDescriptor
    package let offset: UInt32
    package let stride: UInt32

    package init(descriptor: RenderDescriptor, offset: UInt32, stride: UInt32) {
        self.descriptor = descriptor
        self.offset = offset
        self.stride = stride
    }
}

/// A client DMA-BUF: one immutable set of planes and their layout.
///
/// The object identifies the storage for the life of its buffer object, so
/// the renderer can show another commit of the buffer without importing it
/// again. Descriptor and protocol numbers cannot: both are recycled while an
/// earlier import still retires. Two objects can name the same storage.
package final class RenderDmabuf: Sendable, Equatable {
    package let width: UInt32
    package let height: UInt32
    package let drmFormat: UInt32
    package let modifier: UInt64
    /// The planes in the format's order.
    package let planes: [RenderDmabufPlane]
    /// The connection that made the buffer, never reused by another, which
    /// the renderer charges for the buffer's imports.
    package let client: UInt64
    /// The buffer's name in traces, which must never hold an address or a
    /// descriptor.
    package let traceID: UInt64

    package init(
        width: UInt32, height: UInt32, drmFormat: UInt32, modifier: UInt64,
        planes: [RenderDmabufPlane], client: UInt64, traceID: UInt64
    ) {
        self.width = width
        self.height = height
        self.drmFormat = drmFormat
        self.modifier = modifier
        self.planes = planes
        self.client = client
        self.traceID = traceID
    }

    package static func == (lhs: RenderDmabuf, rhs: RenderDmabuf) -> Bool { lhs === rhs }
}

/// A commit's DMA-BUF on its way to the renderer.
package struct RenderDmabufImport: Sendable {
    /// The client surface that shows the buffer.
    package let clientSurfaceID: UInt32
    package let buffer: RenderDmabuf
    /// The surface's generation of this content. A frame that reads it
    /// reports it with its contribution.
    package let content: UInt64
    /// How a YCbCr buffer encodes its colors.
    package let encoding: YCbCrEncoding
    /// The sync_file that signals when the client finished drawing. Nil when
    /// the buffer carries its own implicit fences.
    package let acquireFence: RenderDescriptor?
    /// The attachment's name in traces.
    package let traceUse: UInt64

    package init(
        clientSurfaceID: UInt32, buffer: RenderDmabuf, content: UInt64,
        encoding: YCbCrEncoding = .undeclared, acquireFence: RenderDescriptor?, traceUse: UInt64
    ) {
        self.clientSurfaceID = clientSurfaceID
        self.buffer = buffer
        self.content = content
        self.encoding = encoding
        self.acquireFence = acquireFence
        self.traceUse = traceUse
    }
}
