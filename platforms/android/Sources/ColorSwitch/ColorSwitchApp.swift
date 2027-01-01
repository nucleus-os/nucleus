import Bitmeadow

@main
struct ColorSwitchApp: App {
    var body: some Scene {
        WindowGroup("Color Switch") { Swatch() }
    }
}

private final class Swatch: Control {
    private var selected = false

    override init() {
        super.init()
        accessibilityRole = .button
        backgroundColor = Color(0.1, 0.3, 0.7, 1)
        onPrimaryAction { [weak self] _ in
            guard let self else { return }
            selected.toggle()
            backgroundColor = selected ? Color(0.7, 0.3, 0.1, 1) : Color(0.1, 0.3, 0.7, 1)
        }
    }
}
