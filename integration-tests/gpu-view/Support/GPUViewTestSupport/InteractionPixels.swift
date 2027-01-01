import AppHostBundle
import GPUViewScenes
import Layers
import BitmeadowGPUView
import BitmeadowUI
import RenderHost
import RenderModel
import Testing
import TextBackend

/// Native reference for the threaded browser window. Both hosts drive the
/// same actions and sample the two opaque interiors at scale one.
@MainActor
package enum InteractionPixels {
    package static func compare<R: GPUViewTestRenderer>(
        _ renderer: R, resize: (R, Double, Double) throws -> Void
    ) async throws {
        defer { renderer.shutDown() }
        let store = renderer.store
        let resources = store.resourceHost
        let bundle = BitmeadowAppHostBundle(resourceHost: resources)
        let sink = RenderCommitSink(
            store: store, resourceHost: resources, runtimeHost: bundle.layersHost)
        let context = try Layers.Context(id: .compositor, commitSink: sink)
        let services = UIHostServices(
            textSystem: TextSystem(), pasteboard: UIHostServices.inMemory().pasteboard,
            imageSourceResolver: .directResourcesOnly, externalImages: renderer.images,
            diagnosticSink: { _ in })
        try #require(SkiaTextLayoutBackend.install(in: services.textSystem))
        let ui = UIContext(
            services: services, resourceHostHandle: context.commitSink.resourceHostHandle,
            runtimeHost: context.runtimeHost)
        let window = ui.construct {
            let window = Window(title: "Worker check", frame: Rect(width: 360, height: 160))
            window.setContentView(InteractionPanel())
            return window
        }
        let scene = WindowScene(windows: [window], uiContext: ui, visualContext: context)
        scene.transition(to: .active)
        window.orderFront()
        window.makeKey()
        window.setSurfaceAssociation(
            WindowSurfaceAssociation(
                surfaceID: PresentationSurfaceID(rawValue: 1),
                transform: WindowSurfaceTransform(
                    windowOriginInSurface: .zero, surfaceOriginInOutput: .zero,
                    backingScaleFactor: BackingScaleFactor(Float(1)))))
        let tree = scene.accessibilityTree
        var time: UInt64 = 0
        func tick() throws {
            time += 16_000_000
            _ = try scene.runFrame(FrameTime(targetPresentationNanoseconds: time))
            _ = tree.publish()
        }
        func check(_ panel: InteractionPanel, selected: Bool, text: String = "") async throws {
            var content: FillRenderer.Content?
            panel.gpu.didSubmit = { content = $0 }
            panel.gpu.setNeedsDraw()
            let deadline = ContinuousClock.now + .seconds(5)
            repeat {
                try #require(ContinuousClock.now < deadline, "GPUView did not submit")
                try await Task.sleep(for: .milliseconds(1))
                try tick()
            } while content == nil
            #expect(content == (selected ? .red : .green))
            let nodes = tree.snapshot.nodes
            #expect(nodes[panel.button.accessibilityID]?.label == (selected ? "Clear" : "Select"))
            let left = nodes[panel.button.accessibilityID]?.frameInScene.origin.x
            #expect(left == window.frame.width - 272)
            let label = text.isEmpty ? "Title" : "Title " + text
            #expect(nodes[panel.editor.accessibilityID]?.label == label)
            #expect(panel.editor.stringValue == text)
            let image = try renderer.capture()
            store.markPresented()
            let red: [UInt8] = [0, 0, 255, 255]  // Native readback is BGRA.
            let green: [UInt8] = [0, 255, 0, 255]
            #expect(image.pixel(32, 32) == (selected ? green : red))
            #expect(image.pixel(image.width - 32, 32) == (selected ? red : green))
        }
        try resize(renderer, 360, 160)
        let panel = try #require(window.contentView as? InteractionPanel)
        try await check(panel, selected: false)
        try #require(tree.perform(.init(target: panel.button.accessibilityID, action: .press)))
        try #require(tree.perform(.init(target: panel.editor.accessibilityID, action: .focus)))
        panel.editor.insertText("AΩ")
        try await check(panel, selected: true, text: "AΩ")
        panel.editor.model.setSelection(.init(anchor: 1, head: 2))
        panel.editor.setMarkedText("あ", selectedRange: nil)
        panel.editor.insertText("あ")
        try await services.pasteboard.writeString("π")
        try #require(await panel.editor.paste())
        try resize(renderer, 416, 160)
        window.setFrame(Rect(width: 416, height: 160))
        try await check(panel, selected: true, text: "Aあπ")
        try #require(tree.perform(.init(target: panel.replace.accessibilityID, action: .press)))
        let fresh = try #require(window.contentView as? InteractionPanel)
        try await check(fresh, selected: false)
        #expect(tree.snapshot.nodes[panel.editor.accessibilityID] == nil)
        try scene.disconnect()
    }
}
