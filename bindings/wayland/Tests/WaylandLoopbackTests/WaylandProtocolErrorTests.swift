import Glibc
import Testing
import WaylandProtocolTypes
import WaylandServerDispatch

@testable import WaylandServer

private struct PostedProtocolError: Equatable {
    let objectID: UInt32
    let code: UInt32
}

private func littleEndianUInt32(
    _ bytes: [UInt8],
    at offset: Int
) -> UInt32 {
    UInt32(bytes[offset])
        | UInt32(bytes[offset + 1]) << 8
        | UInt32(bytes[offset + 2]) << 16
        | UInt32(bytes[offset + 3]) << 24
}

@MainActor
private func captureProtocolError<
    Interface: WaylandServerInterface
>(
    interface: Interface.Type,
    objectID: UInt32,
    post: (WaylandResourceHandle<Interface>) -> Bool
) throws -> PostedProtocolError {
    let display = try #require(WaylandDisplay(), "create Swift display")
    var sockets: [Int32] = [0, 0]
    try #require(
        unsafe socketpair(
            AF_UNIX,
            Int32(SOCK_STREAM.rawValue),
            0,
            &sockets) == 0,
        "socketpair")
    defer { _ = close(sockets[1]) }

    let adopted = display.adoptClient(fd: WaylandOwnedFileDescriptor(sockets[0]))
    let client = try #require(adopted)
    let reference = display.withNewID(
        on: client, id: objectID, interface: interface,
        version: Interface.maximumVersion
    ) { $0._createBare() }
    let handle = try #require(reference?.handle)

    let didPost = post(handle)
    #expect(didPost)
    display.flushClients()

    var bytes = [UInt8](repeating: 0, count: 512)
    let count = unsafe recv(
        sockets[1],
        &bytes,
        bytes.count,
        Int32(MSG_DONTWAIT))
    try #require(count >= 16, "wl_display.error wire message")

    let displayObjectID = littleEndianUInt32(bytes, at: 0)
    let sizeAndOpcode = littleEndianUInt32(bytes, at: 4)
    #expect(displayObjectID == 1)
    #expect(UInt16(truncatingIfNeeded: sizeAndOpcode) == 0)
    #expect(Int(sizeAndOpcode >> 16) <= count)

    return PostedProtocolError(
        objectID: littleEndianUInt32(bytes, at: 8),
        code: littleEndianUInt32(bytes, at: 12))
}

@MainActor
@Suite
struct WaylandProtocolErrorTests {
    @Test
    func parentScopedAllocationFailurePostsNoMemory() throws {
        let display = try #require(
            WaylandDisplay(),
            "create Swift display")
        var sockets: [Int32] = [0, 0]
        try #require(
            unsafe socketpair(
                AF_UNIX,
                Int32(SOCK_STREAM.rawValue),
                0,
                &sockets) == 0,
            "socketpair")
        defer { _ = close(sockets[1]) }
        let adopted = display.adoptClient(fd: WaylandOwnedFileDescriptor(sockets[0]))
        let client = try #require(adopted)
        let reference = display.withNewID(
            on: client, id: 2, interface: WlCallbackServer.self,
            version: 1
        ) { $0.createBare() }
        let parent = try #require(reference?.handle)

        #expect(parent.postNoMemory())

        display.flushClients()
        var bytes = [UInt8](repeating: 0, count: 512)
        let count = unsafe recv(
            sockets[1],
            &bytes,
            bytes.count,
            Int32(MSG_DONTWAIT))
        try #require(
            count >= 16,
            "wl_display.error wire message")
        #expect(littleEndianUInt32(bytes, at: 0) == 1)
        #expect(littleEndianUInt32(bytes, at: 8) == 1)
        #expect(
            littleEndianUInt32(bytes, at: 12)
                == WlDisplayError.noMemory.rawValue)
    }

    @Test
    func sameInterfaceErrorCarriesResourceIDAndCode() throws {
        let posted = try captureProtocolError(
            interface: WlSurfaceServer.self,
            objectID: 2
        ) {
            $0.postError(
                .invalidScale,
                message: "invalid surface scale")
        }

        #expect(
            posted
                == PostedProtocolError(
                    objectID: 2,
                    code: WlSurfaceError.invalidScale.rawValue))
    }

    @Test
    func decorationManagerExceptionCarriesDecorationErrorCode()
        throws
    {
        let posted = try captureProtocolError(
            interface: ZxdgDecorationManagerV1Server.self,
            objectID: 2
        ) {
            $0.postToplevelDecorationAlreadyConstructedError(
                message: "decoration already exists")
        }

        #expect(
            posted
                == PostedProtocolError(
                    objectID: 2,
                    code: ZxdgToplevelDecorationV1Error
                        .alreadyConstructed.rawValue))
    }

    @Test
    func layerSurfaceExceptionCarriesLayerShellErrorCode()
        throws
    {
        let posted = try captureProtocolError(
            interface: ZwlrLayerSurfaceV1Server.self,
            objectID: 2
        ) {
            $0.postLayerShellInvalidLayerError(
                message: "layer is out of range")
        }

        #expect(
            posted
                == PostedProtocolError(
                    objectID: 2,
                    code: ZwlrLayerShellV1Error.invalidLayer.rawValue))
    }

    @Test
    func errorPostingRejectsDestroyedResources() throws {
        let display = try #require(
            WaylandDisplay(),
            "create Swift display")
        var sockets: [Int32] = [0, 0]
        try #require(
            unsafe socketpair(
                AF_UNIX,
                Int32(SOCK_STREAM.rawValue),
                0,
                &sockets) == 0,
            "socketpair")
        defer { _ = close(sockets[1]) }
        let adopted = display.adoptClient(fd: WaylandOwnedFileDescriptor(sockets[0]))
        let client = try #require(adopted)
        let createdDecoration = display.withNewID(
            on: client, id: 2,
            interface: ZxdgDecorationManagerV1Server.self, version: 1
        ) { $0._createBare() }
        let decoration = try #require(createdDecoration?.handle)
        #expect(decoration.destroy())
        #expect(
            !decoration
                .postToplevelDecorationAlreadyConstructedError(
                    message: "must not post"))

        let createdLayer = display.withNewID(
            on: client, id: 3,
            interface: ZwlrLayerSurfaceV1Server.self, version: 1
        ) { $0._createBare() }
        let layer = try #require(createdLayer?.handle)
        #expect(layer.destroy())
        #expect(
            !layer.postLayerShellInvalidLayerError(
                message: "must not post"))

        display.flushClients()
        var deletes = [UInt8](repeating: 0, count: 24)
        try #require(unsafe recv(sockets[1], &deletes, 24, Int32(MSG_DONTWAIT)) == 24)
        for (index, id) in [UInt32(2), 3].enumerated() {
            #expect(littleEndianUInt32(deletes, at: index * 12) == 1)
            #expect(littleEndianUInt32(deletes, at: index * 12 + 4) == (12 << 16 | 1))
            #expect(littleEndianUInt32(deletes, at: index * 12 + 8) == id)
        }
        var byte: UInt8 = 0
        #expect(
            unsafe recv(
                sockets[1],
                &byte,
                1,
                Int32(MSG_DONTWAIT)) == -1)
        #expect(errno == EAGAIN || errno == EWOULDBLOCK)
    }
}
