import Nucleus

@main
struct Counter: App {
    var body: some Scene {
        WindowGroup("Counter") { CounterView() }
    }
}

private final class CounterView: View {
    private let button = Button(title: "Count 0")
    private var count = 0

    override init() {
        super.init()
        addSubview(button)
        button.onPress { [weak self] _ in
            guard let self else { return }
            count += 1
            button.title = "Count \(count)"
        }
    }

    isolated deinit {}

    override func layout() {
        button.frame = Rect(x: 40, y: 40, width: 180, height: 48)
    }
}
