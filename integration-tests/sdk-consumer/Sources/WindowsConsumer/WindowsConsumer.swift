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
        if CommandLine.arguments.contains("--layout-check") {
            let label = Label(title)
            precondition(label.text == title)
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
