#if !targetEnvironment(simulator)
import CompositionMetal
import FrameExecution
import FramePlanning
import Metal
import QuartzCore
import RendererMetal
import RenderModel
import SkiaGraphiteBridge
import UIKit

/// A single real Graphite painting consumed by the production Metal 4
/// composer. Keep both owners alive through GPU completion and presentation.
@MainActor
final class DeviceProbe {
    private let gpu: MetalRenderGPU
    private let composer: Composer
    private let layer = CAMetalLayer()
    private var committed = false
    private var presented: Double?
    private var finished = false

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple7),
            device.supportsFamily(.metal4)
        else { throw Failure("Apple7 and Metal 4") }
        guard let queue = CompositionQueue(device: device) else {
            throw Failure("Metal 4 queue and shared event")
        }
        guard let gpu = MetalRenderGPU(device: device) else { throw Failure("Graphite context") }
        self.gpu = gpu
        composer = try Composer(queue: queue)
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
    }

    func show(in view: UIView, report: @escaping @MainActor (String) -> Void) throws {
        layer.frame = view.bounds
        layer.contentsScale = view.traitCollection.displayScale
        layer.drawableSize = view.bounds.size.applying(
            CGAffineTransform(scaleX: layer.contentsScale, y: layer.contentsScale))
        view.layer.addSublayer(layer)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 32, height: 32, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        guard let image = layer.device?.makeTexture(descriptor: descriptor) else {
            throw Failure("paint texture")
        }
        let recorder = unsafe gpu.graphiteContext.makeRecorder()
        guard unsafe recorder.isValid(),
            let surface = unsafe gpu.makeSurface(for: image, recorder: recorder)
        else {
            throw Failure("Graphite surface")
        }
        var color = nucleus.skia.Color()
        color.g = 0.6
        color.b = 0.8
        color.a = 1
        unsafe surface.getCanvas().clear(color)
        let recording = unsafe recorder.snapRecording()
        guard unsafe recording.isValid(),
            unsafe gpu.submitPainting(recording, as: 1, after: nil).isOk()
        else {
            throw Failure("Graphite submission")
        }
        guard let drawable = layer.nextDrawable() else { throw Failure("drawable acquisition") }
        let area = RegionRect(
            x: 0, y: 0, width: Int32(drawable.texture.width), height: Int32(drawable.texture.height)
        )
        var plan = FramePlan()
        plan.appendTextureQuad(
            TextureQuad(
                role: .content, texture: .init(raw: 1), dst: PlanRect(area), src: nil, alpha: 1))
        let scene = FrameComposition(plan, output: area, repair: nil)
        let graph = FrameGraph(
            .init(.replayed(scene), range: .standard, route: .direct, target: area), of: plan)
        guard graph.violation == nil else { throw Failure("frame graph") }
        var draws = FrameDraws()
        try draws.draw(graph, of: plan, paints: [:], scale: 1, over: (0, 0, 0, 1)) { _ in
            FrameDraws.Shown(width: 32, height: 32)
        }
        drawable.addPresentedHandler { [weak self] shown in
            let time = shown.presentedTime
            Task { @MainActor in
                self?.presented = time
                self?.complete(report)
            }
        }
        let target = Composer.Target.drawable(drawable.texture, residency: layer.residencySet) {
            [weak self] in
            (
                drawable,
                { [weak self] feedback in
                    let success = feedback != nil && feedback?.error == nil
                    Task { @MainActor in
                        self?.committed = success
                        self?.complete(report, failed: !success)
                    }
                }
            )
        }
        try composer.submit(
            draws, as: 1, into: target, waits: gpu.unfinishedPaintings.map { [$0] } ?? []
        ) { _ in image }
        Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            self?.complete(report, failed: true)
        }
    }

    private func complete(_ report: (String) -> Void, failed: Bool = false) {
        guard !finished, failed || (committed && presented != nil) else { return }
        finished = true
        if !committed {
            report("failed Metal commit or timeout")
        } else if let presented, presented > 0 {
            report("passed recorded=2 presentation=\(presented)")
        } else {
            report("failed drawable discarded or timed out")
        }
    }
}
#endif
