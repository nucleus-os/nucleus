import NucleusApp
import NucleusUI
import Testing

@MainActor
@Suite struct NucleusAppLifecycleTests {
    private struct TwoSceneApp: App {
        var body: some Scene {
            WindowGroup("Primary") {
                View()
            }
            WindowGroup(
                "Notice",
                role: .notification,
                activationPolicy: .nonactivating
            ) {
                View()
            }
        }
    }

    private final class ReturningApp: App {
        static weak var latest: ReturningApp?

        init() { Self.latest = self }

        var body: some Scene {
            WindowGroup("Returning") { View() }
        }
    }

    @Test func launchReturnsWithIndependentOwnersAndDetachIsTerminal() throws {
        let first = InMemoryAppHost()
        let second = InMemoryAppHost()
        try NucleusAppRuntime.start(ReturningApp.self, on: first)
        let retained = { [weak app = ReturningApp.latest] in app }
        let scene = try #require(first.presentedScenes.first?.scene)
        try NucleusAppRuntime.start(ReturningApp.self, on: second)
        #expect(retained() != nil)
        #expect(retained() !== ReturningApp.latest)
        #expect(throws: PlatformAppHostError.alreadyLaunched) {
            try NucleusAppRuntime.start(ReturningApp.self, on: first)
        }
        var callbacks = 0
        scene.onActivationChange = { state in
            #expect(state == .disconnected)
            #expect(retained() != nil)
            callbacks += 1
            first.detach()
        }
        first.detach()
        first.detach()
        #expect(callbacks == 1)
        #expect(retained() == nil)
        #expect(first.presentedScenes.isEmpty)
        #expect(throws: PlatformAppHostError.detached) {
            try NucleusAppRuntime.start(ReturningApp.self, on: first)
        }
        #expect(ReturningApp.latest != nil)
        #expect(second.presentedScenes.count == 1)
        second.detach()
        #expect(ReturningApp.latest == nil)
    }

    @Test func retainedContextsLoseTheirServicesOnHostDetach() async throws {
        let host = InMemoryAppHost()
        try NucleusAppRuntime.start(TwoSceneApp.self, on: host)
        let contexts = host.presentedScenes.map { $0.scene.uiContext }
        try #require(contexts.count == 2)
        for context in contexts {
            try await context.services.pasteboard.writeString("attached")
        }
        host.detach()
        for context in contexts {
            await #expect(throws: PasteboardFailure.unavailable) {
                try await context.services.pasteboard.readString()
            }
            let result = await context.imageRequests.resolve(.resource("missing"))
            guard case .failure(.shutdown) = result else {
                Issue.record("retained image pipeline still accepts work")
                continue
            }
        }
    }

    private enum Failure: Error { case rejected }
    private struct FailingApp: App {
        var body: some Scene {
            WindowGroup("Accepted") { View() }
            WindowGroup("Rejected") { () throws -> View in throw Failure.rejected }
        }
    }

    @Test func returningEntryConsumesOnlyItsOwnHost() throws {
        let first = InMemoryAppHost()
        let second = InMemoryAppHost()
        try NucleusAppRuntime.enter(on: first) {
            #expect(throws: PlatformAppHostError.alreadyLaunched) {
                try NucleusAppRuntime.enter(on: second) {}
            }
            NucleusAppRuntime.launch(ReturningApp.self)
        }
        try NucleusAppRuntime.enter(on: second) { NucleusAppRuntime.launch(ReturningApp.self) }
        #expect(first.presentedScenes.count == 1)
        #expect(second.presentedScenes.count == 1)
        first.detach()
        #expect(second.presentedScenes.count == 1)
        second.detach()
    }

    @Test func returningEntryRejectsMissingRepeatedAndFailedLaunch() throws {
        let missing = InMemoryAppHost()
        #expect(throws: PlatformAppHostError.self) { try NucleusAppRuntime.enter(on: missing) {} }
        #expect(missing.lifetime.isDetached)
        let duplicate = InMemoryAppHost()
        #expect(throws: PlatformAppHostError.alreadyLaunched) {
            try NucleusAppRuntime.enter(on: duplicate) {
                NucleusAppRuntime.launch(ReturningApp.self)
                NucleusAppRuntime.launch(ReturningApp.self)
            }
        }
        #expect(duplicate.presentedScenes.isEmpty)
        let failed = InMemoryAppHost()
        #expect(throws: Failure.rejected) {
            try NucleusAppRuntime.enter(on: failed) { NucleusAppRuntime.launch(FailingApp.self) }
        }
        #expect(failed.lifetime.isDetached)
    }

    @Test func aFailedSecondSceneTearsDownTheFirst() {
        let host = InMemoryAppHost()
        #expect(throws: Failure.rejected) {
            try NucleusAppRuntime.start(FailingApp.self, on: host)
        }
        #expect(host.lifetime.isDetached)
        #expect(host.presentedScenes.isEmpty)
    }

    @Test func deferredConnectionsAreIndependent() throws {
        let host = InMemoryAppHost()
        try NucleusAppRuntime.register(FailingApp.self, on: host)
        #expect(host.presentedScenes.isEmpty)
        try NucleusAppRuntime.attach(0, on: host)
        let first = try #require(host.presentedScenes.first?.scene)
        first.transition(to: .active)
        #expect(throws: Failure.rejected) { try NucleusAppRuntime.attach(1, on: host) }
        #expect(first.activationState == .active)
        #expect(host.presentedScenes.count == 1)
        let window = try #require(first.windows.first)
        let root = try #require(window.contentView)
        first.setFrameRequestHandler {}
        window.setFrame(Rect(width: 120, height: 80))
        window.orderFront()
        var callbacks = 0
        let request = root.requestFrames { _ in callbacks += 1 }
        _ = try first.runFrame(FrameTime(targetPresentationNanoseconds: 16_666_667))
        request.cancel()
        #expect(callbacks == 1)
        #expect(first.hitTest(at: Point(x: 30, y: 40))?.view === root)
        try NucleusAppRuntime.attach(0, on: host)
        let second = host.presentedScenes[1]
        #expect(second.request.id.rawValue == 3)
        #expect(first.uiContext !== second.scene.uiContext)
        #expect(first.windows[0].contentView !== second.scene.windows[0].contentView)
        host.detach()
        #expect(throws: PlatformAppHostError.detached) { try NucleusAppRuntime.attach(0, on: host) }
    }

    @Test func appMaterializesMultipleScenesOnceIntoIndependentContexts() throws {
        let host = InMemoryAppHost()
        defer { host.detach() }
        try NucleusAppRuntime.start(TwoSceneApp.self, on: host)

        #expect(host.presentedScenes.count == 2)
        let primary = host.presentedScenes[0]
        let notice = host.presentedScenes[1]
        #expect(primary.request.id == SceneID(rawValue: 1))
        #expect(notice.request.id == SceneID(rawValue: 2))
        #expect(primary.request.role == .application)
        #expect(notice.request.role == .notification)
        #expect(notice.request.activationPolicy == .nonactivating)
        #expect(primary.scene.uiContext !== notice.scene.uiContext)
        #expect(primary.scene.windows[0].id != notice.scene.windows[0].id)
    }

    @Test func hostLifecycleTransitionsAreDeterministicAndDisconnectIsTerminal()
        throws
    {
        let host = InMemoryAppHost()
        defer { host.detach() }
        try NucleusAppRuntime.start(TwoSceneApp.self, on: host)
        let scene = host.presentedScenes[0].scene
        var observed: [SceneActivationState] = []
        scene.onActivationChange = { observed.append($0) }

        scene.transition(to: .active)
        scene.transition(to: .inactive)
        try scene.disconnect()
        try scene.disconnect()
        scene.transition(to: .active)

        #expect(observed == [.active, .inactive, .disconnected])
        #expect(scene.activationState == .disconnected)
        #expect(scene.windows.isEmpty)
        #expect(throws: UIError.self) {
            _ = try scene.publish()
        }
    }
}
