import Nucleus

@main
struct FieldNotes: App {
    var body: some Scene {
        WindowGroup("Field Notes") { Notebook() }
    }
}

@MainActor
private final class Notebook: View {
    private let section = Label("FIELD NOTES     /     COASTAL SURVEY")
    private let heading = Label("Tide pools")
    private let field = TextField()
    private let add = Button(title: "Add note")
    private let scroll = ScrollView()
    private let paper = View()
    private var notes: [Label] = []
    private let count = Label()
    private let cover = ImageView()
    private let toggle = Button(title: "Hide cover")
    private var pulse: FrameRequest?

    override init() {
        super.init()
        section.fontSize = 13
        section.textColor = Color(0.41, 0.87, 0.79, 1)
        heading.fontSize = 36
        field.placeholderString = "Record an observation…"
        field.placeholderColor = Color(0.67, 0.71, 0.77, 1)
        field.font = .systemFont(ofSize: 17)
        cover.accessibilityLabel = "Sunset above the coastal shelf"
        cover.source = .resource(
            "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAGAAAAAwCAMAAADZyI/9AAAAJ1BMVEUUOFYmWWxbXmCsjW7VonT5tHdAh5gZWGQ7hI01dYe1uZJmxbdWrKhzzn+XAAABQElEQVRYw+2W27aDIAxECQQoyP9/77FWerwQGLy8dDnPsreTFFeVevLkp0PasGWj6R68ZpvD+ga+scsY+UF3rCDbdVgWOEf+NL9icO+8OmsYu480JTenR6FtKboucC7Ak+KigFsCuAbZcqgtwGpoQaARAVLDCAIDCpo1WBAwLGjUsFJK+5IEtesHN6DgnCwYJyXUwHbgwwSpCaRJAb+imd4WFBfeugeeFuebglKN6k2m9WFEsKshf4todxQTTBv3/xYTYxyGuFkxhcI5WJCT0rBI/E6LQ/l5UJDW3K2DjXhSHQYvkioEJYEBLiRRG243uOJ4hUDzt+gceOeYyP4TdQ0485PLYH+tII1/THwxJwVJJp8UpNQAHxW0X/mo4L2/LjIs6H1lWNA9DFgA769bcM0rFwTjMML15Cy4C/wI4PwB+BNT73LmGpQAAAAASUVORK5CYII="
        )
        field.accessibilityLabel = "Observation"
        count.fontSize = 14
        count.textColor = section.textColor
        scroll.documentView = paper
        for item: View in [section, heading, cover, field, add, count, toggle, scroll] {
            addSubview(item)
        }
        let image = cover.source
        toggle.onPress { [weak self] _ in
            guard let self else { return }
            // Clearing the source cancels this view's in-flight image request.
            cover.source = cover.source == nil ? image : nil
            toggle.title = cover.source == nil ? "Show cover" : "Hide cover"
            cover.accessibilityLabel = cover.source == nil ? nil : "Sunset above the coastal shelf"
        }
        add.onPress { [weak self] _ in self?.submit() }
        field.onSubmit = { [weak self] _ in self?.submit() }
        for text in [
            "Low tide    ·    06:12", "شاطئ البحر    ·    08:15", "Café de la mer",
            "A small octopus under the shelf", "Kelp forest    ·    12 m",
            "Pacific sand dollars", "Rock pools after the rain", "Sea stars on basalt",
            "Marea baja    ·    18:24", "Cormorants returning", "Last light on the reef",
            "Bioluminescence    ·    22:10    🌘",
        ].reversed() { prepend(text) }
    }

    isolated deinit {}

    private func submit() {
        guard !field.stringValue.isEmpty else { return }
        prepend(field.stringValue)
        field.stringValue = ""
        scroll.contentOffset = .zero
        pulse?.cancel()
        var start: UInt64?
        pulse = requestFrames { [weak self] frame in
            guard let self else { return }
            let now = frame.targetPresentationNanoseconds
            let elapsed = Double(now - (start ?? now)) / 500_000_000
            if start == nil { start = now }
            let t = Float(min(1, elapsed))
            count.textColor = Color(1 - 0.59 * t, 0.87, 0.5 + 0.29 * t, 1)
            if t == 1 { pulse?.cancel() }
        }
    }

    private func prepend(_ text: String) {
        let label = uiContext.construct { Label(text) }
        label.fontSize = 18
        paper.insertSubview(label, at: 0)
        notes.insert(label, at: 0)
        count.text = "\(notes.count) observations"
        setNeedsLayout()
    }

    override func layout() {
        let width = max(260, min(720, bounds.size.width - 48))
        let left = (bounds.size.width - width) / 2
        section.frame = Rect(x: left, y: 36, width: width, height: 20)
        heading.frame = Rect(x: left, y: 68, width: width, height: 52)
        cover.frame = Rect(x: left + width - 108, y: 65, width: 108, height: 54)
        field.frame = Rect(x: left, y: 144, width: width - 120, height: 44)
        add.frame = Rect(x: left + width - 108, y: 144, width: 108, height: 44)
        count.frame = Rect(x: left, y: 210, width: width - 120, height: 22)
        toggle.frame = Rect(x: left + width - 108, y: 202, width: 108, height: 36)
        scroll.frame = Rect(x: left, y: 246, width: width, height: max(1, bounds.size.height - 270))
        paper.frame = Rect(x: 0, y: 0, width: width, height: Double(notes.count) * 60)
        for (index, note) in notes.enumerated() {
            note.frame = Rect(x: 0, y: Double(index) * 60, width: width - 16, height: 56)
        }
    }
}
