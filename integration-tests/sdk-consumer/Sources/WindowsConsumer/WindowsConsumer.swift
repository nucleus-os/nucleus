#if os(Windows)
import Dispatch
import Foundation
import Nucleus
import NucleusGPUView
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
        let viewport = GPUView(shaders: GPUViewShaders(containers: [:])) { _ in ClearRenderer() }
        viewport.frame = Rect(x: 0, y: 40, width: 64, height: 64)
        viewport.update = { _ in GPUViewUpdate((), continues: false) }
        viewport.didSubmit = { _ in
            Self.hasDrawn = true
            Self.settled.signal()
        }
        viewport.stateDidChange = { state in
            guard case .failed(let error) = state else { return }
            print("the view failed: \(error)")
            Self.settled.signal()
        }
        addSubview(viewport)
    }

    static var hasDrawn = false
    /// Signaled once the view drew or failed.
    nonisolated static let settled = DispatchSemaphore(value: 0)
}

/// Draws a view's image without a shader.
private struct ClearRenderer: GPUViewRenderer, ~Copyable {
    final class Targets {
        let size: GPUViewSize
        init(size: GPUViewSize) { self.size = size }
    }

    func makeTargets(size: GPUViewSize, device: inout GPUViewDevice) throws -> Targets {
        Targets(size: size)
    }

    func draw(
        _ content: Void, targets: Targets, output: borrowing GPUTexture,
        device: inout GPUViewDevice
    ) throws {
        let pass = RenderPassDescriptor(
            width: targets.size.width, height: targets.size.height,
            colors: [ColorAttachment(output.handle, load: .clear(SIMD4(0.1, 0.1, 0.1, 1)))])
        device.frame { frame in frame.render("clear", pass) { _ in } }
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
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString)
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        func set(_ key: String, _ value: String) {
            let installed = key.withCString(encodedAs: UTF16.self) { name in
                value.withCString(encodedAs: UTF16.self) { SetEnvironmentVariableW(name, $0) }
            }
            precondition(installed)
        }
        set("NUCLEUS_LAUNCH_DIRECTORY", directory.path)
        set("NUCLEUS_LAUNCH_CAPTURE", "1")
        let presented = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            while true {
                let window = title.withCString(encodedAs: UTF16.self) { FindWindowW(nil, $0) }
                if let window, IsWindowVisible(window) {
                    let result = directory.appendingPathComponent("result")
                    guard FileManager.default.fileExists(atPath: result.path) else {
                        Sleep(20)
                        continue
                    }
                    let report = try! String(contentsOf: result, encoding: .utf8)
                    precondition(report == "presented", report)
                    let data = try! Data(contentsOf: directory.appendingPathComponent("bgra"))
                    let end = data.firstIndex(of: 10)!
                    let size = String(decoding: data[..<end], as: UTF8.self)
                        .split(separator: " ").compactMap { Int($0) }
                    precondition(size.count == 2 && size[0] > 0 && size[1] > 0)
                    precondition(data.count - end - 1 == size[0] * size[1] * 4)
                    precondition(Content.settled.wait(timeout: .now() + 30) == .success)
                    presented.signal()
                    precondition(PostMessageW(window, UINT(WM_CLOSE), 0, 0))
                    return
                }
                Sleep(20)
            }
        }
        Sample.main(windowsGraphics: graphics)
        precondition(presented.wait(timeout: .now()) == .success)
        // The Vulkan run has no Direct3D 12 for the application to draw with.
        precondition(Content.hasDrawn == (CommandLine.arguments.dropFirst().first != "vulkan"))
        precondition(title.withCString(encodedAs: UTF16.self) { FindWindowW(nil, $0) } == nil)
    }
}
#endif
