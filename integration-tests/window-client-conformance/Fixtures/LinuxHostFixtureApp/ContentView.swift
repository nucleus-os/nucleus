import Foundation
import Bitmeadow

/// What an ordinary window shows: text, an image, curves, a gradient, and a
/// card with round corners and a shadow. The card and the text move for a
/// while, so that every buffer of the window is repaired, and then rest. With
/// `isAtRest` they begin where they would come to rest.
@MainActor
final class ContentView: View {
    private let title = Label()
    private let detail = Label()
    private let image = ImageView()
    private let drawing = Drawing()
    private let card = View()
    private let caption = Label()
    private var frames = 0
    private var isImageLoaded = false
    private var movement: FrameRequest?

    /// The frames after which nothing moves.
    private static let moving = 40

    init(isAtRest: Bool) {
        super.init()
        if isAtRest { frames = Self.moving }
        backgroundColor = Color(0.12, 0.13, 0.15, 1)
        title.text = "Harbor survey"
        title.fontSize = 22
        title.textColor = Color(0.8, 0.82, 0.86, 1)
        detail.text = measured
        detail.fontSize = 13
        detail.textColor = Color(0.6, 0.62, 0.66, 1)
        caption.text = "Filed with the spring collection"
        caption.fontSize = 13
        caption.textColor = Color(0.75, 0.74, 0.7, 1)
        card.backgroundColor = Color(0.22, 0.24, 0.28, 0.9)
        card.cornerRadius = 11
        card.shadow = Shadow(offsetY: 5, blurRadius: 9, cornerRadius: 11, opacity: 0.6)
        image.onLoadStateChange = { [weak self] state in
            if case .loaded = state { self?.isImageLoaded = true }
        }
        image.source = .resource(
            "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAGAAAAAwCAMAAADZyI/9AAAAJ1BMVEUUOFYmWWxbXmCsjW7VonT5tHdAh5gZWGQ7hI01dYe1uZJmxbdWrKhzzn+XAAABQElEQVRYw+2W27aDIAxECQQoyP9/77FWerwQGLy8dDnPsreTFFeVevLkp0PasGWj6R68ZpvD+ga+scsY+UF3rCDbdVgWOEf+NL9icO+8OmsYu480JTenR6FtKboucC7Ak+KigFsCuAbZcqgtwGpoQaARAVLDCAIDCpo1WBAwLGjUsFJK+5IEtesHN6DgnCwYJyXUwHbgwwSpCaRJAb+imd4WFBfeugeeFuebglKN6k2m9WFEsKshf4todxQTTBv3/xYTYxyGuFkxhcI5WJCT0rBI/E6LQ/l5UJDW3K2DjXhSHQYvkioEJYEBLiRRG243uOJ4hUDzt+gceOeYyP4TdQ0485PLYH+tII1/THwxJwVJJp8UpNQAHxW0X/mo4L2/LjIs6H1lWNA9DFgA769bcM0rFwTjMML15Cy4C/wI4PwB+BNT73LmGpQAAAAASUVORK5CYII="
        )
        for view in [title, detail, image, drawing, card] { addSubview(view) }
        card.addSubview(caption)
        movement = requestFrames { [weak self] _ in self?.move() }
    }

    override func layout() {
        super.layout()
        title.frame = Rect(x: 24, y: 20, width: 300, height: 30)
        detail.frame = Rect(x: 24, y: 54, width: 300, height: 20)
        image.frame = Rect(x: 24, y: 86, width: 130, height: 65)
        drawing.frame = Rect(x: 176, y: 86, width: 120, height: 90)
        let rest = min(frames, Self.moving)
        card.frame = Rect(x: 40 + Double(rest) * 2.3, y: 130, width: 230, height: 60)
        caption.frame = Rect(x: 14, y: 20, width: 210, height: 20)
    }

    private var measured: String { "Measured \(frames) times at the north marker" }

    private func move() {
        frames += 1
        if frames <= Self.moving {
            detail.text = measured
            setNeedsLayout()
        } else if isImageLoaded {
            movement?.cancel()
            movement = nil
            FileHandle.standardOutput.write(Data("content rests\n".utf8))
        }
    }

    /// A gradient under a curve and a filled ellipse.
    private final class Drawing: View {
        override func draw(in context: GraphicsContext) {
            var plate = Path()
            plate.addRoundedRect(bounds, radius: 8)
            context.fill(
                plate,
                with: .linearGradient(
                    from: Point(x: 0, y: 0), to: Point(x: bounds.size.width, y: bounds.size.height),
                    stops: [
                        GradientStop(location: 0, color: Color(0.2, 0.3, 0.4, 1)),
                        GradientStop(location: 1, color: Color(0.35, 0.25, 0.4, 1)),
                    ]))
            var ellipse = Path()
            ellipse.addEllipse(in: Rect(x: 70, y: 12, width: 34, height: 22))
            context.fill(ellipse, with: .color(Color(0.5, 0.6, 0.5, 0.8)))
            var curve = Path()
            curve.move(to: Point(x: 8, y: 70))
            curve.addCurve(
                to: Point(x: 112, y: 20), control1: Point(x: 40, y: 0),
                control2: Point(x: 70, y: 110))
            context.lineWidth = 2.5
            context.stroke(curve, with: .color(Color(0.7, 0.65, 0.5, 1)))
        }
    }
}
