import Nucleus
import Observation

@main
struct Counter: App {
    var body: some Scene {
        WindowGroup("Counter") { CounterView.checkedRoot() }
    }
}

@MainActor
@Observable
private final class CounterModel {
    var count = 0
    var unrelated = false
}

private final class CounterView: View {
    private let button = Button(title: "Count 0")
    private let field = TextField(string: "Public")
    private let model = CounterModel()
    private var needsRefresh = true
    private var detached = false

    // Exercise the external client's tracking and teardown before the
    // headless consumer can succeed, even without pointer input.
    static func checkedRoot() -> CounterView {
        let root = CounterView()
        weak var released: CounterView?
        weak var releasedModel: CounterModel?
        do {
            let child = CounterView()
            root.addSubview(child)
            released = child
            releasedModel = child.model
            child.model.unrelated.toggle()
            precondition(!child.needsRefresh)
            for value in 1...2 {
                child.model.count = value
                child.refresh()
                precondition(child.button.title == "Count \(value)")
            }
            child.removeFromSuperview()
            child.model.count = 3
            precondition(!child.needsRefresh)
        }
        precondition(released == nil && releasedModel == nil)
        return root
    }

    override init() {
        super.init()
        addSubview(button)
        addSubview(field)
        refresh()
        button.onPress { [weak self] _ in
            guard let self else { return }
            model.count += 1
            refresh()
        }
    }

    private func refresh() {
        guard needsRefresh else { return }
        needsRefresh = false
        let count = withObservationTracking {
            model.count
        } onChange: { [weak self] in
            // The main-actor model calls this synchronously before the write.
            MainActor.assumeIsolated {
                guard let self, !self.detached else { return }
                self.needsRefresh = true
            }
        }
        button.title = "Count \(count)"
        if count.isMultiple(of: 2) {
            field.stringValue = "Public"
            field.isSecure = false
        } else {
            field.isSecure = true
            field.stringValue = "Private sentinel"
        }
    }

    isolated deinit {}

    override func retainedHierarchyWillDetach() {
        detached = true
        super.retainedHierarchyWillDetach()
    }

    override func layout() {
        button.frame = Rect(x: 40, y: 40, width: 180, height: 48)
        field.frame = Rect(x: 40, y: 100, width: 240, height: 48)
    }
}
