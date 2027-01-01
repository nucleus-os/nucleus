#if !arch(wasm32)
import GPUViewScenes
#endif
internal import BitmeadowGPUView
import BitmeadowUI
import Observation
import Synchronization

private func require(_ condition: Bool, line: Int = #line) {
    if !condition {
        print("Observation check failed at line", line)
        fatalError("Observation failure")
    }
}

@MainActor @Observable
private final class Model {
    var selected = false
    var unrelated = 0
}

@MainActor
private final class Swatch: View, ViewPropertyUpdating {
    let model = Model()
    private let count = Atomic<Int32>(0)
    var updates: Int32 { count.load(ordering: .relaxed) }
    var selected = false

    func updateProperties() {
        count.wrappingAdd(1, ordering: .relaxed)
        selected = model.selected
        setNeedsDisplay()
    }

    override func draw(in context: GraphicsContext) {
        context.fillColor = selected ? Color(0, 1, 0, 1) : Color(1, 0, 0, 1)
        context.fill(bounds)
    }
}

/// The native window and the external Web client share the same view tree,
/// observations, interaction handlers and GPU renderer.
@MainActor
final class InteractionPanel: View {
    private let swatch = Swatch()
    let button = Button(title: "Select")
    let editor = TextField()
    let paste = Button(title: "Paste")
    let replace = Button(title: "Replace")
    let gpu = GPUView<FillRenderer>(shaders: FillRenderer.shaders) { try FillRenderer(device: &$0) }
    var checked = false

    override init() {
        super.init()
        backgroundColor = Color(1, 1, 1, 1)
        editor.accessibilityLabel = "Title"
        button.onPress { [weak self] _ in
            guard let self else { return }
            swatch.model.selected.toggle()
            button.accessibilityLabel = swatch.model.selected ? "Clear" : "Select"
            gpu.setNeedsDraw()
        }
        editor.onChange = { [weak self] _ in
            guard let self else { return }
            editor.accessibilityLabel = "Title " + editor.stringValue
        }
        paste.onPress { [weak editor] _ in
            Task { _ = await editor?.paste() }
        }
        replace.onPress { [weak self] _ in
            guard let self, let window else { return }
            window.setContentView(uiContext.construct { InteractionPanel() })
        }
        gpu.update = { [weak swatch] _ in
            GPUViewUpdate(swatch?.model.selected == true ? .red : .green, continues: false)
        }
        for view in [swatch, button, editor, gpu, paste, replace] as [View] { addSubview(view) }
    }

    override func layout() {
        swatch.frame = Rect(x: 8, y: 8, width: 64, height: 64)
        gpu.frame = Rect(x: bounds.width - 72, y: 8, width: 64, height: 64)
        button.frame = Rect(x: bounds.width - 272, y: 12, width: 110, height: 36)
        editor.frame = Rect(x: 8, y: 88, width: 140, height: 36)
        paste.frame = Rect(x: 156, y: 88, width: 80, height: 36)
        replace.frame = Rect(x: 244, y: 88, width: 102, height: 36)
        if !checked {
            checked = true
            checkObservation()
        }
    }

    private func checkObservation() {
        weak var released: Swatch?
        weak var model: Model?
        do {
            let view = uiContext.construct { Swatch() }
            addSubview(view)
            released = view
            model = view.model
            view.updatePropertiesIfNeeded()
            view.model.unrelated += 1
            view.updatePropertiesIfNeeded()
            require(view.updates == 1)
            for update in Int32(2)...3 {
                view.model.selected.toggle()
                view.updatePropertiesIfNeeded()
                require(view.updates == update)
            }
            view.removeFromSuperview()
            view.model.selected.toggle()
            require(view.updates == 3)
        }
        require(released == nil && model == nil)
        let word = Atomic<UInt64>(UInt64(UInt32.max))
        let next = UInt64(UInt32.max) + 1
        require(!word.compareExchange(expected: 0, desired: next, ordering: .relaxed).exchanged)
        require(
            word.compareExchange(expected: next - 1, desired: next, ordering: .relaxed).exchanged)
        require(word.load(ordering: .relaxed) == next)
    }
}
