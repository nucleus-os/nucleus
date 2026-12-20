import Glibc
import Testing
import WaylandServerDispatch

@testable import WaylandServer

/// Serialized because every test runs on the main actor and several bound how
/// long they wait for a worker: run together, one test's wait would also count
/// the time the others hold the actor.
@MainActor
@Suite(.serialized)
struct WaylandResourceOwnershipTests {
    private final class Owner {}
    private final class ChildOwner {
        let resource: WaylandResourceHandle<WlCallbackServer>
        init(resource: WaylandResourceHandle<WlCallbackServer>) {
            self.resource = resource
        }
    }

    @MainActor private final class Fixture {
        let display: WaylandDisplay
        let client: WaylandClientID
        let peer: Int32

        init() throws {
            let display = try #require(WaylandDisplay())
            var sockets: [Int32] = [-1, -1]
            try #require(unsafe socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &sockets) == 0)
            guard let identity = display.adoptClient(fd: WaylandOwnedFileDescriptor(sockets[0]))
            else {
                close(sockets[1])
                throw Failure.adoption
            }
            self.display = display
            client = identity
            peer = sockets[1]
        }

        enum Failure: Error { case adoption }

        deinit { close(peer) }

        func callback(_ id: UInt32 = 2) throws -> WaylandResourceReference<WlCallbackServer> {
            let created = display.withNewID(
                on: client, id: id,
                interface: WlCallbackServer.self, version: 1
            ) { $0.createBare() }
            return try #require(created)
        }

        func create(
            _ id: UInt32 = 2, owner: (WaylandResourceHandle<WlCallbackServer>) -> ChildOwner?,
            installed: (ChildOwner) -> Void = { _ in }
        ) -> ChildOwner? {
            display.withNewID(on: client, id: id, interface: WlCallbackServer.self, version: 1) {
                $0.create(owner: owner, installed: installed)
            }
        }
    }

    @Test func ownerRecoveryRequiresExactInterfaceAndImplementationIdentity() throws {
        let fixture = try Fixture()
        let owner = try #require(fixture.create { ChildOwner(resource: $0) })
        #expect(owner.resource.owner(as: ChildOwner.self) === owner)
        #expect(owner.resource.owner(as: Owner.self) == nil)
        let wrong = fixture.display.reference(
            on: fixture.client, id: 2, interface: WlSurfaceServer.self)
        #expect(wrong == nil)
        let bare = try fixture.callback(3)
        #expect(bare.handle.owner(as: AnyObject.self) == nil)
    }

    @Test func failedCreationPreservesOwnerAndDoesNotInstall() throws {
        let fixture = try Fixture()
        let live = try fixture.callback()
        let owner = ChildOwner(resource: live.handle)
        var constructed = false
        var installed = false
        let conflict = fixture.create(
            owner: { _ in
                constructed = true
                return owner
            }, installed: { _ in installed = true })
        #expect(conflict == nil)
        #expect(!constructed && !installed)
        #expect(owner.resource.isLive)
        fixture.display.destroyClients()
        let afterDisconnect = fixture.create(
            owner: { _ in
                constructed = true
                return owner
            }, installed: { _ in installed = true })
        #expect(afterDisconnect == nil)
        #expect(!constructed && !installed)
    }

    @Test func newIDIsSingleUseEvenWhenConstructionFails() throws {
        let fixture = try Fixture()
        let duplicate = fixture.display.withNewID(
            on: fixture.client, id: 2,
            interface: WlCallbackServer.self, version: 1
        ) { argument in
            let other = argument
            let rejected: ChildOwner? = argument.create { _ in nil }
            #expect(rejected == nil)
            return other.createBare()
        }
        #expect(duplicate == nil)
    }

    @Test func rejectedOwnerLeavesNoLiveHandle() throws {
        let fixture = try Fixture()
        var observed: WaylandResourceHandle<WlCallbackServer>?
        var installed = false
        let owner = fixture.create(
            owner: {
                observed = $0
                return nil
            }, installed: { _ in installed = true })
        #expect(owner == nil)
        #expect(!installed)
        #expect(observed?.isLive == false)
    }

    @Test func oldHandleStaysDeadWhenIDIsReused() throws {
        let fixture = try Fixture()
        var owner = fixture.create { ChildOwner(resource: $0) }
        weak let observed = owner
        let old = try #require(owner?.resource)
        owner = nil
        #expect(observed != nil)
        #expect(old.destroy())
        #expect(observed == nil)
        let replacement = try fixture.callback()
        #expect(!old.isLive)
        #expect(!old.destroy())
        #expect(!old.sendDone(callback_data: 1))
        #expect(replacement.isLive)
    }

    @Test func typedReferenceDestructionIsIdempotent() throws {
        let fixture = try Fixture()
        let reference = try fixture.callback()
        #expect(reference.isLive)
        #expect(reference.version == 1)
        #expect(reference.objectID == 2)
        #expect(reference.clientID == fixture.client)
        #expect(reference.destroy())
        #expect(!reference.destroy())
        #expect(!reference.isLive)
        #expect(reference.version == nil)
        #expect(reference.objectID == nil)
        #expect(reference.clientID == nil)
    }

    @Test func semanticOwnerSurvivesWireDestructionUntilReferenceRelease() throws {
        let fixture = try Fixture()
        _ = try fixture.callback()
        var owner: Owner? = Owner()
        weak let observedOwner = owner
        var reference = fixture.display.reference(
            on: fixture.client, id: 2,
            interface: WlCallbackServer.self, retaining: owner)
        try #require(reference != nil)
        owner = nil
        #expect(observedOwner != nil)
        #expect(reference?.retainedSemanticOwner(as: Owner.self) === observedOwner)
        fixture.display.destroyClients()
        #expect(reference?.isLive == false)
        #expect(observedOwner != nil)
        reference = nil
        #expect(observedOwner == nil)
    }

    @Test
    func shmMetadataRejectsInvalidNativeLayouts() {
        #expect(
            WaylandShmMetadata(
                format: 0, width: 0, height: 1, stride: 4) == nil)
        #expect(
            WaylandShmMetadata(
                format: 0, width: -1, height: 1, stride: 4) == nil)
        #expect(
            WaylandShmMetadata(
                format: 0, width: 1, height: 0, stride: 4) == nil)
        #expect(
            WaylandShmMetadata(
                format: 0, width: 1, height: -1, stride: 4) == nil)
        #expect(
            WaylandShmMetadata(
                format: 0, width: 1, height: 1, stride: -1) == nil)
        #expect(
            WaylandShmMetadata(
                format: 0, width: 2, height: 2, stride: 8)?.byteCount
                == 16)
    }

    @Test
    func parentScopedChildCreationIsTransactional() throws {
        let fixture = try Fixture()
        defer { fixture.display.destroyClients() }
        let parent = try fixture.callback().handle
        var order: [String] = []
        let child: ChildOwner? = WaylandResource.createChild(
            parent: parent,
            interface: WlCallbackServer.self,
            version: 99,
            owner: {
                order.append("owner")
                return ChildOwner(resource: $0)
            },
            handler: { $0 },
            installed: { _ in order.append("installed") },
            publish: {
                order.append("publish")
                #expect($0.clientID == parent.clientID)
                return true
            })
        let liveChild = try #require(child)
        #expect(order == ["owner", "publish", "installed"])
        #expect(liveChild.resource.version == 1)
        #expect(liveChild.resource.clientID == parent.clientID)
        #expect(liveChild.resource.objectID != nil)
        #expect(liveChild.resource.destroy())

        var ownerFailureHandle: WaylandResourceHandle<WlCallbackServer>?
        let ownerFailure: ChildOwner? =
            WaylandResource.createChild(
                parent: parent,
                interface: WlCallbackServer.self,
                version: 1,
                owner: {
                    ownerFailureHandle = $0
                    return nil
                },
                handler: { $0 },
                installed: { _ in
                    Issue.record("owner failure installed a child")
                },
                publish: { _ in
                    Issue.record("owner failure published a child")
                    return true
                })
        #expect(ownerFailure == nil)
        #expect(ownerFailureHandle?.isLive == false)

        var publicationFailureHandle: WaylandResourceHandle<WlCallbackServer>?
        weak var publicationFailureOwner: ChildOwner?
        var publicationFailureInstalled = false
        let publicationFailure: ChildOwner? =
            WaylandResource.createChild(
                parent: parent,
                interface: WlCallbackServer.self,
                version: 1,
                owner: {
                    publicationFailureHandle = $0
                    let owner = ChildOwner(resource: $0)
                    publicationFailureOwner = owner
                    return owner
                },
                handler: { $0 },
                installed: { _ in
                    publicationFailureInstalled = true
                },
                publish: { _ in false })
        #expect(publicationFailure == nil)
        #expect(publicationFailureHandle?.isLive == false)
        #expect(publicationFailureOwner == nil)
        #expect(!publicationFailureInstalled)

        enum Stage: CaseIterable { case construct, bind, publish, install }
        for stage in Stage.allCases {
            var visited: [Stage] = []
            let destroyed: ChildOwner? = WaylandResource.createChild(
                parent: parent,
                interface: WlCallbackServer.self,
                version: 1,
                owner: { handle in
                    visited.append(.construct)
                    if stage == .construct { handle.destroy() }
                    return ChildOwner(resource: handle)
                },
                handler: { owner in
                    visited.append(.bind)
                    if stage == .bind { owner.resource.destroy() }
                    return owner
                },
                installed: { owner in
                    visited.append(.install)
                    if stage == .install { owner.resource.destroy() }
                },
                publish: { handle in
                    visited.append(.publish)
                    if stage == .publish { handle.destroy() }
                    return true
                })
            #expect(destroyed == nil)
            #expect(visited == Array(Stage.allCases.prefix { $0 != stage }) + [stage])
        }

        #expect(parent.destroy())
        let afterParentDestruction: ChildOwner? =
            WaylandResource.createChild(
                parent: parent,
                interface: WlCallbackServer.self,
                version: 1,
                owner: { ChildOwner(resource: $0) },
                handler: { $0 },
                installed: { _ in },
                publish: { _ in true })
        #expect(afterParentDestruction == nil)
    }

    @Test func exhaustedServerIDsFailBeforeConstructingAnOwner() throws {
        let fixture = try Fixture()
        let parent = try fixture.callback().handle
        var count = 0
        while parent.isLive {
            var constructed = false
            let child: ChildOwner? = WaylandResource.createChild(
                parent: parent, interface: WlCallbackServer.self, version: 1,
                owner: {
                    constructed = true; return ChildOwner(resource: $0)
                },
                handler: { $0 }, installed: { _ in }, publish: { _ in true })
            if child == nil {
                #expect(!constructed)
                #expect(count > 0)
                return
            }
            count += 1
        }
        Issue.record("parent invalidated before allocation failed")
    }
}
