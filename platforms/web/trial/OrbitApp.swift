import JavaScriptEventLoop
import JavaScriptKit
import NucleusApp
import AppHostBundle
import RenderModel
import Layers
import RenderHost
import TextBackend
import NucleusUI

// Browser assembly runs before the consumer's ordinary Nucleus.App.main().
@MainActor @c(installWebHost)
public func installWebHost() {
    JavaScriptEventLoop.installGlobalExecutor()
    JavaScriptEventLoop.shared.yieldInterval = .milliseconds(4)
    NucleusAppRuntime.installHost(orbit)
}

@MainActor let orbit = OrbitHost()

// Own the scene independently of the device and canvas. The browser
// waits for an ordinary main-actor job before requesting the first draw.
@MainActor
final class OrbitHost: PlatformAppHost {
    let lifetime = ApplicationLifetime()
    let store: RetainedTreeStore
    private let visual: Layers.Context
    private(set) var scene: WindowScene?
    private var task: Task<Void, Never>?
    private(set) var ready = false

    init() {
        let resources = SwiftResourceHost()
        let bundle = NucleusAppHostBundle(resourceHost: resources)
        store = RetainedTreeStore(resourceHost: resources)
        let sink = RenderCommitSink(
            store: store, resourceHost: resources, runtimeHost: bundle.layersHost)
        visual = try! Layers.Context(id: .root, commitSink: sink)
    }

    func makeContext(for request: ScenePresentationRequest) -> Layers.Context {
        visual
    }

    func makeServices(for request: ScenePresentationRequest) -> UIHostServices {
        let text = TextSystem()
        precondition(SkiaTextLayoutBackend.install(in: text))
        #if WEB_APPLICATION
        let adapter = BrowserPasteboard()
        #else
        let adapter = UnavailablePasteboardAdapter()
        #endif
        return UIHostServices(
            textSystem: text, pasteboard: Pasteboard(adapter: adapter),
            imageSourceResolver: .directResourcesOnly, diagnosticSink: { print("UI host", $0) })
    }

    func present(_ scene: WindowScene, request: ScenePresentationRequest)
        throws(PlatformAppHostError)
    {
        guard self.scene == nil, scene.windows.count == 1 else {
            throw .presentationFailed("This document owns one window")
        }
        self.scene = scene
        scene.transition(to: .active)
        scene.windows[0].orderFront()
        scene.windows[0].makeKey()
        #if WEB_APPLICATION
        let driver = JSObject.global.orbitDriver.object!
        scene.setFrameRequestHandler { _ = driver.invalidate!() }
        #endif
    }

    func run() {
        task = Task {
            let driver = JSObject.global.orbitDriver.object!
            _ = try! await JSPromise(unsafelyWrapping: driver.nextTurn!().object!).value()
            guard !Task.isCancelled else { return }
            ready = true
            _ = driver.ready!()
        }
    }

    var started: Bool { task != nil && scene != nil }

    func tearDownScenes() {
        task?.cancel()
        task = nil
        ready = false
        try! scene?.disconnect()
        scene?.uiContext.services.pasteboard.shutdown()
        scene?.uiContext.imageRequests.shutdown()
        scene = nil
    }
}

@MainActor @c(webHostStarted)
public func webHostStarted() -> Bool { orbit.started }
