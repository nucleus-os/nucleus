import Darwin
import Nucleus
import NucleusFoundation

@main
struct MobileClient: App {
    var body: some Scene {
        WindowGroup("SDK client") {
            ClientView()
        }
    }
}

final class ClientView: View {
    private let marker = View()
    private var selected = false
    private var checked = false
    private var request: FrameRequest?

    override init() {
        super.init()
        backgroundColor = Color(0.09, 0.12, 0.19, 1)
        marker.backgroundColor = Color(0.16, 0.68, 0.98, 1)
        addSubview(marker)
    }

    override func layout() {
        let size = min(bounds.width, bounds.height) / 3
        marker.frame = Rect(
            x: (bounds.width - size) / 2, y: (bounds.height - size) / 2,
            width: size, height: size)
        guard size > 0, !checked, CommandLine.arguments.contains("--check-sdk") else { return }
        checked = true
        print("SDK client layout \(bounds.width)x\(bounds.height)")
        #if targetEnvironment(simulator)
        print("SDK client passed layout")
        exit(0)
        #else
        var frames = 0
        request = requestFrames { [weak self] _ in
            guard let self else { return }
            frames += 1
            if frames == 1 {
                marker.backgroundColor = Color(0.16, 0.89, 0.53, 1)
            } else if frames == 30 {
                print("SDK client passed frames")
                exit(0)
            }
        }
        #endif
    }

    override func handleEvent(_ event: Event) -> EventHandling {
        if event.type == .touchDown {
            selected.toggle()
            marker.backgroundColor =
                selected ? Color(0.16, 0.89, 0.53, 1) : Color(0.16, 0.68, 0.98, 1)
        }
        return .handled
    }
}
