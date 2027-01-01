import JavaScriptKit
import Bitmeadow
import Observation
import Synchronization

@main
struct Client: App {
    var body: some Scene { WindowGroup("Delivery") { Panel() } }
}

@Observable @MainActor
private final class Model {
    var value = 0
}

private final class Changes: Sendable {
    let count = Atomic<UInt64>(0)
}

@MainActor
private final class Panel: View {
    override init() {
        super.init()
        let model = Model()
        let changes = Changes()
        withObservationTracking {
            _ = model.value
        } onChange: {
            changes.count.store(1, ordering: .releasing)
        }
        model.value = 1
        precondition(changes.count.load(ordering: .acquiring) == 1)
        _ = JSObject.global.launched!()
        backgroundColor = Color(0.24, 0.39, 0.47, 1)
        let button = Button(title: "Ready")
        button.frame = Rect(x: 12, y: 12, width: 120, height: 40)
        addSubview(button)
    }

    isolated deinit {}
}
