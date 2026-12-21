internal import NucleusUI

@MainActor
private func caption(_ text: String, _ size: Float, _ color: UInt32 = 0xfff7eb, bold: Bool = false)
    -> Label
{
    let label = Label(text)
    label.font = .systemFont(ofSize: size, weight: bold ? .bold : .regular)
    label.textColor = coastColor(color)
    label.isHitTestingEnabled = false
    return label
}

private final class SkySwitch: Control {
    let title = caption("Nightfall", 15, 0x102231, bold: true)

    override init() {
        super.init()
        accessibilityRole = .button
        addSubview(title)
        cornerRadius = 23
        update(night: false)
    }

    func update(night: Bool) {
        isSelected = night
        title.text = night ? "Sunset" : "Nightfall"
        accessibilityLabel = "Show " + title.text
        backgroundColor = coastColor(night ? 0x8dd9ed : 0xffbc79)
        setNeedsDisplay()
    }

    override func layout() {
        title.frame = Rect(x: 47, y: 13, width: 92, height: 23)
    }

    override func draw(in g: GraphicsContext) {
        let ink = coastColor(0x102231)
        var circle = Path()
        circle.addEllipse(in: Rect(x: 18, y: 15, width: 16, height: 16))
        g.fill(circle, with: .color(ink))
        if isSelected {
            var rays = Path()
            for (x, y) in [
                (0.0, 1.0), (0.71, 0.71), (1, 0), (0.71, -0.71), (0, -1), (-0.71, -0.71), (-1, 0),
                (-0.71, 0.71),
            ] {
                rays.move(to: Point(x: 26 + x * 10, y: 23 + y * 10))
                rays.addLine(to: Point(x: 26 + x * 12, y: 23 + y * 12))
            }
            g.lineWidth = 1.6
            g.stroke(rays, with: .color(ink))
        } else {
            var shade = Path()
            shade.addEllipse(in: Rect(x: 23, y: 12, width: 15, height: 15))
            g.fill(shade, with: .color(coastColor(0xffbc79)))
        }
    }
}

private final class Waypoint: View {
    let name: Label
    let detail: Label
    let distance: Label
    let accent: Color

    init(_ title: String, _ subtitle: String, _ km: String, first: Bool = false) {
        name = caption(title, 16, 0xf3f1e9, bold: true)
        detail = caption(subtitle, 13, 0x9ab2c2)
        distance = caption(km + " km", 13, 0xc5d7de)
        accent = coastColor(first ? 0xffbc79 : 0x71bec0)
        super.init()
        distance.alignment = .trailing
        for label in [name, detail, distance] { addSubview(label) }
    }

    override func layout() {
        let width = bounds.size.width
        name.frame = Rect(x: 36, y: 12, width: max(0, width - 110), height: 23)
        detail.frame = Rect(x: 36, y: 36, width: max(0, width - 36), height: 21)
        distance.frame = Rect(x: width - 72, y: 15, width: 72, height: 22)
    }

    override func draw(in g: GraphicsContext) {
        g.fill(Rect(x: 9, y: 0, width: 2, height: 72), with: .color(accent))
        var pin = Path()
        pin.addEllipse(in: Rect(x: 3, y: 16, width: 14, height: 14))
        g.fill(pin, with: .color(accent))
        var center = Path()
        center.addEllipse(in: Rect(x: 7, y: 20, width: 6, height: 6))
        g.fill(center, with: .color(coastColor(0x0c1b28)))
        g.fill(
            Rect(x: 36, y: 71, width: max(0, bounds.size.width - 36), height: 1),
            with: .color(coastColor(0x203342)))
    }
}

final class CapeGuide: View {
    private(set) var skyCompletions: UInt64 = 0
    private(set) var transitioning = false
    private let sunset = CapeIllustration(night: false)
    private let stars = CapeIllustration(night: true)
    private let region = caption("PACIFIC COAST     /     01", 11, 0xffdfa4, bold: true)
    private let title = caption("Cape Solis", 36, 0xfff8e9, bold: true)
    private let toggle = SkySwitch()
    private let photo = ImageView()
    private let route = caption("Lighthouse loop", 21, 0xfff7eb, bold: true)
    private let stats = caption("6.4 km    /    2 hr    /    Moderate", 13, 0xacc3ce)
    private let field = TextField()
    private let badge = View()
    private let count = caption("0", 12, 0x112231, bold: true)
    private let heading = caption("WAYPOINTS", 11, 0x94b9c3, bold: true)
    private let scroll = ScrollView()
    private let document = View()
    private let rows = [
        Waypoint("Driftwood Cove", "Start at the wooden footbridge", "0.0", first: true),
        Waypoint("Cypress Point", "Follow the bluff above the surf", "1.2"),
        Waypoint("Lantern Rock", "Look for seals on the reef", "2.5"),
        Waypoint("Solis Light", "Climb the steps to the beacon", "3.4"),
        Waypoint("Windward Ridge", "Turn inland through the pines", "4.8"),
        Waypoint("Salt Marsh", "Cross the tidal boardwalk", "5.6"),
        Waypoint("Driftwood Cove", "Return to the trailhead", "6.4"),
    ]

    override init() {
        super.init()
        backgroundColor = coastColor(0x0c1b28)
        stars.alphaValue = 0
        toggle.onPrimaryAction { [weak self] _ in
            guard let self else { return }
            transitioning = true
            let night = stars.alphaValue == 0
            stars.animate(
                .opacity, from: stars.alphaValue, to: night ? 1 : 0,
                timing: AnimationTiming(duration: 0.55)
            ) {
                [weak self] outcome in
                guard let self, outcome == .completed else { return }
                transitioning = false
                skyCompletions += 1
                toggle.update(night: night)
            }
        }
        photo.source = .resource(
            "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAGAAAAAwCAMAAADZyI/9AAAAJ1BMVEUUOFYmWWxbXmCsjW7VonT5tHdAh5gZWGQ7hI01dYe1uZJmxbdWrKhzzn+XAAABQElEQVRYw+2W27aDIAxECQQoyP9/77FWerwQGLy8dDnPsreTFFeVevLkp0PasGWj6R68ZpvD+ga+scsY+UF3rCDbdVgWOEf+NL9icO+8OmsYu480JTenR6FtKboucC7Ak+KigFsCuAbZcqgtwGpoQaARAVLDCAIDCpo1WBAwLGjUsFJK+5IEtesHN6DgnCwYJyXUwHbgwwSpCaRJAb+imd4WFBfeugeeFuebglKN6k2m9WFEsKshf4todxQTTBv3/xYTYxyGuFkxhcI5WJCT0rBI/E6LQ/l5UJDW3K2DjXhSHQYvkioEJYEBLiRRG243uOJ4hUDzt+gceOeYyP4TdQ0485PLYH+tII1/THwxJwVJJp8UpNQAHxW0X/mo4L2/LjIs6H1lWNA9DFgA769bcM0rFwTjMML15Cy4C/wI4PwB+BNT73LmGpQAAAAASUVORK5CYII="
        )
        photo.cornerRadius = 10
        photo.clipsToBounds = true
        field.placeholderString = "Add a trail note"
        field.textInsets = EdgeInsets(top: 12, left: 15, bottom: 12, right: 54)
        field.font = .systemFont(ofSize: 16)
        field.textColor = coastColor(0xfff7eb)
        field.placeholderColor = coastColor(0xacc3ce)
        field.backgroundColor = coastColor(0x1b3141)
        field.cornerRadius = 14
        field.maximumLength = 64
        count.alignment = .center
        badge.isHitTestingEnabled = false
        badge.cornerRadius = 12
        badge.backgroundColor = coastColor(0x99afbb)
        badge.addSubview(count)
        field.onChange = { [weak self] field in
            let length = field.stringValue.count
            self?.count.text = String(length)
            self?.badge.backgroundColor = coastColor(
                length == 0 ? 0x99afbb : (length >= 60 ? 0xffbc79 : 0x78d8bf))
        }
        scroll.documentView = document
        for row in rows { document.addSubview(row) }
        for view: View in [
            sunset, stars, region, title, toggle, photo, route, stats, field, badge, heading,
            scroll,
        ] { addSubview(view) }
    }

    override func layout() {
        let insets = window?.windowScene?.insets
        let safe = insets?.safeArea ?? .zero
        let w = bounds.size.width
        let h = bounds.size.height
        let wide = w > h && w >= 600
        let split = wide ? (w * 0.48).rounded() : 0
        let left = 20 + safe.left
        let x = wide ? split + 16 : left
        let width = max(0, w - x - 20 - safe.right)
        let bottom = h - (insets?.unobscured.bottom ?? 0)
        let restingY = wide ? safe.top + 14 : 332
        let lift = max(0, restingY + 126 - bottom)
        let y = restingY - lift
        let offset = wide ? 0 : lift
        let top = max(51, safe.top + 6) - offset
        region.isHidden = top < safe.top
        title.isHidden = top + 17 < safe.top
        sunset.frame = Rect(x: 0, y: -offset, width: wide ? split : w, height: wide ? h : 320)
        stars.frame = sunset.frame
        region.frame = Rect(x: left, y: top, width: 220, height: 18)
        title.frame = Rect(x: left - 2, y: top + 17, width: 260, height: 55)
        toggle.frame = Rect(
            x: left, y: wide ? h - safe.bottom - 60 : 264 - offset, width: 136, height: 46)
        photo.frame = Rect(x: x + width - 78, y: y, width: 78, height: 48)
        route.frame = Rect(x: x, y: y, width: max(0, width - 80), height: 29)
        stats.frame = Rect(x: x, y: y + 30, width: max(0, width - 80), height: 20)
        field.frame = Rect(x: x, y: y + 68, width: width, height: 46)
        badge.frame = Rect(x: x + width - 43, y: y + 79, width: 32, height: 24)
        count.frame = Rect(x: 0, y: 4, width: 32, height: 20)
        heading.frame = Rect(x: x, y: y + 137, width: width, height: 18)
        scroll.frame = Rect(
            x: x, y: y + 162, width: width, height: max(0, h - y - 162 - safe.bottom))
        document.frame = Rect(x: 0, y: 0, width: width, height: Double(rows.count * 72))
        for (index, row) in rows.enumerated() {
            row.frame = Rect(x: 0, y: Double(index * 72), width: width, height: 72)
        }
    }
}
