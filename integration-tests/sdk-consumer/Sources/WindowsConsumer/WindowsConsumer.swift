#if os(Windows)
import Dispatch
import Nucleus
import WinSDK

private let title = "Windows SDK consumer"

private struct Sample: App {
    var body: some Scene {
        WindowGroup(title) { Content() }
    }
}

@MainActor
private final class Content: View {
    override init() {
        super.init()
        addArrangedSubview(Label(title))
    }
}

/// The host shows a window only after presenting it. Close that window
/// through Win32 and require the application to return normally.
@main
enum WindowsConsumer {
    @MainActor static func main() {
        // This self-check runs unattended, including on hosted Windows.
        // A crash must report an exit status instead of showing a dialog.
        _ = SetErrorMode(UINT(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX))
        if CommandLine.arguments.contains("--layout-check") {
            print("Windows SDK layout check started")
            let scene = WindowScene(inMemoryWindows: [])
            scene.uiContext.construct {
                let label = Label(title)
                precondition(label.text == title)
                let row = View(flow: .row, gap: 4)
                let cell = View()
                cell.layoutStyle = LayoutStyle(width: .percent(0.5), height: .points(16))
                row.addArrangedSubview(cell)
                row.arrange(in: Rect(x: 0, y: 0, width: 100, height: 40))
                precondition(cell.layoutResult?.frame.size.width == 50)
            }
            print("Windows SDK layout check passed")
            return
        }
        let graphics: WindowsGraphicsRequest
        if let argument = CommandLine.arguments.dropFirst().first {
            guard let path = WindowsGraphicsPath(rawValue: argument) else {
                fatalError("unknown graphics path: \(argument)")
            }
            graphics = .required(path)
        } else {
            graphics = .automatic()
        }
        let presented = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            while true {
                let window = title.withCString(encodedAs: UTF16.self) { FindWindowW(nil, $0) }
                if let window, IsWindowVisible(window) {
                    presented.signal()
                    precondition(PostMessageW(window, UINT(WM_CLOSE), 0, 0))
                    return
                }
                Sleep(20)
            }
        }
        Sample.main(windowsGraphics: graphics)
        precondition(presented.wait(timeout: .now()) == .success)
        precondition(title.withCString(encodedAs: UTF16.self) { FindWindowW(nil, $0) } == nil)
    }
}
#endif
