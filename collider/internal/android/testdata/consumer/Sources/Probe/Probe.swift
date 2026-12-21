import Nucleus

#if canImport(AndroidCore) || canImport(AndroidJNI) || canImport(Renderer) || canImport(SwiftJava)
#error("implementation modules must stay private")
#endif

@main
struct Probe: App {
    var body: some Scene {
        WindowGroup("SDK Consumer") {
            SwitchRoot()
        }
    }
}

private final class SwitchRoot: Control {
    private let detail = View()

    override init() {
        super.init()
        backgroundColor = Color(0.1, 0.3, 0.7, 1)
        detail.backgroundColor = Color(0.7, 0.3, 0.1, 1)
        onPrimaryAction { [weak self] _ in
            guard let self else { return }
            addSubview(detail)
            detail.frame = bounds
        }
    }

    override func layout() {
        detail.frame = bounds
    }
}
