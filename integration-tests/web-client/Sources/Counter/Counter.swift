import Nucleus

@main
struct Counter: App {
    var body: some Scene {
        WindowGroup("Counter") { CounterView() }
    }
}

private final class CounterView: View {
    private let button = Button(title: "Count 0")
    private let field = TextField(string: "Public")
    private var count = 0

    override init() {
        super.init()
        addSubview(button)
        addSubview(field)
        button.onPress { [weak self] _ in
            guard let self else { return }
            count += 1
            button.title = "Count \(count)"
            if count.isMultiple(of: 2) {
                field.stringValue = "Public"
                field.isSecure = false
            } else {
                field.isSecure = true
                field.stringValue = "Private sentinel"
            }
        }
    }

    isolated deinit {}

    override func layout() {
        button.frame = Rect(x: 40, y: 40, width: 180, height: 48)
        field.frame = Rect(x: 40, y: 100, width: 240, height: 48)
    }
}
