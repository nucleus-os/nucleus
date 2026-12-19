import FramePlanning
import NucleusGraphics
import NucleusPresentation
import RenderModel
import NucleusRendering
import NucleusSynchronization
import NucleusTextMetrics
import NucleusWindowing

// A single transient slot. A replacement can invalidate the result while
// an earlier submission still owns the sampled pixels.
private struct RecordingTarget: Sendable {
    var submitted: UInt64 = 0
    var pending: (surface: UInt64, until: ClientResourceRetirement)?
    var releases: [UInt64] = []
    var generation = 1
    var discarded = 0
    var submittingGeneration = 0

    mutating func draw(_ frame: FramePlan, acquired: Bool) -> OutputRenderOutcome {
        guard pending == nil else { return .blocked }
        guard acquired else { return .failed(.acquisition) }
        let sampled = frame.resourceSummary.clientSurfaceIDs
        precondition(sampled.count == 1)
        submitted += 1
        submittingGeneration = generation
        pending = (sampled[0], .atMutation(lastSubmittedSerial: submitted))
        return .submitted
    }

    mutating func complete(_ serial: UInt64) {
        guard let pending, pending.until.isComplete(completedSubmissionSerial: serial) else {
            return
        }
        if generation != submittingGeneration { discarded += 1 }
        releases.append(pending.surface)
        self.pending = nil
    }
}

private let target = Lock(RecordingTarget())

func checkStorage() {
    let pixels = RawPixelBuffer(
        width: 1, height: 2, rowStride: 8, order: .bgra,
        pixels: [50, 100, 200, 255, 0, 0, 0, 0, 20, 40, 60, 0])
    var converted = [UInt8](repeating: 0xAA, count: 8)
    var destination = converted.mutableSpan
    let written = pixels.writePremultipliedRGBA(into: &destination)
    precondition(written && converted == [200, 100, 50, 255, 0, 0, 0, 0])
    let layout = PixelStorageLayout(
        width: 1, height: 2, stride: 8, order: .bgra, offset: 4, alignment: 4, capacity: 16)
    precondition(layout?.bytes == 4..<16)
    for (width, height, stride, offset, alignment, capacity) in [
        (1, 2, 8, 4, 4, 15), (1, 2, 8, 2, 4, 16), (1, 2, 7, 4, 4, 16),
        (1, 2, 8, 4, 0, 16), (2, 2, 4, 0, 4, 16), (1, 1, 4, -4, 4, 16),
        (Int.max, 1, Int.max, 0, 1, Int.max), (1, Int.max, 4, 0, 4, Int.max),
        (1, 1, 4, Int.max, 1, Int.max),
    ] {
        precondition(
            PixelStorageLayout(
                width: width, height: height, stride: stride, order: .bgra, offset: offset,
                alignment: alignment, capacity: capacity) == nil)
    }
    print("validated BGRA storage and lease range")
}

func recordedPaint() -> (PaintContentStore.Content, TextLayoutLine, [UInt64: [Double]]) {
    let content = PaintContentStore.Content(
        commands: [
            PaintCommand(kind: .image, blend: .src, w: 8, h: 6, imageHandle: 9),
            PaintCommand(kind: .image, blend: .dstIn, w: 8, h: 6, imageHandle: 9, tintsImage: true),
            PaintCommand(
                kind: .rect, blend: .multiply, w: 5, h: 5,
                color: Color(1.2, 0, 0, 1, in: .extendedSRGB)),
            PaintCommand(kind: .textLayout, x: 1, y: 1, w: 6, h: 5, textLayoutHandle: 9),
        ], width: 8, height: 6)
    // Recorded shaping for two glyphs with unequal advances. Rendering
    // consumes the text layout in its own namespace even when IDs coincide.
    let line = TextLayoutLine(
        text: "Wi", frame: .init(x: 0, y: 0, width: 6, height: 5), baselineOffsetFromTop: 4)
    let origins: [UInt64: [Double]] = [9: [0, 4.5]]
    return (content, line, origins)
}

func checkPaint(_ request: FramePaintRequest) {
    let (content, line, origins) = recordedPaint()
    let paint = request.production(content: content, scale: 2)
    precondition(paint.layerID == 2 && paint.revision == 7)
    precondition(paint.width == 16 && paint.height == 12 && paint.content.needsExtendedRange)
    precondition(paint.content.imageDependencies == [9])
    let draws = paint.content.commands
    precondition(draws.compactMap(\.sample) == [.image(9), .coverage(9), .text(9)])
    precondition(draws.map(\.blend) == [.src, .dstIn, .multiply, .srcOver])

    var positions: [Int] = []
    for draw in draws {
        guard case .text(let id) = draw.sample, let offsets = origins[id] else { continue }
        for offset in offsets {
            positions.append(
                Int((Double(draw.x) + offset) * Double(paint.width) / Double(content.width)))
            positions.append(
                Int(
                    (Double(draw.y) + line.baselineY) * Double(paint.height)
                        / Double(content.height)))
        }
    }
    precondition(positions == [2, 10, 11, 10])
    print(
        "paint", paint.width, paint.height, "blend", draws.map { $0.blend.rawValue }, "glyphs",
        positions)
}

func scene() -> LayerTree {
    var tree = LayerTree()
    var transaction = Transaction(contextId: compositorContextId)
    let content: [InitialContent] = [
        .external(ClientSurfaceID(raw: 7)), .paint(PaintContentHandle(raw: 7)),
        .external(ClientSurfaceID(raw: 7)), .external(ClientSurfaceID(raw: 8)),
    ]
    for (index, visual) in content.enumerated() {
        let id = UInt64(index + 1)
        transaction.created.append(
            LayerCreated(
                nodeId: id, kind: .container, position: Point2D(x: Float(index * 10), y: 0),
                anchorPoint: Point2D(x: 0, y: 0), transform: .translate(1, 2, 0),
                bounds: Bounds(w: 8, h: 6), initialContent: visual))
        transaction.inserted.append(LayerInserted(nodeId: id, parentId: 0, index: .max))
    }
    guard case .success = TransactionApplier.apply(transaction, to: &tree) else {
        preconditionFailure("failed scene transaction")
    }
    return tree
}

func prepare(_ scene: CompiledScene) -> FramePlan {
    let target = RenderTargetAssembly.make(
        OutputTargetMetadata(
            outputId: 1, logicalRect: GlobalLogicalRect(x: 0, y: 0, width: 25, height: 10),
            pixelSize: OutputPixelSize(width: 50, height: 20), fractionalScale: 2))
    return scene.buildFramePlan(target: target, frame: FrameInfo(outputId: 1))
}

#if arch(wasm32)
@_expose(wasm, "submitFrame")
@c(submitFrame)
#endif
public func submitFrame() -> Int32 {
    checkStorage()
    precondition(OutputColorState(facts: .unreported, profile: nil).encoding == .sRGB)
    precondition(ParametricCurve.sRGB.decode(0.5) > 0.21 && ParametricCurve.sRGB.decode(0.5) < 0.22)
    let animation = Animation.basic(
        BasicAnimation(
            keyPath: .opacity, fromValue: 0, toValue: 1, duration: 1, timingFunction: .linear))
    precondition(animation.evaluate(at: 0.5).value == .scalar(0.5))
    var tree = scene()
    var publication = RenderPublication()
    let compiler = CompiledScene()
    let paints = PaintContentStore()
    let cold = compiler.update(publication.publish(&tree, revision: 0), paints: paints)
    precondition(cold == 4)
    let first = prepare(compiler)
    let views = first.contributions
    precondition(views.map(\.layerID) == [1, 3])
    precondition(views.map { $0.visible.bounds?.width } == [16, 8])
    let resources = first.resourceSummary
    precondition(resources.clientSurfaceIDs == [7])
    precondition(resources.textureReferences.map(\.role) == [.content, .paint])
    precondition(resources.paintRequests.map(\.layerID) == [2])
    checkPaint(resources.paintRequests[0])
    let order = first.ops.compactMap { op -> UInt64? in
        if case .textureQuad(let draw) = op { return draw.layerId }
        return nil
    }
    precondition(order == [1, 2, 3])
    let previous = first.layerSnapshots
    // Keep the first frame alive while two publications pass its reader.
    for i in 1...2 {
        var tx = Transaction(contextId: compositorContextId)
        var change = LayerPropertyUpdate(nodeId: 2)
        change.opacity = Float(i) / 4
        tx.propertyUpdates = [change]
        guard case .success = TransactionApplier.apply(tx, to: &tree) else {
            preconditionFailure("edit")
        }
        let revision = publication.publish(&tree, revision: UInt64(i))
        if i == 2 { compiler.update(revision, paints: paints) }
    }
    let repeated = prepare(compiler)
    guard case .textureQuad(let before) = first.ops[1],
        case .textureQuad(let after) = repeated.ops[1]
    else { preconditionFailure("missing paint") }
    precondition(before.alpha == 1 && after.alpha == 0.5)
    precondition(first.contributions == repeated.contributions)
    let damage = repeated.prepareDamage(previous: previous, preservesContents: false)
    precondition(damage.full && damage.bounds == OutputPixelRect(x: 0, y: 0, width: 50, height: 20))
    print("draw order", order, "sample", resources.clientSurfaceIDs, "redraw", damage.full)
    return target.withLock { slot in
        precondition(slot.draw(first, acquired: false) == .failed(.acquisition))
        precondition(slot.submitted == 0 && slot.pending == nil)
        precondition(slot.draw(first, acquired: true) == .submitted)
        precondition(slot.draw(repeated, acquired: true) == .blocked)
        slot.generation += 1
        precondition(slot.draw(repeated, acquired: false) == .blocked)
        slot.complete(0)
        precondition(slot.releases.isEmpty)
        return Int32(slot.submitted)
    }
}

#if arch(wasm32)
@_expose(wasm, "completeFrame")
@c(completeFrame)
#endif
public func completeFrame(_ serial: Int32) {
    target.withLock { slot in
        precondition(serial == slot.submitted && slot.pending != nil)
        slot.complete(UInt64(serial))
        slot.complete(UInt64(serial))
        precondition(slot.releases == [7] && slot.discarded == 1)
        print(
            "retired discarded submission", serial, "released", slot.releases,
            "display time unavailable")
    }
}

#if !arch(wasm32)
@main
enum NativeFrame {
    static func main() { completeFrame(submitFrame()) }
}
#endif
