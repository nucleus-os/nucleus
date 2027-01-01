import BitmeadowGraphics
internal import BitmeadowSynchronization
import Layers
@testable import BitmeadowUI
import TextBackend
import UITestSupport
import Testing

/// Counts registrations so a test can prove that an unchanged drawing does not
/// re-register. The in-memory context registrar hands out handles without
/// counting, and nothing else in the tree would notice a regression to
/// per-publish re-registration.
final class CountingPaintContentRegistrar: PaintContentRegistrar {
    var registrationCount = 0
    var rejectRegistration: Int?
    var lastPayloadByteCount = 0
    var lastAnchor: PaintAnchor?
    private var next: UInt64 = 1

    func register(
        resourceHostHandle: UInt64,
        width: Float,
        height: Float,
        commands: [BitmeadowGraphics.PaintCommand],
        payload: [UInt8],
        anchor: PaintAnchor?,
        resources: [any AnyObject & Sendable]
    ) throws(PaintContentRegistrationError) -> UInt64 {
        registrationCount += 1
        if registrationCount == rejectRegistration { throw .outOfMemory }
        lastPayloadByteCount = payload.count
        lastAnchor = anchor
        defer { next += 1 }
        return next
    }
}

@MainActor
private final class PayloadPaintView: View {
    var color = Palette.standard(for: .light).primary {
        didSet { setNeedsDisplay() }
    }

    override func draw(in context: GraphicsContext) {
        context.fillColor = color
        var path = Path()
        path.move(to: Point(x: 0, y: 0))
        path.addLine(to: Point(x: bounds.size.width, y: 0))
        path.addLine(
            to: Point(
                x: bounds.size.width,
                y: bounds.size.height))
        path.close()
        context.fill(path)
    }
}

@MainActor
@Suite(.uiContext) struct PaintRegistrationTests {
    init() {
        installTestTextBackend()
    }

    @Test func shaderValuesAreLocalUntilPublication() throws {
        let bounds = Rect(x: 4, y: 6, width: 18, height: 22)
        let program =
            "uniform float4 box; uniform float t; half4 main(float2 p) { return half4(t); }"
        func draw(_ value: Float) -> PaintRecording {
            let graphics = GraphicsContext(textSystem: testTextSystem())
            let shader = Shader(sksl: program, arguments: [.boundingRect, .float(value)])
            graphics.fill(bounds, with: .shader(shader, bounds: bounds))
            return graphics.recording
        }
        let paint = draw(1)
        #expect(paint == draw(1))
        #expect(paint != draw(0))
        #expect(draw(.infinity).isEmptyDrawing)
        #expect(!paint.supportsLocalizedDamage)
        let command = try #require(paint.commands.first)
        let slice = try #require(
            PaintPayload.decode(
                paint.payload, offset: command.payloadOffset, length: command.payloadLength))
        #expect(Array(slice.scalars) == [4, 6, 18, 22, 1])
        let host = makeCountingContext()
        _ = try PaintRegistration.register(
            paint, width: 22, height: 28, in: host.context, textSystem: testTextSystem())
        #expect(host.registrar.registrationCount == 1)
    }

    /// Install a host whose paint registrar counts, keeping every other slot
    /// stubbed.
    private func makeCountingContext() -> (
        registrar: CountingPaintContentRegistrar,
        context: Context
    ) {
        let registrar = CountingPaintContentRegistrar()
        let stub = LayerRuntimeHost.inMemory()
        let runtimeHost = LayerRuntimeHost(
            operations: Host(
                imageRegistrar: stub.operations.imageRegistrar,
                paintContentRegistrar: registrar,
                runtimeEffectRegistrar: stub.operations.runtimeEffectRegistrar,
                clientSurfaceBinder: stub.operations.clientSurfaceBinder,
                contextIDAllocator: stub.operations.contextIDAllocator,
                implicitActionRegistrar: stub.operations.implicitActionRegistrar),
            lifecycle: stub.lifecycle)
        return (
            registrar,
            Application.makeInMemoryVisualContext(
                runtimeHost: runtimeHost)
        )
    }

    private func makeStyledView() -> View {
        let view = View()
        view.frame = Rect(x: 0, y: 0, width: 40, height: 20)
        view.backgroundColor = Color(0.1, 0.2, 0.3, 1)
        view.border = Border(width: 2, color: Color(1, 1, 1, 1))
        return view
    }

    // MARK: - The seam, without a view tree

    /// `PaintRegistration` is the unit React Native's mount path consumes, and
    /// RN has no publisher. Registering must therefore work with no tree walk,
    /// no backing layer, and no publisher involved at all.
    @Test func registrationNeedsNoViewTree() throws {
        let (registrar, context) = makeCountingContext()

        let graphics = GraphicsContext(textSystem: testTextSystem())
        graphics.fillColor = Color(1, 0, 0, 1)
        graphics.fill(Rect(x: 0, y: 0, width: 10, height: 10))

        let registered = try PaintRegistration.register(
            graphics.recording,
            width: 10,
            height: 10,
            in: context,
            textSystem: testTextSystem())
        #expect(registrar.registrationCount == 1)
        #expect(registered.update.content != nil, "the update binds content")
    }

    /// An empty recording clears content rather than registering an empty list
    /// or leaving the previous frame bound.
    @Test func anEmptyRecordingProducesTheClearContentUpdate() throws {
        let (registrar, context) = makeCountingContext()
        let registered = try PaintRegistration.register(
            PaintRecording(),
            width: 10,
            height: 10,
            in: context,
            textSystem: testTextSystem())

        #expect(registrar.registrationCount == 0, "nothing is registered")
        #expect(registered.update.content == LayerContent.none, "content is cleared")
    }

    /// Path geometry rides the payload blob, so a drawing containing a path
    /// must hand the registrar a non-empty payload. Without this the offsets on
    /// each command would point into nothing.
    @Test func pathGeometryReachesTheRegistrarAsPayload() throws {
        let (registrar, context) = makeCountingContext()

        let graphics = GraphicsContext(textSystem: testTextSystem())
        var path = Path()
        path.move(to: Point(x: 0, y: 0))
        path.addLine(to: Point(x: 10, y: 10))
        graphics.stroke(path)

        _ = try PaintRegistration.register(
            graphics.recording,
            width: 10,
            height: 10,
            in: context,
            textSystem: testTextSystem())
        #expect(registrar.lastPayloadByteCount > 0, "payload reached the registrar")
    }

    // MARK: - The re-registration gate

    /// Publishing an unchanged view must not re-register its paint content.
    /// This is the regression the plan flagged as untested: recording-time
    /// handle minting would make every text-bearing recording unequal to the
    /// previous one and re-register on every publish.
    @Test func republishingAnUnchangedViewDoesNotReRegister() throws {
        let (registrar, context) = makeCountingContext()
        let window = Window(title: "Gate")
        let root = makeStyledView()
        window.setContentView(root)
        window.orderFront()

        let publisher = WindowLayerPublisher(context: context)
        _ = try publisher.publish(windows: [window])
        let afterFirst = registrar.registrationCount
        #expect(afterFirst >= 1, "the first publish registers")

        _ = try publisher.publish(windows: [window])
        #expect(registrar.registrationCount == afterFirst, "an unchanged view re-registers nothing")
    }

    @Test func changingOnlyTheCornerMaskReusesTheBackground() throws {
        let (registrar, context) = makeCountingContext()
        let view = View()
        view.frame = Rect(x: 0, y: 0, width: 40, height: 20)
        view.backgroundColor = Color(1, 0, 0, 1)
        let publisher = ViewLayerPublisher(context: context)
        _ = try publisher.publish(roots: [view])
        #expect(registrar.registrationCount == 1)
        view.cornerRadius = CornerRadius(topLeft: 8, topRight: 0, bottomRight: 8, bottomLeft: 0)
        _ = try publisher.publish(roots: [view])
        #expect(publisher.lastMetrics.propertyUpdates == 1)
        #expect(registrar.registrationCount == 1)
        try publisher.invalidate()
    }

    @Test func changingTheDrawingReRegisters() throws {
        let (registrar, context) = makeCountingContext()
        let window = Window(title: "Gate")
        let root = makeStyledView()
        window.setContentView(root)
        window.orderFront()

        let publisher = WindowLayerPublisher(context: context)
        _ = try publisher.publish(windows: [window])
        let afterFirst = registrar.registrationCount

        root.backgroundColor = Color(0.9, 0.1, 0.1, 1)
        _ = try publisher.publish(windows: [window])
        #expect(registrar.registrationCount > afterFirst, "a changed drawing re-registers")
    }

    /// Text is the case that would silently regress: a recording references
    /// layouts by index, so two recordings of the same text compare equal. If
    /// handles were minted while drawing, they would differ every time.
    @Test func republishingUnchangedTextDoesNotReRegister() throws {
        let (registrar, context) = makeCountingContext()
        let window = Window(title: "Text gate")
        let label = Label("Bitmeadow")
        label.frame = Rect(x: 0, y: 0, width: 120, height: 20)
        window.setContentView(label)
        window.orderFront()

        let publisher = WindowLayerPublisher(context: context)
        _ = try publisher.publish(windows: [window])
        let afterFirst = registrar.registrationCount
        #expect(afterFirst >= 1)

        label.setNeedsDisplay()
        _ = try publisher.publish(windows: [window])
        #expect(
            registrar.registrationCount == afterFirst,
            "redrawing the same text must not re-register")
    }

    @Test func layerAndQueuedMutationShareOneHostClaim() throws {
        final class Claims: PaintContentLifecycle {
            let balance = Lock(0)
            func retain(resourceHostHandle: UInt64, handle: UInt64) {
                balance.withLock { $0 += 1 }
            }
            func release(resourceHostHandle: UInt64, handle: UInt64) {
                balance.withLock { $0 -= 1 }
            }
        }
        let claims = Claims()
        let host = LayerRuntimeHost.inMemory().lifecycle
        let lifetime = LayerResourceLifetime(
            lifecycle: LifecycleHost(
                imageLifecycle: host.imageLifecycle, paintContentLifecycle: claims,
                runtimeEffectLifecycle: host.runtimeEffectLifecycle,
                snapshotLifecycle: host.snapshotLifecycle,
                clientSurfaceLifecycle: host.clientSurfaceLifecycle,
                contextIDAllocator: host.contextIDAllocator))
        func exercise() throws {
            let sink = InMemoryCommitSink()
            let context = try Context(contextID: 1, commitSink: sink)
            let layer = context.makeLayer()
            func enqueue() {
                let paint = PaintContent(
                    handle: 1, resourceHostHandle: 1, resourceLifetime: lifetime)
                layer.applyContent(.paint(paint))
                let update = LayerPropertyUpdate(content: .paint(paint))
                LayerTransaction.appendAmbient(.properties(layer: layer.id, update), in: context)
                #expect(claims.balance.withLock { $0 } == 1)
            }
            enqueue()
            layer.applyContent(.none)
            #expect(claims.balance.withLock { $0 } == 1)
            try LayerTransaction.flushImplicit(in: context)
            withExtendedLifetime(sink) {
                #expect(claims.balance.withLock { $0 } == 1)
            }
        }
        try exercise()
        #expect(claims.balance.withLock { $0 } == 0)
    }

    @Test func aLabelSharesItsAppearanceButEachPublisherOwnsItsBinding() throws {
        let (first, firstContext) = makeCountingContext()
        let (second, secondContext) = makeCountingContext()
        let a = ViewLayerPublisher(context: firstContext)
        let b = ViewLayerPublisher(context: secondContext)
        let label = Label("A shared drawing")
        label.frame = Rect(width: 180, height: 22)
        _ = try a.publish(roots: [label])
        let initial = label.cachedAppearance
        #expect(initial.recording.anchorsText)
        #expect(a.visualLayers[label.id]?.paint?.key === initial)
        _ = try b.publish(roots: [label])
        #expect(b.visualLayers[label.id]?.paint?.key === initial)
        #expect(first.registrationCount == 1 && second.registrationCount == 1)
        label.alignment = .center
        _ = try a.publish(roots: [label])
        #expect(label.cachedAppearance !== initial)
        #expect(a.visualLayers[label.id]?.paint?.key === label.cachedAppearance)
        #expect(b.visualLayers[label.id]?.paint?.key === initial)
        #expect(first.registrationCount == 2 && second.registrationCount == 1)
        try a.invalidate()
        try b.invalidate()
    }

    @Test func editedLabelsReuseAcceptedPaintWithinThePublisher() throws {
        let (registrar, context) = makeCountingContext()
        let publisher = ViewLayerPublisher(context: context)
        publisher.recentLabels = .init(capacity: 2)
        let label = Label("100")
        label.frame = Rect(x: 0, y: 0, width: 100, height: 20)
        _ = try publisher.publish(roots: [label])
        let first = registrar.registrationCount
        label.text = "101"
        _ = try publisher.publish(roots: [label])
        label.text = "100"
        _ = try publisher.publish(roots: [label])
        #expect(registrar.registrationCount == first + 1)
        #expect(publisher.lastMetrics.contentCacheHits == 1)
        #expect(publisher.lastMetrics.recordingsHashed == 0)
        let recording = label.cachedRecording
        #expect(recording.retainedDigest == recording.paintDigest())
        var changed = recording
        changed.commands[0].x = -Float.zero
        #expect(changed == recording)
        #expect(changed.paintDigest() == recording.retainedDigest)
        changed = recording
        changed.commands[0].alpha = 0.5
        #expect(changed.retainedDigest == nil)
        changed = recording
        changed.textLayouts.removeAll()
        #expect(changed.retainedDigest == nil)
        changed = recording
        changed.shaderSources.append("effect")
        #expect(changed.retainedDigest == nil)
        changed = recording
        changed.payload.append(1)
        #expect(changed.retainedDigest == nil)
        label.textColor = Color(1, 0, 0, 1)
        _ = try publisher.publish(roots: [label])
        #expect(publisher.lastMetrics.registrationsCreated == 1)
        label.frame.width = 91
        _ = try publisher.publish(roots: [label])
        #expect(publisher.lastMetrics.registrationsCreated == 0)
        for i in 1...12 {
            label.text = "\(i)"
            _ = try publisher.publish(roots: [label])
            #expect(publisher.retainedPaintRegistrationCount <= 3)
        }
        try publisher.invalidate()
        #expect(publisher.retainedPaintRegistrationCount == 0)
    }

    @Test func truncatedLabelsShareOnlyTheirVisibleInk() throws {
        let (_, context) = makeCountingContext()
        let publisher = ViewLayerPublisher(context: context)
        let root = View()
        let first = Label("The same prefix and then apples")
        let second = Label("The same prefix and then oranges")
        for label in [first, second] {
            label.frame = Rect(width: 55, height: 20)
            label.lineBreakMode = .byTruncatingTail
            root.addSubview(label)
        }
        _ = try publisher.publish(roots: [root])
        #expect(publisher.lastMetrics.registrationsCreated == 1)
        #expect(first.cachedRecording.textLayouts.first?.text == first.text)
        #expect(second.cachedRecording.textLayouts.first?.text == second.text)
        let canvas = GraphicsContext(textSystem: first.uiContext.services.textSystem)
        let layout = try #require(first.cachedRecording.textLayouts.first)
        var slot: GraphicsContext.Visual<GraphicsContext.GlyphInputs>?
        canvas.drawPlain(
            layout, in: Rect(origin: .zero, size: layout.usedRect.size),
            color: first.textColor, retaining: &slot)
        #expect(canvas.recording.commands == first.cachedRecording.commands)
        #expect(canvas.recording.textLayouts == first.cachedRecording.textLayouts)
        second.textColor = Color(1, 0, 0, 1)
        _ = try publisher.publish(roots: [root])
        #expect(publisher.lastMetrics.registrationsCreated == 1)
        second.textColor = first.textColor
        for label in [first, second] { label.frame.width = 500 }
        _ = try publisher.publish(roots: [root])
        #expect(publisher.lastMetrics.registrationsCreated == 2)
        #expect(publisher.lastMetrics.placementsAuthored == 2)
        #expect(publisher.lastMetrics.paintReplacements == 2)
        try publisher.invalidate()
    }

    @Test func shortLabelsShareInkAcrossDifferentCellSizes() throws {
        let (registrar, context) = makeCountingContext()
        let publisher = ViewLayerPublisher(context: context)
        let root = View()
        let first = Label("office")
        let second = Label(first.text)
        for label in [first, second] {
            label.frame = Rect(width: 100, height: 9)
            root.addSubview(label)
        }
        _ = try publisher.publish(roots: [root])
        let baseline = registrar.registrationCount
        #expect(publisher.retainedPaintRegistrationCount == 1)
        for step in 1...64 {
            second.frame = Rect(x: 0.25, y: 30, width: 100 + Double(step), height: 28)
            #expect(!second.needsDisplay)
            _ = try publisher.publish(roots: [root])
            #expect(publisher.lastMetrics.paintBytes == 0)
            #expect(publisher.retainedPaintRegistrationCount == 1)
        }
        // A cell narrower than the line only cuts the same ink.
        second.frame.width = 5
        #expect(!second.needsDisplay)
        _ = try publisher.publish(roots: [root])
        #expect(publisher.lastMetrics.paintBytes == 0)
        #expect(publisher.retainedPaintRegistrationCount == 1)
        #expect(registrar.registrationCount == baseline)
        // A line truncated to that cell is another drawing.
        second.lineBreakMode = .byTruncatingTail
        _ = try publisher.publish(roots: [root])
        #expect(publisher.retainedPaintRegistrationCount == 2)
        try publisher.invalidate()
        #expect(publisher.retainedPaintRegistrationCount == 0)
    }

    /// A centered line registers its ink once, with the anchor that places
    /// it. A cell of any width that holds it only moves it.
    @Test func anAlignedLabelRegistersItsAnchorAndOnlyMovesWithItsCell() throws {
        let (registrar, context) = makeCountingContext()
        let publisher = ViewLayerPublisher(context: context)
        let root = View()
        let label = Label("office")
        label.alignment = .center
        label.frame = Rect(width: 100, height: 20)
        root.addSubview(label)
        _ = try publisher.publish(roots: [root])
        let anchor = try #require(registrar.lastAnchor)
        #expect(anchor.unit == 0.5 && anchor.offset < 0)
        let baseline = registrar.registrationCount
        for width in [240.5, 12, 100, 61.25] {
            label.frame = Rect(x: 3, y: 4, width: width, height: 20)
            #expect(!label.needsDisplay)
            _ = try publisher.publish(roots: [root])
            #expect(publisher.lastMetrics.paintBytes == 0)
            #expect(publisher.lastMetrics.placementsAuthored == 1)
        }
        #expect(registrar.registrationCount == baseline)
        // Another alignment is another anchor for the same ink.
        label.alignment = .trailing
        _ = try publisher.publish(roots: [root])
        #expect(registrar.registrationCount == baseline + 1)
        #expect(registrar.lastAnchor?.unit == 1)
        try publisher.invalidate()
    }

    @Test func onlyAcceptedLabelEditsEnterTheCurrentFontHistory() throws {
        let (registrar, context) = makeCountingContext()
        let publisher = ViewLayerPublisher(context: context)
        let label = Label("100")
        label.frame = Rect(width: 100, height: 20)
        _ = try publisher.publish(roots: [label])
        registrar.rejectRegistration = registrar.registrationCount + 1
        label.text = "101"
        #expect(throws: UIError.self) { _ = try publisher.publish(roots: [label]) }
        #expect(publisher.retainedPaintRegistrationCount == 1)
        _ = try publisher.publish(roots: [label])
        #expect(publisher.lastMetrics.registrationsCreated == 1)
        #expect(publisher.retainedPaintRegistrationCount == 2)
        try #require(SkiaTextLayoutBackend.install(in: testTextSystem()))
        label.text = "100"
        _ = try publisher.publish(roots: [label])
        #expect(publisher.lastMetrics.registrationsCreated == 1)
        #expect(publisher.retainedPaintRegistrationCount == 1)
        try publisher.invalidate()
    }

    @Test func equalPaintAcrossViewsSharesOneBoundedRegistration() throws {
        let (registrar, context) = makeCountingContext()
        let root = View()
        let first = makeStyledView()
        let second = makeStyledView()
        root.addSubview(first)
        root.addSubview(second)
        let publisher = ViewLayerPublisher(context: context)

        _ = try publisher.publish(roots: [root])

        #expect(registrar.registrationCount == 1)
        #expect(publisher.lastMetrics.contentRegistrations == 1)
        #expect(publisher.lastMetrics.contentCacheHits == 1)
        #expect(publisher.retainedPaintRegistrationCount == 1)

        first.removeFromSuperview()
        _ = try publisher.publish(roots: [root])
        #expect(
            publisher.retainedPaintRegistrationCount == 1,
            "one accepted user keeps the shared registration alive")

        second.removeFromSuperview()
        _ = try publisher.publish(roots: [root])
        #expect(publisher.retainedPaintRegistrationCount == 0)
    }

    @Test func sharedPaintSwapsReconcileOnceOnlyAfterAcceptance() throws {
        let (registrar, context) = makeCountingContext()
        let publisher = ViewLayerPublisher(context: context)
        let root = View()
        let labels = [Label("A"), Label("A"), Label("B")]
        for label in labels {
            label.frame = Rect(width: 100, height: 20)
            root.addSubview(label)
        }
        _ = try publisher.publish(roots: [root])
        #expect(publisher.lastMetrics.paintCacheKeysReconciled == 2)
        labels[0].text = "B"
        labels[1].text = "B"
        labels[2].text = "C"
        registrar.rejectRegistration = registrar.registrationCount + 1
        #expect(throws: UIError.self) { _ = try publisher.publish(roots: [root]) }
        #expect(publisher.retainedPaintRegistrationCount == 2)
        labels[2].text = "A"
        _ = try publisher.publish(roots: [root])
        #expect(publisher.lastMetrics.contentCacheHits == 3)
        #expect(publisher.lastMetrics.paintCacheKeysReconciled == 2)
        root.removeSubviews(labels)
        _ = try publisher.publish(roots: [root])
        #expect(publisher.retainedPaintRegistrationCount == 0)
    }

    @Test func failedPaintPreparationLeavesAcceptedContentAndRetriesNewerWork() throws {
        let (registrar, context) = makeCountingContext()
        try Application.withContext(context) {
            let publisher = ViewLayerPublisher(context: context)
            let root = makeStyledView()
            _ = try publisher.publish(roots: [root])
            let layer = try #require(publisher.visualLayer(for: root))
            let count = context.layers.count
            let child = makeStyledView()
            child.frame.width = 18
            root.addSubview(child)
            root.frame.width = 56
            let motion = child.animate(.opacity, from: 1, to: 0.25)
            registrar.rejectRegistration = registrar.registrationCount + 2
            #expect(throws: UIError.self) { _ = try publisher.publish(roots: [root]) }
            #expect(context.layers.count == count)
            #expect(layer.frame.width == 40)
            #expect(publisher.visualLayer(for: child) == nil)
            #expect(publisher.retainedPaintRegistrationCount == 1)
            #expect(motion.outcome == .failed)
            root.frame.width = 60
            child.frame.width = 24
            _ = try publisher.publish(roots: [root])
            #expect(publisher.lastMetrics.animationRequests == 0)
            #expect(publisher.lastMetrics.contentRegistrations == 2)
            #expect(layer.frame.width == 60)
            #expect(publisher.visualLayer(for: child)?.frame.width == 24)
            #expect(publisher.retainedPaintRegistrationCount == 2)
            _ = try publisher.publish(roots: [root])
            #expect(publisher.lastMetrics.commits == 0)
            try publisher.invalidate()
            #expect(publisher.retainedPaintRegistrationCount == 0)
            #expect(context.layers.isEmpty)
        }
    }

    @Test func oneDirtyLeafHashesAndStagesOnlyItsPath() throws {
        let (registrar, context) = makeCountingContext()
        let root = View()
        var target: PayloadPaintView?
        for index in 0..<1_024 {
            let child: View
            if index == 512 {
                let payloadView = PayloadPaintView()
                payloadView.frame = Rect(
                    x: 0, y: 0, width: 40, height: 20)
                target = payloadView
                child = payloadView
            } else {
                child = makeStyledView()
            }
            root.addSubview(child)
        }
        let publisher = ViewLayerPublisher(context: context)
        _ = try publisher.publish(roots: [root])

        target?.color = Palette.standard(for: .light).error
        _ = try publisher.publish(roots: [root])

        #expect(publisher.lastMetrics.nodesVisited == 2)
        #expect(publisher.lastMetrics.snapshotsAuthored == 0)
        #expect(publisher.lastMetrics.paintReplacements == 1)
        #expect(publisher.lastMetrics.recordingsHashed == 1)
        #expect(publisher.lastMetrics.paintPayloadBytesHashed > 0)
        #expect(
            publisher.lastMetrics.paintPayloadBytesHashed
                == UInt64(registrar.lastPayloadByteCount))
        #expect(publisher.lastMetrics.paintCacheKeysReconciled == 2)
        #expect(publisher.lastMetrics.registrationsCreated == 1)
        #expect(publisher.lastMetrics.cacheUpserts == 2)
        #expect(publisher.lastMetrics.cacheRemovals == 0)
    }
}
