import JavaScriptEventLoop
import JavaScriptKit
import NucleusApp
import NucleusAppHostBundle
import NucleusRenderModel
import NucleusLayers
import NucleusRenderHost
import NucleusTextBackend
import NucleusUI

@main
private struct OrbitApplication: App {
    var body: some Scene {
        WindowGroup(StudioView.windowTitle) { StudioView() }
    }

    static func main() throws {
        JavaScriptEventLoop.installGlobalExecutor()
        JavaScriptEventLoop.shared.yieldInterval = .milliseconds(4)
        try NucleusAppRuntime.start(Self.self, on: orbit)
    }
}

@MainActor let orbit = OrbitHost()

// Own the scene independently of the device and canvas. The browser
// waits for an ordinary main-actor job before requesting the first draw.
@MainActor
final class OrbitHost: PlatformAppHost {
    let lifetime = ApplicationLifetime()
    let store: RetainedTreeStore
    private let visual: NucleusLayers.Context
    private(set) var scene: WindowScene?
    private var task: Task<Void, Never>?
    private(set) var ready = false

    init() {
        let resources = SwiftResourceHost()
        let bundle = NucleusAppHostBundle(resourceHost: resources)
        store = RetainedTreeStore(resourceHost: resources)
        let sink = RenderCommitSink(
            store: store, resourceHost: resources, runtimeHost: bundle.layersHost)
        visual = try! NucleusLayers.Context(id: .root, commitSink: sink)
    }

    func makeContext(for request: ScenePresentationRequest) -> NucleusLayers.Context {
        visual
    }

    func makeServices(for request: ScenePresentationRequest) -> UIHostServices {
        let text = TextSystem()
        precondition(SkiaTextLayoutBackend.install(in: text))
        return UIHostServices(
            textSystem: text, pasteboard: Pasteboard(adapter: InMemoryPasteboardAdapter()),
            imageSourceResolver: .directResourcesOnly, diagnosticSink: { print("UI host", $0) })
    }

    func present(_ scene: WindowScene, request: ScenePresentationRequest) {
        precondition(self.scene == nil)
        self.scene = scene
        scene.transition(to: .active)
        scene.windows[0].orderFront()
        scene.windows[0].makeKey()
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
