// Stable client-side runtime types used by generated listener dispatch.

#if os(Linux)
package import WaylandClientC
import BitmeadowSynchronization

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Safe, immutable metadata for one generated client interface.
///
/// The native `wl_interface` pointer is package-private and process-lifetime.
/// Consumers get the wire name without importing or manipulating libwayland
/// metadata directly.
@safe package struct WaylandClientInterfaceDescriptor: Sendable {
    package let wireName: String
    private let nativeInterfaceAddress: UInt

    @unsafe package var nativeInterface: UnsafePointer<wl_interface> {
        unsafe UnsafePointer<wl_interface>(
            bitPattern: nativeInterfaceAddress)!
    }

    @unsafe package init(
        nativeInterface: UnsafePointer<wl_interface>?
    ) {
        unsafe precondition(
            nativeInterface != nil,
            "generated Wayland interface is missing")
        unsafe nativeInterfaceAddress = UInt(bitPattern: nativeInterface!)
        unsafe wireName = String(cString: nativeInterface!.pointee.name)
    }
}

/// Metadata implemented by each generated client interface type.
///
/// Client descriptors are distinct from server descriptors so native object
/// identities cannot cross protocol roles accidentally.
package protocol WaylandClientInterface: SendableMetatype {
    @unsafe static func listen(_ proxy: OpaquePointer, _ data: UnsafeMutableRawPointer) -> Int32
    static var descriptor: WaylandClientInterfaceDescriptor { get }
    /// The version the protocol XML declares.
    static var protocolVersion: UInt32 { get }
    /// The highest version this process can bind: `protocolVersion`, or the
    /// loaded libwayland's version of a core interface if that is older,
    /// since libwayland decodes a core interface's events itself.
    static var maximumVersion: UInt32 { get }
    /// The version from which releasing a proxy sends the interface's
    /// destructor request; nil when releasing only destroys the local proxy,
    /// because the interface has no destructor or the owner must choose one.
    static var releaseDestructorSince: UInt32? { get }
    /// Send the release destructor, which also destroys the native proxy.
    @unsafe static func sendReleaseDestructor(_ proxy: OpaquePointer)
}

package enum WaylandProxyError: Error, Equatable {
    case destroyed
    case queueFull
    case staleSurface
    case nestedTransaction
    case listenerAlreadyInstalled
    case listenerInstallationFailed(Int32)
    case unsupportedVersion(required: UInt32, actual: UInt32)
    case proxyCreationFailed
}

extension WaylandClientInterface {
    @unsafe package static func listen(_ proxy: OpaquePointer, _ data: UnsafeMutableRawPointer)
        -> Int32
    {
        unsafe wl_proxy_set_user_data(proxy, data)
        return 0
    }
}

/// A wire ID can be reused while an earlier message is still queued.
final class ClientRoute: Sendable {
    private static let next = Lock<UInt>(0)
    let identity = next.withLock {
        $0 += 1; return $0
    }
    let version: UInt32
    let wireID = Lock<UInt32?>(nil)
    @MainActor weak var owner: AnyObject?
    let latestConfigure = Lock<SurfaceConfigure?>(nil)
    @MainActor var deliveredConfigure: SurfaceConfigure?

    /// Decides on the connection's thread where this object's input goes.
    let gate = Lock<(any WaylandInputGate)?>(nil)
    let render: WaylandRenderReceiver?
    init(version: UInt32, render: WaylandRenderReceiver? = nil) {
        self.version = version
        self.render = render
    }
}

/// Transfers one descriptor through a copyable message. Dropping the last
/// reference before delivery closes the still-owned descriptor.
final class ClientRight: Sendable {
    private let descriptor: Lock<Int32>
    init(_ fd: Int32) { descriptor = Lock(fd) }
    func take() -> Int32 {
        descriptor.withLock { fd in
            defer { fd = -1 }
            return fd
        }
    }
    deinit { WaylandClientOwnedFileDescriptor.closeTransferred(take()) }
}

@MainActor
package final class WaylandProxy<Interface: WaylandClientInterface> {
    let session: ClientSession
    let route: ClientRoute
    var surfaceState: SurfaceState?
    private let parents: [AnyObject]
    private var installed = false
    package private(set) var isLive = true
    package var version: UInt32 { route.version }
    package var identity: UInt { route.identity }
    /// Available after owner-side creation for wire conformance checks.
    package var wireID: UInt32? { route.wireID.withLock { $0 } }

    init(session: ClientSession, route: ClientRoute, retaining parents: [AnyObject] = []) {
        self.session = session
        self.route = route
        self.parents = parents
    }

    func checkedID(in session: ClientSession) throws(WaylandProxyError) -> UInt {
        guard isLive, session === self.session else { throw .destroyed }
        return identity
    }

    func requireSurfaceBatch() throws(WaylandProxyError) {
        guard let packet = session.encoding else { throw .staleSurface }
        for case let surface as WaylandProxy<WlSurfaceClient> in parents
        where surface.identity != packet.surface {
            throw .staleSurface
        }
    }

    func installListener(owner: AnyObject) throws(WaylandProxyError) {
        guard isLive else { throw .destroyed }
        guard !installed else { throw .listenerAlreadyInstalled }
        installed = true
        route.owner = owner
    }

    func invalidate() {
        isLive = false
        surfaceState?.revoke()
        route.owner = nil
    }

    package func destroyLocally() throws(WaylandProxyError) {
        let key = try checkedID(in: session)
        try session.send { (native: NativeClient) throws(WaylandProxyError) in
            unsafe wl_proxy_destroy(try native.proxy(key))
            native.forget(key)
        }
        invalidate()
    }

    isolated deinit {
        if isLive, Interface.self != WlDisplayClient.self {
            invalidate()
            let key = identity
            let bound = version
            try? session.send { (native: NativeClient) throws(WaylandProxyError) in
                // A rejected batch never constructed its callback or feedback.
                guard native.contains(key) else { return }
                let proxy = try unsafe native.proxy(key)
                if let since = Interface.releaseDestructorSince, bound >= since {
                    unsafe Interface.sendReleaseDestructor(proxy)
                } else {
                    unsafe wl_proxy_destroy(proxy)
                }
                native.forget(key)
            }
        }
    }
}

/// Stable identity copied during native dispatch.
package struct WaylandBorrowedProxy<Interface: WaylandClientInterface>: Sendable {
    package let identity: UInt
    package let version: UInt32
    init(_ route: ClientRoute) {
        identity = route.identity
        version = route.version
    }
}

/// A snapshot of a callback's borrowed array.
@safe package struct WaylandClientArrayView: Sendable {
    private let bytes: [UInt8]
    package init(_ array: UnsafeMutablePointer<wl_array>) {
        bytes = unsafe Array(
            UnsafeRawBufferPointer(start: array.pointee.data, count: array.pointee.size))
    }
    package var byteCount: Int { bytes.count }
    package var isEmpty: Bool { bytes.isEmpty }
    package func withUnsafeBytes<Result>(
        _ body: (UnsafeRawBufferPointer) throws -> Result
    ) throws -> Result {
        try bytes.withUnsafeBytes(body)
    }

    package func copiedElements<Element: BitwiseCopyable>(of _: Element.Type = Element.self)
        -> [Element]?
    {
        let size = MemoryLayout<Element>.stride
        guard byteCount.isMultiple(of: size) else { return nil }
        return bytes.withUnsafeBytes { buffer in
            stride(from: 0, to: byteCount, by: size).map {
                unsafe buffer.loadUnaligned(fromByteOffset: $0, as: Element.self)
            }
        }
    }
}

/// Owned bytes marshalled as one Wayland request `array` argument.
@safe package struct WaylandClientArrayArgument: Sendable {
    var byteCount: Int { bytes.count }
    private let bytes: [UInt8]

    package init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    @unsafe
    package func withNativeArray<
        Result: ~Copyable,
        Failure: Error
    >(
        _ body: (
            UnsafeMutablePointer<wl_array>
        ) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        var array = unsafe wl_array()
        unsafe wl_array_init(&array)
        defer { unsafe wl_array_release(&array) }
        if !bytes.isEmpty {
            guard
                let destination = unsafe wl_array_add(
                    &array,
                    bytes.count)
            else {
                preconditionFailure(
                    "wl_array allocation failed while marshalling a request")
            }
            bytes.withUnsafeBytes {
                unsafe destination.copyMemory(
                    from: $0.baseAddress!,
                    byteCount: $0.count)
            }
        }
        return try unsafe body(&array)
    }
}

/// Move-only ownership of a file descriptor transferred by a client event.
@safe package struct WaylandClientOwnedFileDescriptor: ~Copyable {
    private var descriptor: Int32

    package init(_ descriptor: Int32) {
        self.descriptor = descriptor
    }

    package var rawValue: Int32 {
        descriptor
    }

    package consuming func take() -> Int32 {
        let result = descriptor
        descriptor = -1
        return result
    }

    package static func closeTransferred(_ descriptor: Int32) {
        if descriptor >= 0 {
            _ = close(descriptor)
        }
    }

    deinit {
        if descriptor >= 0 {
            _ = close(descriptor)
        }
    }
}
#endif
