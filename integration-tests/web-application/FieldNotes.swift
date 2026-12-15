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

    override init() {
        super.init()
        section.fontSize = 13
        section.textColor = Color(0.41, 0.87, 0.79, 1)
        heading.fontSize = 36
        field.placeholderString = "Record an observation…"
        field.accessibilityLabel = "Observation"
        count.fontSize = 14
        count.textColor = section.textColor
        scroll.documentView = paper
        for item: View in [section, heading, field, add, count, scroll] { addSubview(item) }
        add.onPress { [weak self] _ in self?.submit() }
        field.onSubmit = { [weak self] _ in self?.submit() }
        for text in [
            "Low tide    ·    06:12", "Anemones in the shallows", "Café de la mer",
            "A small octopus under the shelf", "Kelp forest    ·    12 m",
            "Pacific sand dollars", "Rock pools after the rain", "Sea stars on basalt",
            "Marea baja    ·    18:24", "Cormorants returning", "Last light on the reef",
            "Bioluminescence    ·    22:10",
        ].reversed() { prepend(text) }
    }

    isolated deinit {}

    private func submit() {
        guard !field.stringValue.isEmpty else { return }
        prepend(field.stringValue)
        field.stringValue = ""
        scroll.contentOffset = .zero
    }

    private func prepend(_ text: String) {
        let label = Label(text)
        label.fontSize = 18
        paper.addSubview(label)
        notes.insert(label, at: 0)
        count.text = "\(notes.count) observations"
        setNeedsLayout()
    }

    override func layout() {
        let width = max(260, min(720, bounds.size.width - 48))
        let left = (bounds.size.width - width) / 2
        section.frame = Rect(x: left, y: 36, width: width, height: 20)
        heading.frame = Rect(x: left, y: 68, width: width, height: 52)
        field.frame = Rect(x: left, y: 144, width: width - 120, height: 44)
        add.frame = Rect(x: left + width - 108, y: 144, width: 108, height: 44)
        count.frame = Rect(x: left, y: 210, width: width, height: 22)
        scroll.frame = Rect(x: left, y: 246, width: width, height: max(1, bounds.size.height - 270))
        paper.frame = Rect(x: 0, y: 0, width: width, height: Double(notes.count) * 60)
        for (index, note) in notes.enumerated() {
            note.frame = Rect(x: 0, y: Double(index) * 60, width: width, height: 56)
        }
    }
}
