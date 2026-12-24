import Glibc
import Testing
import WaylandProtocolTypes
@testable import WaylandServer
import WaylandSocketC
import WaylandTestSupport
import WaylandServerDispatch

@MainActor
private final class DispatchTracker {
    var createCount = 0
    var createdVersion: Int32?
    var defaultOwnerDeinitCount = 0
    var overrideReleaseCount = 0
    var overrideOwnerDeinitCount = 0
    var destroyOnlyFallbackDeinitCount = 0
    var destroyOnlyOverrideCount = 0
    var destroyOnlyOverrideDeinitCount = 0
}

@MainActor
private final class DestroyOnlyFallbackOwner {
    private let tracker: DispatchTracker

    init(tracker: DispatchTracker) {
        self.tracker = tracker
    }

    isolated deinit {
        tracker.destroyOnlyFallbackDeinitCount += 1
    }
}

@MainActor
private final class DestroyOnlyOverrideOwner: WlBufferRequests {
    private let tracker: DispatchTracker

    init(tracker: DispatchTracker) {
        self.tracker = tracker
    }

    func destroy(_ request: WaylandRequest<WlBufferServer>) {
        MainActor.preconditionIsolated()
        tracker.destroyOnlyOverrideCount += 1
        let client = request.clientID
        let id = request.objectID
        request.destroy()
        request.destroy()
        request.postNoMemory()
        let sameIdentity = request.clientID == client && request.objectID == id
        #expect(sameIdentity)
    }

    isolated deinit {
        tracker.destroyOnlyOverrideDeinitCount += 1
    }
}

@MainActor
final class TestSurfaceOwner: WlSurfaceRequests {
    var attachedBufferWasNil: [Bool] = []
    var expectedBufferOwner: AnyObject?
    var attachedExpectedBufferOwner = false

    func attach(
        _ request: WaylandRequest<WlSurfaceServer>,
        buffer: WaylandBorrowedObject<WlBufferServer>?,
        x: Int32,
        y: Int32
    ) {
        attachedBufferWasNil.append(buffer == nil)
        if let expectedBufferOwner {
            attachedExpectedBufferOwner =
                buffer?.owner(as: AnyObject.self) === expectedBufferOwner
        }
    }

    func damage(
        _ request: WaylandRequest<WlSurfaceServer>,
        x: Int32,
        y: Int32,
        width: Int32,
        height: Int32
    ) {}

    func frame(
        _ request: WaylandRequest<WlSurfaceServer>,
        callback: WlNewId<WlCallbackServer>
    ) {}

    func setOpaqueRegion(
        _ request: WaylandRequest<WlSurfaceServer>,
        region: WaylandBorrowedObject<WlRegionServer>?
    ) {}

    func setInputRegion(
        _ request: WaylandRequest<WlSurfaceServer>,
        region: WaylandBorrowedObject<WlRegionServer>?
    ) {}

    func commit(_ request: WaylandRequest<WlSurfaceServer>) {}

    func setBufferTransform(
        _ request: WaylandRequest<WlSurfaceServer>,
        transform: WlOutputTransform
    ) {}

    func setBufferScale(
        _ request: WaylandRequest<WlSurfaceServer>,
        scale: Int32
    ) {}

    func damageBuffer(
        _ request: WaylandRequest<WlSurfaceServer>,
        x: Int32,
        y: Int32,
        width: Int32,
        height: Int32
    ) {}

    func offset(
        _ request: WaylandRequest<WlSurfaceServer>,
        x: Int32,
        y: Int32
    ) {}

    func getRelease(
        _ request: WaylandRequest<WlSurfaceServer>,
        callback: WlNewId<WlCallbackServer>
    ) {
        guard let release = callback.createBare() else { return }
        release.handle.sendDone(callback_data: 0)
        release.destroy()
    }
}

@MainActor
private final class TypedDataOfferOwner: WlDataOfferRequests {
    var acceptedMimeTypes: [String?] = []
    var receivedMimeType: String?
    var receivedDescriptorWasOpen = false
    var receivedDescriptor: Int32 = -1
    var actionRawValues: (UInt32, UInt32)?

    func accept(
        _ request: WaylandRequest<WlDataOfferServer>,
        serial: UInt32,
        mime_type: String?
    ) {
        acceptedMimeTypes.append(mime_type)
    }

    func receive(
        _ request: WaylandRequest<WlDataOfferServer>,
        mime_type: String,
        fd: consuming WaylandOwnedFileDescriptor
    ) {
        receivedMimeType = mime_type
        receivedDescriptor = fd.rawValue
        receivedDescriptorWasOpen = fcntl(fd.rawValue, F_GETFD) >= 0
    }

    func finish(_ request: WaylandRequest<WlDataOfferServer>) {}

    func setActions(
        _ request: WaylandRequest<WlDataOfferServer>,
        dnd_actions: WlDataDeviceManagerDndAction,
        preferred_action: WlDataDeviceManagerDndAction
    ) {
        actionRawValues = (dnd_actions.rawValue, preferred_action.rawValue)
    }
}

@MainActor
private final class TypedViewportOwner: WpViewportRequests {
    var source: (Double, Double, Double, Double)?

    func setSource(
        _ request: WaylandRequest<WpViewportServer>,
        x: Double,
        y: Double,
        width: Double,
        height: Double
    ) {
        source = (x, y, width, height)
    }

    func setDestination(
        _ request: WaylandRequest<WpViewportServer>,
        width: Int32,
        height: Int32
    ) {}
}

@MainActor
private final class TypedSubcompositorOwner: WlSubcompositorRequests {
    let expectedSurface: AnyObject
    let expectedParent: AnyObject
    var receivedExpectedObjects = false

    init(expectedSurface: AnyObject, expectedParent: AnyObject) {
        self.expectedSurface = expectedSurface
        self.expectedParent = expectedParent
    }

    func getSubsurface(
        _ request: WaylandRequest<WlSubcompositorServer>,
        id: WlNewId<WlSubsurfaceServer>,
        surface: WaylandBorrowedObject<WlSurfaceServer>,
        parent: WaylandBorrowedObject<WlSurfaceServer>
    ) {
        receivedExpectedObjects =
            surface.owner(as: AnyObject.self) === expectedSurface
            && parent.owner(as: AnyObject.self) === expectedParent
        _ = id._createBare()
        let original = surface.retainedReference()
        #expect(original?.destroy() == true)
        let owner = surface.owner(as: AnyObject.self)
        let retained = surface.retainedReference()
        #expect(owner == nil && retained == nil)
    }
}

@MainActor
private final class TestRegionOwner: WlRegionRequests {
    func add(
        _ request: WaylandRequest<WlRegionServer>,
        x: Int32,
        y: Int32,
        width: Int32,
        height: Int32
    ) {}

    func subtract(
        _ request: WaylandRequest<WlRegionServer>,
        x: Int32,
        y: Int32,
        width: Int32,
        height: Int32
    ) {}
}

@MainActor
private final class DefaultReleaseCompositor: WlCompositorRequests {
    private let tracker: DispatchTracker

    init(tracker: DispatchTracker) {
        self.tracker = tracker
    }

    isolated deinit {
        tracker.defaultOwnerDeinitCount += 1
    }

    func createSurface(
        _ request: WaylandRequest<WlCompositorServer>,
        id: WlNewId<WlSurfaceServer>
    ) {
        MainActor.preconditionIsolated()
        tracker.createCount += 1
        tracker.createdVersion = id.version
        _ = id.create { _ in TestSurfaceOwner() }
    }

    func createRegion(
        _ request: WaylandRequest<WlCompositorServer>,
        id: WlNewId<WlRegionServer>
    ) {
        _ = id.create { _ in TestRegionOwner() }
    }
}

@MainActor
private final class OverrideReleaseCompositor: WlCompositorRequests {
    private let tracker: DispatchTracker

    init(tracker: DispatchTracker) {
        self.tracker = tracker
    }

    isolated deinit {
        tracker.overrideOwnerDeinitCount += 1
    }

    func createSurface(
        _ request: WaylandRequest<WlCompositorServer>,
        id: WlNewId<WlSurfaceServer>
    ) {
        _ = id.create { _ in TestSurfaceOwner() }
    }

    func createRegion(
        _ request: WaylandRequest<WlCompositorServer>,
        id: WlNewId<WlRegionServer>
    ) {
        _ = id.create { _ in TestRegionOwner() }
    }

    func release(_ request: WaylandRequest<WlCompositorServer>) {
        MainActor.preconditionIsolated()
        tracker.overrideReleaseCount += 1
        request.destroy()
    }
}

@MainActor
@Suite
struct ServerDispatchIsolationTests {
    private func connect(_ display: WaylandDisplay) throws -> (WaylandTestClient, WaylandClientID) {
        var identity: WaylandClientID?
        let peer = WaylandTestClient(display: display) {
            (socket: consuming WaylandOwnedFileDescriptor) in
            identity = display.adoptClient(fd: socket)
            return identity != nil
        }
        return (try #require(peer), try #require(identity))
    }

    @Test func generatedRequestTrampolinesMarshalTypedValues() throws {
        let display = try #require(WaylandDisplay())
        let (peer, client) = try connect(display)
        defer { peer.destroy() }
        let offerOwner = TypedDataOfferOwner()
        let viewportOwner = TypedViewportOwner()
        let child = TestSurfaceOwner()
        let parent = TestSurfaceOwner()
        let buffer = DestroyOnlyFallbackOwner(tracker: DispatchTracker())
        child.expectedBufferOwner = buffer
        let subcompositor = TypedSubcompositorOwner(expectedSurface: child, expectedParent: parent)
        let offer = display.withNewID(
            on: client, id: 2, interface: WlDataOfferServer.self, version: 3
        ) {
            $0.create { _ in offerOwner }
        }
        let viewport = display.withNewID(
            on: client, id: 3, interface: WpViewportServer.self, version: 1
        ) {
            $0.create { _ in viewportOwner }
        }
        let first = display.withNewID(
            on: client, id: 4, interface: WlSurfaceServer.self, version: 1
        ) {
            $0.create { _ in child }
        }
        let second = display.withNewID(
            on: client, id: 5, interface: WlSurfaceServer.self, version: 1
        ) {
            $0.create { _ in parent }
        }
        let storage = display.withNewID(
            on: client, id: 6, interface: WlBufferServer.self, version: 1
        ) {
            $0.create { _ in buffer }
        }
        let sub = display.withNewID(
            on: client, id: 7, interface: WlSubcompositorServer.self, version: 1
        ) {
            $0.create { _ in subcompositor }
        }
        try #require(
            offer != nil && viewport != nil && first != nil && second != nil && storage != nil
                && sub != nil)
        var wire = WireBuilder()
        wire.message(object: 2, opcode: 0) {
            $0.uint(1); $0.uint(0)
        }
        wire.message(object: 2, opcode: 0) {
            $0.uint(2); $0.string("")
        }
        wire.message(object: 2, opcode: 1) { $0.string("text/plain") }
        wire.message(object: 2, opcode: 4) {
            $0.uint(0x8000_0001); $0.uint(0x4000_0000)
        }
        wire.message(object: 3, opcode: 1) {
            $0.int(320)
            $0.int(-640)
            $0.int(163968)
            $0.int(123072)
        }
        for id: UInt32 in [0, 6] {
            wire.message(object: 4, opcode: 1) {
                $0.object(id); $0.int(0); $0.int(0)
            }
        }
        wire.message(object: 7, opcode: 1) {
            $0.newId(8); $0.object(4); $0.object(5)
        }
        let fd = dup(STDIN_FILENO)
        try #require(fd >= 0)
        try peer.send(wire, fds: OwnedTestFD(fd))
        // A turn is bounded in time, so one dispatch can end before the
        // batch does. Dispatch until its last request arrives.
        peer.pump { subcompositor.receivedExpectedObjects }
        #expect(offerOwner.acceptedMimeTypes == [nil, ""])
        #expect(offerOwner.receivedMimeType == "text/plain")
        #expect(offerOwner.receivedDescriptorWasOpen)
        #expect(fcntl(offerOwner.receivedDescriptor, F_GETFD) == -1)
        #expect(errno == EBADF)
        #expect(offerOwner.actionRawValues?.0 == 0x8000_0001)
        #expect(offerOwner.actionRawValues?.1 == 0x4000_0000)
        #expect(viewportOwner.source?.0 == 1.25)
        #expect(viewportOwner.source?.1 == -2.5)
        #expect(viewportOwner.source?.2 == 640.5)
        #expect(viewportOwner.source?.3 == 480.75)
        #expect(child.attachedBufferWasNil == [true, false])
        #expect(child.attachedExpectedBufferOwner)
        #expect(subcompositor.receivedExpectedObjects)
    }

    /// The host watches the event loop's descriptor for new events alone, so
    /// a turn that may have left requests in a socket has to ask for another.
    /// A read ends at the message that carries descriptors.
    @Test func requestsBehindADescriptorAreServedWithoutNewInput() throws {
        let display = try #require(WaylandDisplay())
        let (peer, client) = try connect(display)
        defer { peer.destroy() }
        let owner = TypedDataOfferOwner()
        let offer = display.withNewID(
            on: client, id: 2, interface: WlDataOfferServer.self, version: 3
        ) {
            $0.create { _ in owner }
        }
        try #require(offer != nil)
        peer.pump()

        let host = epoll_create1(Int32(EPOLL_CLOEXEC))
        try #require(host >= 0)
        defer { close(host) }
        var interest = unsafe epoll_event()
        unsafe interest.events = EPOLLIN.rawValue | EPOLLET.rawValue
        try #require(unsafe epoll_ctl(host, EPOLL_CTL_ADD, display.eventLoopFd, &interest) == 0)
        var event = unsafe epoll_event()
        while unsafe epoll_wait(host, &event, 1, 0) > 0 { display.dispatch() }

        var receive = WireBuilder()
        receive.message(object: 2, opcode: 1) { $0.string("text/plain") }
        try peer.send(receive, fds: OwnedTestFD(dup(STDIN_FILENO)))
        var accept = WireBuilder()
        accept.message(object: 2, opcode: 0) {
            $0.uint(1); $0.string("text/plain")
        }
        try #require(peer.send(accept))
        while unsafe epoll_wait(host, &event, 1, 100) > 0 { display.dispatch() }
        #expect(owner.receivedMimeType == "text/plain")
        #expect(owner.acceptedMimeTypes == ["text/plain"])
    }

    @Test func generatedServerDispatchIsolatesNewIDAndDestructorRequests() throws {
        let display = try #require(WaylandDisplay())
        let (peer, client) = try connect(display)
        defer { peer.destroy() }
        let tracker = DispatchTracker()
        let version = WlCompositorServer.maximumVersion
        let first = display.withNewID(
            on: client, id: 2, interface: WlCompositorServer.self, version: version
        ) {
            $0.create { _ in DefaultReleaseCompositor(tracker: tracker) }.map { _ in true }
        }
        try #require(first == true)
        var create = WireBuilder()
        create.message(object: 2, opcode: 0) { $0.newId(3) }
        try #require(peer.send(create))
        peer.pump { tracker.createCount == 1 }
        #expect(tracker.createCount == 1)
        #expect(tracker.createdVersion == min(version, WlSurfaceServer.maximumVersion))
        let second = display.withNewID(
            on: client, id: 4, interface: WlCompositorServer.self, version: version
        ) {
            $0.create { _ in OverrideReleaseCompositor(tracker: tracker) }.map { _ in true }
        }
        try #require(second == true)
        var fallback: WaylandResourceHandle<WlBufferServer>?
        let buffer = display.withNewID(
            on: client, id: 5, interface: WlBufferServer.self, version: 1
        ) {
            $0.create { handle in
                fallback = handle
                return DestroyOnlyFallbackOwner(tracker: tracker)
            }.map { _ in true }
        }
        try #require(buffer == true)
        let override = display.withNewID(
            on: client, id: 6, interface: WlBufferServer.self, version: 1
        ) {
            $0.create { _ in DestroyOnlyOverrideOwner(tracker: tracker) }.map { _ in true }
        }
        try #require(override == true)
        var destroy = WireBuilder()
        try #require(version == 7)
        destroy.message(object: 2, opcode: 2) { _ in }
        destroy.message(object: 4, opcode: 2) { _ in }
        for id: UInt32 in [5, 6] {
            destroy.message(object: id, opcode: 0) { _ in }
        }
        try #require(peer.send(destroy))
        peer.pump { tracker.destroyOnlyOverrideDeinitCount == 1 }
        #expect(tracker.defaultOwnerDeinitCount == 1)
        #expect(tracker.overrideReleaseCount == 1)
        #expect(tracker.overrideOwnerDeinitCount == 1)
        #expect(tracker.destroyOnlyFallbackDeinitCount == 1)
        #expect(fallback?.sendRelease() == false)
        #expect(tracker.destroyOnlyOverrideCount == 1)
        #expect(tracker.destroyOnlyOverrideDeinitCount == 1)
    }
}
