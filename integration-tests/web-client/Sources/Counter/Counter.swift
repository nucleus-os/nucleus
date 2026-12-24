import Nucleus
import Observation
import Synchronization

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

// The overlapping fills must fade as one painted view, like a scroll thumb.
private final class OpacityProbe: View {
    isolated deinit {}

    override func draw(in context: GraphicsContext) {
        context.fill(bounds, with: .color(Color(1, 1, 1, 1)))
        context.fill(Rect(x: 16, y: 0, width: 16, height: 16), with: .color(Color(1, 1, 1, 1)))
    }
}

private final class CounterView: View {
    private let probe = OpacityProbe()
    private let seam = OpacityProbe()
    private let button = Button(title: "Count 0")
    private let field = TextField(string: "Public")
    private let model = CounterModel()
    private let updates = Atomic<UInt32>(0)

    // Exercise the SDK's tracking and teardown before the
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
            LayoutScheduler.run(roots: [root])
            child.model.unrelated.toggle()
            child.updatePropertiesIfNeeded()
            precondition(child.updates.load(ordering: .relaxed) == 1)
            for value in 1...2 {
                child.model.count = value
                child.updatePropertiesIfNeeded()
                precondition(child.button.title == "Count \(value)")
                precondition(child.updates.load(ordering: .relaxed) == UInt32(value + 1))
            }
            // Exercise both halves of a 64-bit value on wasm32, including
            // the failed compare that must leave the original intact.
            let revision = Atomic<UInt64>(1 << 32)
            let latest = (UInt64(1) << 32) | UInt64(child.updates.load(ordering: .relaxed))
            let stale = revision.compareExchange(expected: 0, desired: latest, ordering: .relaxed)
            precondition(!stale.exchanged && stale.original == 1 << 32)
            let commit = revision.compareExchange(
                expected: stale.original, desired: latest, ordering: .relaxed)
            precondition(commit.exchanged && revision.load(ordering: .relaxed) == latest)
            child.removeFromSuperview()
            child.model.count = 3
            LayoutScheduler.run(roots: [root])
            precondition(child.updates.load(ordering: .relaxed) == 3)
        }
        precondition(released == nil && releasedModel == nil)
        return root
    }

    override init() {
        super.init()
        backgroundColor = Color(0, 0, 0, 1)
        probe.alphaValue = 0.5
        probe.addTracking(cursor: .grab)
        addSubview(probe)
        seam.alphaValue = 0.5
        addSubview(seam)
        addSubview(button)
        addSubview(field)
        button.onPress { [model] _ in model.count += 1 }
    }

    override func updateProperties() {
        updates.add(1, ordering: .relaxed)
        let count = model.count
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

    override func layout() {
        probe.frame = Rect(x: 8, y: 8, width: 32, height: 16)
        seam.frame = Rect(x: 1896, y: 8, width: 32, height: 16)
        button.frame = Rect(x: 40, y: 40, width: 180, height: 48)
        field.frame = Rect(x: 40, y: 100, width: 240, height: 48)
    }
}
