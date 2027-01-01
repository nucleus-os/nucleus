import JavaScriptEventLoop
import JavaScriptKit
import BitmeadowApp
import AppHostBundle
import Layers
import RenderHost
import RenderModel
import BitmeadowUI

// Own the scene independently of the device and canvas. The browser
// waits for an ordinary main-actor job before requesting the first draw.
@MainActor
package final class WebAppHost: PlatformAppHost {
    package let lifetime = ApplicationLifetime()
    package let store: RetainedTreeStore
    private let visual: Layers.Context
    private let externalImages: any ExternalImageService
    private let makeText: @MainActor () -> TextSystem
    private var driver: JSObject?
    private var document: WebDocument?
    package private(set) var scene: WindowScene?
    private var task: Task<Void, Never>?
    package private(set) var ready = false

    // Assembly selects typography and supplies a short-lived launch binding.
    // Capture the driver before App.main returns to the browser.
    package static func install(
        externalImages: any ExternalImageService,
        makeText: @escaping @MainActor () -> TextSystem
    ) throws -> WebAppHost {
        JavaScriptEventLoop.installGlobalExecutor()
        JavaScriptEventLoop.shared.yieldInterval = .milliseconds(4)
        guard let driver = JSObject.global.bitmeadowLaunch.object else {
            throw PlatformAppHostError.presentationFailed("Missing browser driver")
        }
        let host = try WebAppHost(
            driver: driver, externalImages: externalImages, makeText: makeText)
        WebResources.lookup = { [weak host] name in
            host?.document?.binding.resource.function?(name).string
        }
        BitmeadowAppRuntime.installHost(host)
        return host
    }

    private init(
        driver: JSObject, externalImages: any ExternalImageService,
        makeText: @escaping @MainActor () -> TextSystem
    ) throws {
        self.externalImages = externalImages
        self.driver = driver
        self.makeText = makeText
        document = driver.document.object.map { WebDocument($0) }
        let resources = SwiftResourceHost()
        let bundle = BitmeadowAppHostBundle(resourceHost: resources)
        store = RetainedTreeStore(resourceHost: resources)
        let sink = RenderCommitSink(
            store: store, resourceHost: resources, runtimeHost: bundle.layersHost)
        visual = try Layers.Context(id: .root, commitSink: sink)
    }

    package func makeContext(for request: ScenePresentationRequest) -> Layers.Context {
        visual
    }

    package func makeServices(for request: ScenePresentationRequest) -> UIHostServices {
        let adapter: any PasteboardAdapter
        if let document {
            adapter = BrowserPasteboard(document.binding)
        } else {
            adapter = UnavailablePasteboardAdapter()
        }
        return UIHostServices(
            textSystem: makeText(), pasteboard: Pasteboard(adapter: adapter),
            imageSourceResolver: .directResourcesOnly, externalImages: externalImages,
            diagnosticSink: { print("UI host", $0) })
    }

    package func present(_ scene: WindowScene, request: ScenePresentationRequest)
        throws(PlatformAppHostError)
    {
        guard driver != nil, self.scene == nil, scene.windows.count == 1 else {
            throw .presentationFailed("This document owns one window")
        }
        self.scene = scene
        scene.defaultControlCursor = { control in
            guard control.isEnabled else { return .arrow }
            return control is TextInputClient ? .text : .pointingHand
        }
        scene.onCursorChange = { [weak self] cursor in
            _ = self?.document?.binding.cursor!(cursor.rawValue)
        }
        scene.transition(to: .active)
        scene.windows[0].requestFullScreen = { [weak self] active in
            _ = self?.document?.binding.fullscreen.function?(active)
        }
        scene.windows[0].orderFront()
        scene.windows[0].makeKey()
        scene.setFrameRequestHandler { [weak self] in _ = self?.driver?.invalidate!() }
    }

    package func run() {
        guard let driver, task == nil else { return }
        task = Task {
            do {
                _ = try await JSPromise(unsafelyWrapping: driver.nextTurn!().object!).value()
            } catch {
                if !Task.isCancelled { _ = driver.failed!("Browser startup interrupted") }
                return
            }
            guard !Task.isCancelled else { return }
            ready = true
            _ = driver.ready!()
        }
    }

    package var started: Bool { task != nil && scene != nil }

    package func publish() {
        if let scene { document?.publish(scene) }
    }

    package func receiveEvent() {
        if let scene { document?.receive(in: scene) }
    }

    package func tearDownScenes() {
        task?.cancel()
        task = nil
        ready = false
        driver = nil
        scene?.onCursorChange = nil
        scene?.defaultControlCursor = nil
        scene?.windows.first?.requestFullScreen = nil
        scene?.windows.first?.confirmFullScreen(false)
        WebResources.lookup = nil
        document = nil
        do { try scene?.disconnect() } catch { print("Web scene disconnect failed", error) }
        scene?.uiContext.services.pasteboard.shutdown()
        scene?.uiContext.imageRequests.shutdown()
        scene = nil
    }
}
