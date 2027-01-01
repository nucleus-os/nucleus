import BitmeadowApp
import BitmeadowTypography
import BitmeadowUI
import TextBackend
import UIKit
import UIKitHost
#if targetEnvironment(simulator)
import Layers
import SkiaGraphiteBridge
#else
import BitmeadowPresentation
#endif

private final class ProbeRoot: View {
    var page: InteractionPage?
    let mark = View()
}

private struct ProbeApp: App {
    var body: some Scene {
        WindowGroup("Mobile") {
            #if !targetEnvironment(simulator)
            if TouchRun.selected { return TouchRun() as View }
            if let workload = DeviceRun.selected { return DeviceRun(workload) as View }
            #endif
            let root = ProbeRoot()
            root.backgroundColor = Color(0.12, 0.14, 0.18, 1)
            let mark = root.mark
            mark.backgroundColor = Color(0.2, 0.6, 0.8, 1)
            mark.frame = Rect(x: 40, y: 100, width: 32, height: 32)
            root.addSubview(mark)
            return root
        }
    }
}

@main
final class MobileProbe: UIResponder, UIKitApplication {
    var host: UIKitHost?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        do {
            let host = try UIKitHost()
            try verifyFonts()
            try BitmeadowAppRuntime.register(ProbeApp.self, on: host)
            self.host = host
            #if targetEnvironment(simulator)
            if CommandLine.arguments.contains("--interaction") {
                host.onActive = { [weak self] connection in
                    self?.host?.onActive = nil
                    Task { @MainActor in
                        do {
                            try await checkInteraction(connection)
                            self?.report("passed interaction")
                        } catch { self?.report("failed interaction \(error)") }
                    }
                }
                return true
            }
            if CommandLine.arguments.contains("--sessions")
                || CommandLine.arguments.contains("--restore")
            {
                let check = SessionCheck(restoring: CommandLine.arguments.contains("--restore"))
                host.onActive = { [weak self] connection in
                    guard let self else { return }
                    check.active(connection, host: self)
                }
                return true
            }
            host.onActive = { [weak self] connection in
                guard let self else { return }
                do {
                    try record(connection)
                } catch { report("failed \(error)") }
            }
            #else
            if TouchRun.selected {
                host.onActive = { connection in
                    (connection.window.contentView as? TouchRun)?.activate(connection)
                }
                return true
            }
            if DeviceRun.selected != nil {
                host.onActive = { connection in
                    (connection.window.contentView as? DeviceRun)?.start(connection)
                }
                return true
            }
            host.onActive = { [weak self] connection in
                guard let self else { return }
                activation += 1
                let cycle = activation
                finished = false
                retired.removeAll()
                shown.removeAll()
                untimed.removeAll()
                let windowID = connection.id
                WindowFrameProbe.capture = { [weak self] window, _ in
                    guard window == windowID else { return nil }
                    return WindowFrameProbe { [weak self] id, event in
                        Task { @MainActor in
                            guard let self, self.activation == cycle else { return }
                            self.receive(id, event)
                        }
                    }
                }
                if let root = connection.window.contentView as? ProbeRoot {
                    if root.page == nil {
                        let page = connection.scene.uiContext.construct {
                            InteractionPage(root: root)
                        }
                        page.bind(connection)
                        root.page = page
                        if CommandLine.arguments.contains("--focus") {
                            WindowFrameProbe.capture = nil
                            self.host?.onActive = nil
                            Task { @MainActor in
                                do {
                                    try await Task.sleep(for: .seconds(1))
                                    try await page.checkRefocus(connection)
                                    self.report("passed refocus edits=3")
                                    exit(0)
                                } catch {
                                    self.report("failed refocus \(error)")
                                    exit(1)
                                }
                            }
                            return
                        }
                    } else {
                        // Returning from the switcher can leave the surface unchanged.
                        // Give the probe a real edit before requiring another drawable.
                        root.mark.backgroundColor =
                            cycle.isMultiple(of: 2)
                            ? Color(0.2, 0.8, 0.4, 1) : Color(0.2, 0.6, 0.8, 1)
                    }
                }
                Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .seconds(10)) } catch { return }
                    guard let self, self.activation == cycle, !self.finished else { return }
                    if !self.retired.isDisjoint(with: self.untimed) {
                        self.finish("unconfirmed retired drawable without presentation time")
                    } else {
                        self.finish("failed no confirmed drawable before timeout")
                    }
                }
            }
            #endif
            return true
        } catch {
            report("failed \(error)")
            return false
        }
    }

    private func verifyFonts() throws {
        let system = TextSystem()
        guard SkiaTextLayoutBackend.install(in: system) else { throw Failure("font backend") }
        let regular = Font.systemFont(ofSize: 17).resolvedDescriptor(in: system)
        let bold = Font.systemFont(ofSize: 17, weight: .bold).resolvedDescriptor(in: system)
        let italic = Font.systemFont(ofSize: 17, slant: .italic).resolvedDescriptor(in: system)
        let narrow = Font.systemFont(ofSize: 17, width: .condensed).resolvedDescriptor(in: system)
        func width(_ second: TextStyle) -> Double {
            let sample = "MMMMMMMM"
            let text = AttributedText(runs: [
                TextRun(text: sample, font: .systemFont(ofSize: 17)),
                TextRun(text: sample, style: second),
            ])
            return system.layout(text, containerWidth: nil, paragraphStyle: ParagraphStyle())
                .usedRect.width
        }
        let standard = width(TextStyle(font: .systemFont(ofSize: 17)))
        guard regular.familyName == UIFont.systemFont(ofSize: 17).familyName,
            bold.weight > regular.weight, italic.postScriptName != regular.postScriptName,
            narrow.width == .condensed,
            width(TextStyle(font: .systemFont(ofSize: 17, width: .condensed))) < standard,
            width(TextStyle(font: .systemFont(ofSize: 17), letterSpacing: 2)) > standard
        else { throw Failure("system font variants") }
    }

    func application(
        _ application: UIApplication, configurationForConnecting session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = UIKitSceneDelegate.self
        return configuration
    }

    func report(_ message: String) {
        print("MobileProbe \(message)")
        unsafe fflush(stdout)
        #if targetEnvironment(simulator)
        exit(message.hasPrefix("passed ") ? 0 : 1)
        #endif
    }

    #if targetEnvironment(simulator)
    private var firstScene: WindowScene?
    private var backgrounded = false

    private func signal(_ state: String) {
        print("MobileProbe \(state)")
        unsafe fflush(stdout)
    }
    /// Verify painting in isolation. A raster surface cannot establish
    /// that an entire scene was composed or presented.
    private func checkRaster() throws {
        let surface = unsafe bitmeadow.skia.makeRasterSurface(2, 2)
        guard unsafe surface.isValid() else { throw Failure("raster surface") }
        var blue = bitmeadow.skia.Color()
        blue.b = 1
        blue.a = 1
        unsafe surface.getCanvas().clear(blue)
        var pixels = [UInt8](repeating: 0, count: 16)
        var span = pixels.mutableSpan
        guard unsafe surface.readPixelsRGBA(&span, 8),
            pixels == Array(repeating: [UInt8(0), 0, 255, 255], count: 4).flatMap({ $0 })
        else { throw Failure("raster readback") }
    }

    private func record(_ connection: UIKitConnection) throws {
        let scene = connection.scene
        guard scene.activationState == .active, !connection.obscured,
            scene.keyWindow === connection.window,
            connection.window.frame.width > 0,
            let mark = connection.window.contentView?.subviews.first,
            let sink = scene.visualContext.commitSink as? InMemoryCommitSink
        else { throw Failure("scene attachment") }
        let step = firstScene == nil ? 1 : 2
        if step == 1 {
            signal("bounds=\(connection.window.frame.width)x\(connection.window.frame.height)")
        }
        if step == 2 {
            guard firstScene === scene, backgrounded, mark.frame.x == 60 else {
                throw Failure("resume identity")
            }
        }
        do {
            let before = sink.transactions.count
            mark.frame = Rect(x: Double(step * 60), y: 100, width: 32, height: 32)
            let frame = try scene.runFrame(
                FrameTime(targetPresentationNanoseconds: UInt64(step) * 16_666_667))
            guard frame.published.hasVisualContent, sink.transactions.count > before,
                scene.hitTest(at: Point(x: mark.frame.x + 8, y: 108))?.view === mark
            else { throw Failure("scene publication \(step)") }
            if step == 1 {
                firstScene = scene
                scene.onActivationChange = { [weak self, weak scene, weak connection] state in
                    guard state == .background, scene?.keyWindow == nil else { return }
                    guard connection?.obscured == true else {
                        self?.report("failed snapshot protection")
                        return
                    }
                    self?.backgrounded = true
                    self?.signal("background")
                }
                signal("active")
                return
            }
        }
        let callback = mark.requestFrames { _ in connection.disconnect() }
        defer { callback.cancel() }
        do {
            _ = try scene.runFrame(FrameTime(targetPresentationNanoseconds: 50_000_001))
            throw Failure("published after disconnect")
        } catch is UIError {
            connection.transition(to: .active)
            guard scene.activationState == .disconnected else { throw Failure("stale activation") }
        }
        try checkRaster()
        report("passed recorded=2 resumed=1 presentation=unmeasured")
    }
    #else
    private var activation = 0
    private var retired = Set<WindowFrameProbe.ID>()
    private var untimed = Set<WindowFrameProbe.ID>()
    private var shown: [WindowFrameProbe.ID: UInt64] = [:]
    private var finished = false

    private func receive(_ id: WindowFrameProbe.ID, _ event: WindowFrameProbe.Event) {
        guard !finished else { return }
        switch event {
        case .retired(_, let success, _):
            guard success else { finish("failed Metal commit"); return }
            retired.insert(id)
        case .presented(let info):
            if info.source == .drawable && info.time > 0 { shown[id] = info.time }
        case .untimed: untimed.insert(id)
        case .discarded, .cancelled:
            retired.remove(id)
        case .submitted: break
        }
        if retired.contains(id), let time = shown[id] { finish("passed presentation=\(time)") }
    }

    private func finish(_ result: String) {
        finished = true
        WindowFrameProbe.capture = nil
        report("\(result) activation=\(activation)")
    }
    #endif
}

struct Failure: Error {
    let operation: String
    init(_ operation: String) { self.operation = operation }
}
