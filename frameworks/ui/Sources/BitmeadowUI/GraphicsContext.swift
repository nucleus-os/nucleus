package import Layers
public import BitmeadowGeometry
public import BitmeadowGraphics

/// A solid color, shader or gradient used to fill a shape.
public enum Shading: Sendable, Equatable {
    /// Procedural shading with local bounds for bounding rectangle arguments.
    case shader(Shader, bounds: Rect)
    case color(Color)
    case linearGradient(from: Point, to: Point, stops: [GradientStop])
    case radialGradient(center: Point, radius: Double, stops: [GradientStop])
    case sweepGradient(center: Point, start: Double, end: Double, stops: [GradientStop])
}

public struct GradientStop: Sendable, Equatable {
    public var location: Double
    public var color: Color

    public init(location: Double, color: Color) {
        self.location = location
        self.color = color
    }
}

public enum LineCap: Sendable, Equatable { case butt, round, square }
public enum LineJoin: Sendable, Equatable { case miter, round, bevel }

public enum BlendMode: Sendable, Equatable {
    case srcOver, src, multiply, screen, plus, overlay, dstIn, dstOut
}

/// One view's recorded drawing. Pure data: no handles are minted while
/// recording, so two recordings of the same drawing compare equal and the
/// publisher's diff can suppress a redundant re-registration.
/// One view's recorded drawing.
///
/// The type is public because `GraphicsContext` produces it, but its contents
/// are `package`: reading a recording is an embedder concern. A product view
/// authors through `GraphicsContext` and never inspects what it produced — and
/// a product *test* that reaches for the command list is asserting on the wrong
/// thing, which is how a bug that rendered nothing once passed a green suite.
public struct PaintRecording: Sendable, Equatable {
    /// Only an unstyled label can opt out of stretching. Its ink keeps its
    /// own size, drawn from the recording's origin. Each view places it by
    /// the anchor and clips it.
    struct Anchoring: Sendable, Equatable {
        var anchor: PaintAnchor
        /// The view widths the drawing can hold for. Within them the view
        /// tells whether a width breaks and truncates the text as drawn.
        var widths: Range<Double>
    }
    var anchoring: Anchoring?
    var anchorsText: Bool { anchoring != nil }

    @MainActor var anchoredLayout: TextLayoutStorage? {
        anchorsText ? textLayouts.first?.storage : nil
    }
    /// A retained visual can supply the complete recording to many views.
    /// Any further drawing turns that value into a different cache key.
    fileprivate(set) var retainedDigest: Int?
    package var commands: [PaintCommand] = [] {
        didSet { retainedDigest = nil }
    }
    package var payload: [UInt8] = [] {
        didSet { retainedDigest = nil }
    }
    /// Text layouts referenced by `textLayoutHandle`, which during recording
    /// holds a **one-based index into this array**, not a registry handle.
    /// `PaintRegistration` resolves those indices to real handles. Minting
    /// during recording would make every recording containing text unequal to
    /// the last one and re-register the view on every publish.
    package var textLayouts: [TextLayout] = [] {
        didSet { retainedDigest = nil }
    }

    /// One-based indices in effectHandle until publication.
    package var shaderSources: [String] = [] {
        didSet { retainedDigest = nil }
    }

    package var isEmpty: Bool { commands.isEmpty }

    /// Runtime effects may sample outside the invalidated region, so the
    /// renderer must rebuild the complete backing for those recordings. Bounded
    /// draws may be culled under the damage clip in original state and blend order.
    package var supportsLocalizedDamage: Bool {
        !commands.contains {
            $0.shading == .effect || $0.effectHandle != 0
        }
    }

    package init() {}

    /// A backend or font replacement can change the ink without changing
    /// any metrics. Identical immutable layouts need no deep comparison.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        if let a = lhs.retainedDigest, let b = rhs.retainedDigest, a != b { return false }
        guard lhs.anchoring == rhs.anchoring, lhs.commands == rhs.commands,
            lhs.payload == rhs.payload,
            lhs.shaderSources == rhs.shaderSources, lhs.textLayouts.count == rhs.textLayouts.count
        else { return false }
        for index in lhs.textLayouts.indices {
            if let storage = lhs.textLayouts[index].storage,
                storage === rhs.textLayouts[index].storage
            {
                continue
            }
            let a = lhs.textLayouts[index]
            let b = rhs.textLayouts[index]
            guard a.storage?.generation == b.storage?.generation,
                a.text.utf8.elementsEqual(b.text.utf8), a == b
            else { return false }
        }
        return true
    }

    /// Whether anything was drawn.
    public var isEmptyDrawing: Bool { commands.isEmpty }
}

/// One named fill owned by a control. Keep only its current local shape.
/// Color, position, clipping and compositing come from the current draw.
struct FillVisual {
    enum Shape: Equatable {
        case roundedRect(radius: Double)
        case ellipse
    }

    final class Geometry: Sendable {
        let shape: Shape
        let size: Size
        let payload: [UInt8]

        init(shape: Shape, size: Size, payload: [UInt8]) {
            self.shape = shape
            self.size = size
            self.payload = payload
        }
    }

    struct Material: Equatable {
        let color: Color
        let blend: BlendMode
        let alpha: Double
        let antialias: Bool
    }

    fileprivate(set) var geometry: Geometry?
    fileprivate(set) var material: Material?
    fileprivate(set) var placement: AffineTransform?
    fileprivate(set) var command = PaintCommand(kind: .path)
}

/// The drawing surface handed to `View.draw(in:)`.
///
/// A class, not an `inout` struct: AppKit's `NSGraphicsContext` is a class, and
/// threading `inout` through every drawing helper would tax each signature for
/// nothing. `@MainActor` and non-`Sendable` because it is view-tree state.
///
/// Every operation is non-throwing. Appending geometry has no failure a view
/// could act on; registration and publication can fail, and report it at the
/// host boundary after recording completes.
@MainActor
public final class GraphicsContext {
    private var storedRecording = PaintRecording()
    private let textSystem: TextSystem

    /// The recorded drawing, with any unbalanced `saveGState` closed off.
    ///
    /// A `draw(in:)` override that calls `saveGState()` and returns early leaves
    /// an unmatched save; the rasterizer would then replay a canvas save with no
    /// restore, and a clip set after it would persist for the rest of that
    /// view's recording. Balancing here keeps a client's mistake from changing
    /// how *later* commands render. Prefer `withGraphicsState {}`, which cannot
    /// unbalance in the first place.
    package var recording: PaintRecording {
        guard !stack.isEmpty else { return storedRecording }
        var balanced = storedRecording
        for _ in stack { balanced.commands.append(PaintCommand(kind: .restore)) }
        return balanced
    }

    fileprivate struct State: Equatable {
        var fillColor = Color(1, 1, 1, 1)
        var strokeColor = Color(1, 1, 1, 1)
        var lineWidth: Double = 1
        var lineCap: LineCap = .butt
        var lineJoin: LineJoin = .miter
        var blendMode: BlendMode = .srcOver
        var alpha: Double = 1
        var antialias = true
        /// Whether paths move to the display's whole pixels.
        var snapsToPixels = false
        var interpolation = InterpolationQuality.default
        var transform = AffineTransform.identity
    }

    /// One immutable generation of a named, balanced built-in drawing. The
    /// owning property supplies identity even when adjacent elements disappear.
    /// Keys use the input values themselves so unrelated generations never wrap.
    final class Visual<Key: Equatable> {
        fileprivate let key: Key
        fileprivate let initial: State
        fileprivate let final: State
        fileprivate let drawing: PaintRecording

        fileprivate init(_ key: Key, _ initial: State, _ final: State, _ drawing: PaintRecording) {
            self.key = key
            self.initial = initial
            self.final = final
            var prepared = drawing
            prepared.retainedDigest = drawing.retainedDigest ?? drawing.paintDigest()
            self.drawing = prepared
        }
    }

    /// Only closed framework operations may be retained. User overrides see
    /// the live context and run on every requested display pass.
    func retain<Key>(_ slot: inout Visual<Key>?, _ key: Key, draw: (GraphicsContext) -> Void) {
        let visual: Visual<Key>
        if let current = slot, current.key == key, current.initial == state {
            visual = current
        } else {
            let local = GraphicsContext(textSystem: textSystem)
            local.state = state
            draw(local)
            precondition(local.stack.isEmpty)
            visual = Visual(key, state, local.state, local.storedRecording)
            slot = visual
        }
        state = visual.final
        let part = visual.drawing
        if storedRecording.commands.isEmpty {
            storedRecording = part
            return
        }
        guard let offset = UInt32(exactly: storedRecording.payload.count),
            part.payload.count <= Int.max - storedRecording.payload.count,
            let count = UInt32(exactly: part.payload.count), count <= UInt32.max - offset
        else { return }
        for var command in part.commands {
            if command.payloadLength != 0 { command.payloadOffset += offset }
            if command.textLayoutHandle != 0 {
                command.textLayoutHandle += UInt64(storedRecording.textLayouts.count)
            }
            if command.effectHandle != 0 {
                command.effectHandle += UInt64(storedRecording.shaderSources.count)
            }
            append(command)
        }
        storedRecording.payload.append(contentsOf: part.payload)
        storedRecording.textLayouts.append(contentsOf: part.textLayouts)
        storedRecording.shaderSources.append(contentsOf: part.shaderSources)
    }

    private var state = State()
    private var stack: [State] = []

    /// Host-facing: product code receives a context in `View.draw(in:)` rather
    /// than constructing one. Publication paths that record outside the normal
    /// display pass construct their own.
    package init(textSystem: TextSystem) {
        self.textSystem = textSystem
    }

    // MARK: - Graphics state

    public var fillColor: Color {
        get { state.fillColor }
        set { state.fillColor = newValue }
    }

    public var strokeColor: Color {
        get { state.strokeColor }
        set { state.strokeColor = newValue }
    }

    /// Whether each point of a path moves to a whole pixel, for straight edges
    /// that a rectangle's fill or stroke cannot describe.
    var snapsToPixels: Bool {
        get { state.snapsToPixels }
        set { state.snapsToPixels = newValue }
    }

    public var lineWidth: Double {
        get { state.lineWidth }
        set { state.lineWidth = newValue.isFinite ? max(0, newValue) : 0 }
    }

    public var lineCap: LineCap {
        get { state.lineCap }
        set { state.lineCap = newValue }
    }

    public var lineJoin: LineJoin {
        get { state.lineJoin }
        set { state.lineJoin = newValue }
    }

    public var blendMode: BlendMode {
        get { state.blendMode }
        set { state.blendMode = newValue }
    }

    public var alpha: Double {
        get { state.alpha }
        set { state.alpha = newValue.isFinite ? min(max(0, newValue), 1) : 1 }
    }

    public var shouldAntialias: Bool {
        get { state.antialias }
        set { state.antialias = newValue }
    }

    /// How the images drawn next fill an area of another size. It belongs to
    /// the graphics state, so `restoreGState` brings the earlier value back.
    public var interpolationQuality: InterpolationQuality {
        get { state.interpolation }
        set { state.interpolation = newValue }
    }

    /// Push the graphics state. Emits a canvas `save` so a clip established
    /// after this point is undone by the matching `restoreGState`.
    public func saveGState() {
        stack.append(state)
        append(PaintCommand(kind: .save))
    }

    public func restoreGState() {
        guard let previous = stack.popLast() else { return }
        state = previous
        append(PaintCommand(kind: .restore))
    }

    /// Scoped `saveGState`/`restoreGState`. Preferred over the bare pair —
    /// an early return cannot leave the stack unbalanced.
    public func withGraphicsState(_ body: () -> Void) {
        saveGState()
        body()
        restoreGState()
    }

    // MARK: - Transform

    /// The current local-to-recording transform. Every paint operation carries
    /// a snapshot of this transform while keeping its geometry local. The
    /// renderer composes backing scale and this matrix exactly once.
    public var currentTransform: AffineTransform { state.transform }

    /// Moves the origin of what is drawn next. Like each transform call here
    /// it changes the coordinate system itself, as Core Graphics does: the
    /// offset is measured in the current coordinates, so an earlier
    /// `scaleBy` scales it. After `translateBy(x: 10, y: 0)` and then
    /// `scaleBy(x: 2, y: 2)`, a point at x 3 is drawn at x 16.
    public func translateBy(x: Double, y: Double) {
        state.transform = state.transform.translatedBy(x: x, y: y)
    }

    /// Scales what is drawn next about the current origin.
    public func scaleBy(x: Double, y: Double) {
        state.transform = state.transform.scaledBy(x: x, y: y)
    }

    /// Rotates what is drawn next about the current origin.
    public func rotateBy(degrees: Double) {
        state.transform = state.transform.rotatedBy(degrees: degrees)
    }

    /// Applies `transform` to what is drawn next, before the transform
    /// already in effect.
    public func concatenate(_ transform: AffineTransform) {
        state.transform = transform.concatenating(state.transform)
    }

    // MARK: - Drawing

    /// Emit a solid shape into this view's ordered recording. The slot
    /// keeps encoded geometry across draws without owning a layer or image.
    func fill(_ visual: inout FillVisual, shape: FillVisual.Shape, in rect: Rect, color: Color) {
        guard rect.isFinite, !rect.isEmpty else { return }
        if visual.geometry?.shape != shape || visual.geometry?.size != rect.size {
            var path = Path()
            let local = Rect(origin: .zero, size: rect.size)
            switch shape {
            case .roundedRect(let radius): path.addRoundedRect(local, radius: radius)
            case .ellipse: path.addEllipse(in: local)
            }
            var bytes: [UInt8] = []
            guard !path.isEmpty, let points = narrow(path.points),
                PaintPayload.append(to: &bytes, verbs: path.verbs, points: points) != nil
            else { return }
            visual.geometry = FillVisual.Geometry(shape: shape, size: rect.size, payload: bytes)
        }
        guard let bytes = visual.geometry?.payload,
            let offset = UInt32(exactly: storedRecording.payload.count),
            let length = UInt32(exactly: bytes.count),
            length <= UInt32.max - offset, bytes.count <= Int.max - storedRecording.payload.count
        else { return }
        let material = FillVisual.Material(
            color: color, blend: state.blendMode,
            alpha: state.alpha, antialias: state.antialias)
        if visual.material != material {
            applyStyle(&visual.command, color: color)
            visual.material = material
        }
        let transform = state.transform
        defer { state.transform = transform }
        translateBy(x: rect.origin.x, y: rect.origin.y)
        if visual.placement != state.transform {
            guard applyCurrentTransform(to: &visual.command) else { return }
            visual.placement = state.transform
        }
        // Only the offsets belong to this particular assembly.
        var command = visual.command
        command.payloadOffset = offset
        command.payloadLength = length
        storedRecording.payload.append(contentsOf: bytes)
        append(command)
    }

    public func fill(_ path: Path) {
        fill(path, with: .color(state.fillColor))
    }

    public func fill(_ path: Path, with shading: Shading) {
        guard !path.isEmpty else { return }
        var command = PaintCommand(kind: .path, flags: pathFlags(path, stroke: false))
        let shading = canonicalShading(shading, fallback: state.fillColor)
        applyStyle(&command, color: fillColorFor(shading))
        guard applyCurrentTransform(to: &command),
            encode(path: path, shading: shading, into: &command)
        else { return }
        append(command)
    }

    public func stroke(_ path: Path) {
        stroke(path, with: .color(state.strokeColor))
    }

    public func stroke(_ path: Path, with shading: Shading) {
        guard !path.isEmpty else { return }
        var command = PaintCommand(kind: .path, flags: pathFlags(path, stroke: true))
        let shading = canonicalShading(shading, fallback: state.strokeColor)
        applyStyle(&command, color: fillColorFor(shading, fallback: state.strokeColor))
        guard let strokeWidth = finiteFloat(state.lineWidth) else { return }
        command.strokeWidth = strokeWidth
        applyStrokeStyle(&command)
        guard applyCurrentTransform(to: &command),
            encode(path: path, shading: shading, into: &command)
        else { return }
        append(command)
    }

    /// Fill a rectangle. One a point thick or less is a rule: filled with a
    /// color, it is drawn with the whole display pixels nearest its thickness,
    /// and at least one, so it is as crisp and as thick wherever it lies.
    public func fill(_ rect: Rect, with shading: Shading) {
        if case .color(let color) = shading, rect.isFinite, !rect.isEmpty {
            fillRect(rect, color: color, cornerRadius: 0)
            return
        }
        var path = Path()
        path.addRect(rect)
        fill(path, with: shading)
    }

    public func fill(_ rect: Rect) {
        fill(rect, with: .color(state.fillColor))
    }

    /// Intersect the clip with `path`, scoped to the enclosing graphics state.
    public func clip(to path: Path) {
        var command = PaintCommand(kind: .clipPath, flags: pathFlags(path, stroke: false))
        applyStyle(&command, color: state.fillColor)
        guard applyCurrentTransform(to: &command),
            let points = narrow(path.points)
        else { return }
        guard
            let slice = PaintPayload.append(
                to: &storedRecording.payload,
                verbs: path.verbs,
                points: points)
        else { return }
        command.payloadOffset = slice.offset
        command.payloadLength = slice.length
        append(command)
    }

    public func clip(to rect: Rect) {
        var path = Path()
        path.addRect(rect)
        clip(to: path)
    }

    /// Draw a shaped text layout. Plain `public` — text is a headline drawing
    /// operation, not publication plumbing.
    public func draw(_ layout: TextLayout, in rect: Rect) {
        draw(layout, overridingForeground: false, in: rect)
    }

    struct GlyphInputs: Equatable {
        let handle: UInt64
        let rect: Rect
        let color: Color
    }

    func drawPlain(
        _ layout: TextLayout, in rect: Rect, color: Color,
        retaining slot: inout Visual<GlyphInputs>?
    ) {
        fillColor = color
        guard layout.hasBackendResource(in: textSystem), let storage = layout.storage else {
            slot = nil
            draw(layout, overridingForeground: true, in: rect)
            return
        }
        let key = GlyphInputs(handle: storage.handle.rawValue, rect: rect, color: color)
        retain(&slot, key) { $0.draw(layout, overridingForeground: true, in: rect) }
    }

    func draw(_ layout: TextLayout, overridingForeground: Bool, in rect: Rect) {
        guard !layout.isEmpty, rect.isFinite, !rect.isEmpty else { return }
        guard layout.hasBackendResource(in: textSystem) else {
            // A host/backend failure is recoverable, but invisible text is not
            // diagnosable. Render an unmistakable missing-text box while
            // TextSystem reports the underlying issue through its diagnostic
            // policy.
            fill(rect, with: .color(Color(1, 0, 1, 0.35)))
            return
        }
        storedRecording.textLayouts.append(layout.applyingDefaultColor(state.fillColor))
        var command = PaintCommand(kind: .textLayout)
        command.overridesForeground = overridingForeground
        if state.snapsToPixels { command.flags.insert(.snapsToPixels) }
        applyStyle(&command, color: state.fillColor)
        guard setGeometry(&command, rect) else {
            storedRecording.textLayouts.removeLast()
            return
        }
        // One-based index; resolved to a registry handle at registration.
        command.textLayoutHandle = UInt64(storedRecording.textLayouts.count)
        append(command)
    }

    /// Draw an image.
    ///
    /// - Parameter tint: recolours the image by its alpha, keeping its shape and
    ///   discarding its colour. This is how a symbolic icon follows the palette.
    ///   `nil` draws the image's own colours.
    /// - Parameter saturation: `1` is untouched, `0` fully grey. Combined with a
    ///   tint it desaturates first, which is how a full-colour app icon is
    ///   recoloured without flattening it to a silhouette.
    /// - Parameter blurRadius: the radius, in points, of a Gaussian blur over
    ///   the image; `0` draws it sharp.
    public func draw(
        _ image: ImageHandle, in rect: Rect, cornerRadius: Double = 0,
        tint: Color? = nil, saturation: Double = 1, blurRadius: Double = 0
    ) {
        guard rect.isFinite, !rect.isEmpty, image.id != 0 else { return }
        var command = PaintCommand(kind: .image)
        applyStyle(&command, color: tint ?? state.fillColor)
        guard setGeometry(&command, rect) else { return }
        command.radius = finiteNonnegativeFloat(cornerRadius) ?? 0
        command.imageHandle = image.id
        command.saturation = Float(
            saturation.isFinite ? min(max(0, saturation), 1) : 1)
        if tint != nil { command.flags.insert(.tintImage) }
        if state.interpolation == .none { command.flags.insert(.nearestImage) }
        // A Gaussian's visible extent is about two standard deviations.
        command.blurSigma = Float((finiteNonnegativeFloat(blurRadius) ?? 0) / 2)
        append(command)
    }

    /// Fill an axis-aligned rectangle directly, bypassing path encoding. Used
    /// by `ViewStyle` for backgrounds, which are the most common draw in the
    /// tree and always axis-aligned.
    package func fillRect(_ rect: Rect, color: Color, cornerRadius: Double) {
        guard rect.isFinite, !rect.isEmpty else { return }
        var command = PaintCommand(kind: cornerRadius > 0 ? .roundedRect : .rect)
        applyStyle(&command, color: color)
        guard setGeometry(&command, rect) else { return }
        command.radius = finiteNonnegativeFloat(cornerRadius) ?? 0
        append(command)
    }

    /// Stroke a rectangle with whole display pixels: its outer edges lie
    /// between two, and its four sides are as thick.
    package func strokeRect(
        _ rect: Rect, color: Color, cornerRadius: Double, width: Double
    ) {
        guard rect.isFinite, !rect.isEmpty else { return }
        var command = PaintCommand(kind: cornerRadius > 0 ? .roundedRect : .rect)
        applyStyle(&command, color: color)
        command.flags.insert(.stroke)
        guard setGeometry(&command, rect),
            let strokeWidth = finiteNonnegativeFloat(width)
        else { return }
        command.radius = finiteNonnegativeFloat(cornerRadius) ?? 0
        command.strokeWidth = strokeWidth
        append(command)
    }

    // MARK: -

    private func append(_ command: PaintCommand) {
        storedRecording.commands.append(command)
    }

    private func pathFlags(_ path: Path, stroke: Bool) -> PaintCommandFlags {
        var flags: PaintCommandFlags = state.antialias ? [.antialias] : []
        if stroke { flags.insert(.stroke) }
        if state.snapsToPixels { flags.insert(.snapsToPixels) }
        if path.usesEvenOddFillRule { flags.insert(.evenOddFill) }
        return flags
    }

    private func applyStyle(_ command: inout PaintCommand, color: Color) {
        command.color = canonicalColor(color)
        command.alpha = Float(state.alpha)
        command.blend = paintBlend(state.blendMode)
        if state.antialias {
            command.flags.insert(.antialias)
        } else {
            command.flags.remove(.antialias)
        }
    }

    /// Carry the cap and join into the command. Only meaningful on a stroke, so
    /// only strokes call it — a filled command with these bits set would be
    /// describing something it does not do.
    private func applyStrokeStyle(_ command: inout PaintCommand) {
        switch state.lineCap {
        case .butt: break
        case .round: command.flags.insert(.capRound)
        case .square: command.flags.insert(.capSquare)
        }
        switch state.lineJoin {
        case .miter: break
        case .round: command.flags.insert(.joinRound)
        case .bevel: command.flags.insert(.joinBevel)
        }
    }

    private func setGeometry(_ command: inout PaintCommand, _ rect: Rect) -> Bool {
        guard rect.isFinite, !rect.isEmpty,
            let x = finiteFloat(rect.origin.x),
            let y = finiteFloat(rect.origin.y),
            let width = finiteFloat(rect.size.width),
            let height = finiteFloat(rect.size.height)
        else { return false }
        command.x = x
        command.y = y
        command.w = width
        command.h = height
        return applyCurrentTransform(to: &command)
    }

    /// Paint geometry always stays in its authored coordinate space. This one
    /// boundary snapshots the complete local-to-recording matrix for paths,
    /// clips, gradients, images, text, and rectangle primitives alike.
    private func applyCurrentTransform(to command: inout PaintCommand) -> Bool {
        guard state.transform.isFinite,
            let a = finiteFloat(state.transform.a),
            let b = finiteFloat(state.transform.b),
            let c = finiteFloat(state.transform.c),
            let d = finiteFloat(state.transform.d),
            let tx = finiteFloat(state.transform.tx),
            let ty = finiteFloat(state.transform.ty)
        else { return false }
        command.flags.insert(.hasTransform)
        command.transformA = a
        command.transformB = b
        command.transformC = c
        command.transformD = d
        command.transformTX = tx
        command.transformTY = ty
        return true
    }

    private func fillColorFor(_ shading: Shading, fallback: Color? = nil) -> Color {
        if case .color(let color) = shading { return color }
        if case .shader = shading { return Color(1, 1, 1, 1) }
        return fallback ?? state.fillColor
    }

    private func encode(
        path: Path, shading: Shading, into command: inout PaintCommand
    ) -> Bool {
        var scalars: [Float] = []
        var colors: [Color] = []

        switch shading {
        case .shader(let shader, let bounds):
            guard let values = shader.uniforms(in: bounds) else { return false }
            scalars = values
            command.shading = .effect
        case .color:
            command.shading = .color
        case .linearGradient(let from, let to, let stops):
            command.shading = .linearGradient
            guard let geometry = narrow([from.x, from.y, to.x, to.y]) else { return false }
            scalars = geometry
            appendStops(stops, &scalars, &colors)
        case .radialGradient(let center, let radius, let stops):
            command.shading = .radialGradient
            guard let geometry = narrow([center.x, center.y, radius]) else { return false }
            scalars = geometry
            appendStops(stops, &scalars, &colors)
        case .sweepGradient(let center, let start, let end, let stops):
            command.shading = .sweepGradient
            guard let geometry = narrow([center.x, center.y, start, end]) else { return false }
            scalars = geometry
            appendStops(stops, &scalars, &colors)
        }

        guard let points = narrow(path.points) else { return false }
        guard
            let slice = PaintPayload.append(
                to: &storedRecording.payload,
                verbs: path.verbs,
                points: points,
                scalars: scalars,
                colors: colors)
        else { return false }
        command.payloadOffset = slice.offset
        command.payloadLength = slice.length
        if case .shader(let shader, _) = shading {
            storedRecording.shaderSources.append(shader.source)
            command.effectHandle = UInt64(storedRecording.shaderSources.count)
        }
        return true
    }

    private func appendStops(
        _ stops: [GradientStop], _ scalars: inout [Float], _ colors: inout [Color]
    ) {
        for stop in stops {
            scalars.append(Float(stop.location))
            colors.append(stop.color)
        }
    }

    /// Normalize all caller-provided gradient data before it enters PaintPayload.
    /// Stops are clamped and sorted by location; equal locations preserve input
    /// order, defining a deterministic hard transition.
    private func canonicalShading(_ shading: Shading, fallback: Color) -> Shading {
        func stops(_ input: [GradientStop]) -> [GradientStop]? {
            guard input.count >= 2 else { return nil }
            var result: [(index: Int, stop: GradientStop)] = []
            result.reserveCapacity(input.count)
            for (index, stop) in input.enumerated() {
                guard stop.location.isFinite else { return nil }
                result.append(
                    (
                        index,
                        GradientStop(
                            location: min(max(0, stop.location), 1),
                            color: canonicalColor(stop.color))
                    ))
            }
            result.sort {
                if $0.stop.location == $1.stop.location {
                    return $0.index < $1.index
                }
                return $0.stop.location < $1.stop.location
            }
            return result.map(\.stop)
        }

        switch shading {
        case .shader: return shading
        case .color(let color):
            return .color(canonicalColor(color))
        case .linearGradient(let from, let to, let input):
            guard from.isFinite, to.isFinite, let stops = stops(input) else {
                return .color(canonicalColor(fallback))
            }
            return .linearGradient(from: from, to: to, stops: stops)
        case .radialGradient(let center, let radius, let input):
            guard center.isFinite, radius.isFinite, radius > 0,
                let stops = stops(input)
            else { return .color(canonicalColor(fallback)) }
            return .radialGradient(center: center, radius: radius, stops: stops)
        case .sweepGradient(let center, let start, let end, let input):
            guard center.isFinite, start.isFinite, end.isFinite,
                let stops = stops(input)
            else { return .color(canonicalColor(fallback)) }
            return .sweepGradient(center: center, start: start, end: end, stops: stops)
        }
    }

    private func canonicalColor(_ color: Color) -> Color {
        // `Color` keeps its components finite and in the working space; only
        // a recorded color reaching here through another path needs this.
        Color(color.r, color.g, color.b, color.a, in: .extendedSRGB)
    }

    private func finiteFloat(_ value: Double) -> Float? {
        guard value.isFinite else { return nil }
        let narrowed = Float(value)
        return narrowed.isFinite ? narrowed : nil
    }

    private func finiteNonnegativeFloat(_ value: Double) -> Float? {
        guard value.isFinite else { return nil }
        return finiteFloat(max(0, value))
    }

    private func narrow(_ values: [Double]) -> [Float]? {
        var result: [Float] = []
        result.reserveCapacity(values.count)
        for value in values {
            guard let narrowed = finiteFloat(value) else { return nil }
            result.append(narrowed)
        }
        return result
    }

    private func paintBlend(_ mode: BlendMode) -> PaintBlendMode {
        switch mode {
        case .srcOver: .srcOver
        case .src: .src
        case .multiply: .multiply
        case .screen: .screen
        case .plus: .plus
        case .overlay: .overlay
        case .dstIn: .dstIn
        case .dstOut: .dstOut
        }
    }
}

extension PaintRecording {
    /// A label at the origin needs one command and no graphics stack.
    /// Use the same initial state as drawPlain, including identity geometry.
    @MainActor static func plainLabel(_ layout: TextLayout, color: Color) -> PaintRecording? {
        let size = layout.usedRect.size
        let width = Float(size.width)
        let height = Float(size.height)
        guard layout.storage != nil, !layout.isEmpty,
            width.isFinite, height.isFinite, width > 0, height > 0
        else { return nil }
        var command = PaintCommand(
            kind: .textLayout, flags: [.antialias, .hasTransform],
            w: width, h: height,
            color: Color(color.r, color.g, color.b, color.a, in: .extendedSRGB),
            textLayoutHandle: 1)
        command.overridesForeground = true
        var drawing = PaintRecording()
        drawing.commands = [command]
        drawing.textLayouts = [layout]
        drawing.retainedDigest = drawing.paintDigest()
        return drawing
    }
}
