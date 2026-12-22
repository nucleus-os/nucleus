// An ordinary `@main` application that the Windows host gate starts under
// Proton. It reports, once per line on standard output, what a real
// application can observe of its presentation: the frames it was asked to
// draw, its window's size, the scale its window renders at, whether its
// main-actor code runs on the main thread, and the presses its button
// receives. Its marker moves back and forth a pixel a frame, nearly the
// background's brightness, so nothing flashes on a display someone watches.
//
// An argument names a check of the host that the fixture runs on itself;
// see SelfCheck. `--direct3d12` draws and presents through Direct3D 12
// instead of Vulkan, and changes nothing else. `--frame-timing` measures
// both instead; see FrameTiming.

import Foundation
import GPUViewScenes
import Nucleus
import NucleusApp
import NucleusGPUView
import NucleusSynchronization
import WindowsHost
import WindowsPresentation

let windowTitle = "Nucleus on Windows"

@main
enum FixtureEntry {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--frame-timing") { FrameTiming.launchEach() }
        let retained = CommandLine.arguments.contains("--retained-check")
        let path: WindowsGraphicsPath =
            CommandLine.arguments.contains("--direct3d12") ? .direct3D12 : .vulkan
        let recovering =
            CommandLine.arguments.contains("--recovery-check") || GPUViewCheck.isRequested
        var probe = WindowsFrameProbe()
        if retained {
            probe.beforeRecording = SubmissionCheck.beforeRecording
            probe.accepted = SubmissionCheck.record
        } else if recovering {
            probe.losesDevice = RecoveryCheck.takeLoss
            probe.accepted = RecoveryCheck.record
        } else if FrameTiming.measures {
            probe = FrameTiming.probe
        }
        let fallback = CommandLine.arguments.contains("--fallback-check")
        let preferred = CommandLine.arguments.contains("--prefer-direct3d12")
        let missing = CommandLine.arguments.contains("--missing-check")
        let required = CommandLine.arguments.contains("--required-check")
        let attempts = Lock<[WindowsGraphicsPath]>([])
        if retained || recovering || FrameTiming.measures || path != .vulkan || fallback
            || preferred
            || missing || required
        {
            let request: WindowsGraphicsRequest
            probe.attempting = { candidate in attempts.withLock { $0.append(candidate) } }
            if preferred || fallback || missing {
                request = .automatic(preferences: [.direct3D12, .direct3D12])
                probe.admit = { candidate in !fallback || candidate != .direct3D12 }
                probe.selected = { selected in
                    precondition(selected == (preferred ? .direct3D12 : .vulkan))
                    let expected: [WindowsGraphicsPath] =
                        preferred ? [.direct3D12] : [.direct3D12, .vulkan]
                    precondition(attempts.withLock { $0 } == expected)
                }
            } else if required {
                request = .required(.direct3D12)
                probe.selected = { _ in fatalError("a missing required path must fail launch") }
            } else {
                request = .required(path)
                probe.selected = { precondition($0 == path) }
            }
            guard let host = WindowsApplicationAssembly.makeHost(graphics: request, probe: probe)
            else { exit(1) }
            NucleusAppRuntime.installHost(host)
        }
        WindowsHostFixtureApp.main()
        if required { precondition(attempts.withLock { $0 } == [.direct3D12]) }
        SelfCheck.verifyExit()
    }
}

struct WindowsHostFixtureApp: App {
    var body: some Scene {
        WindowGroup(windowTitle) {
            FixtureRootView()
        }
    }
}

@MainActor
final class FixtureRootView: View {
    private let marker = View()
    private let title = Label(windowTitle)
    private let button = Button(title: "Press")
    private let field = TextField()
    /// Takes plain text dropped from other applications.
    private let dropZone = View()
    /// Scrolls content taller than itself.
    private let scrollView = ScrollView()
    private let check = SelfCheck.requested()
    /// A view the application draws itself, for its own check alone.
    private let gpuCheck = GPUViewCheck.isRequested ? GPUViewCheck() : nil
    private var frames = 0
    private var presses = 0

    override init() {
        super.init()
        backgroundColor = Color(0.12, 0.14, 0.18, 1)
        marker.backgroundColor = Color(0.22, 0.26, 0.34, 1)
        title.textColor = Color(0.9, 0.92, 0.95, 1)
        title.fontSize = 28
        button.onPress { [weak self] _ in
            guard let self else { return }
            presses += 1
            report("press \(presses)")
            check?.buttonPressed(field: field)
        }
        addSubview(marker)
        addSubview(title)
        addSubview(button)
        addSubview(field)
        dropZone.backgroundColor = Color(0.18, 0.2, 0.26, 1)
        dropZone.setDropDestination(
            DropDestinationConfiguration(
                acceptedContentTypes: ["text/plain;charset=utf-8"],
                proposal: { _ in
                    DragDropProposal(contentType: "text/plain;charset=utf-8", operation: .copy)
                },
                perform: { [weak self] _, payload in
                    let text = String(decoding: payload.data, as: UTF8.self)
                    report("dropped \(String(reflecting: text))")
                    self?.check?.dropped(text)
                    return true
                }))
        addSubview(dropZone)
        let content = View()
        content.backgroundColor = Color(0.16, 0.18, 0.24, 1)
        content.frame = Rect(x: 0, y: 0, width: 240, height: 1000)
        if FrameTiming.measures { FrameTiming.fill(content) }
        scrollView.documentView = content
        addSubview(scrollView)
        if let gpuCheck { addSubview(gpuCheck.view) }
        requestFrames { [weak self] time in
            self?.frameDidArrive(at: time)
        }
    }

    override func layout() {
        super.layout()
        // Back and forth a pixel a frame, so the marker never jumps.
        let phase = frames % 128
        let offset = phase < 64 ? phase : 128 - phase
        marker.frame = Rect(x: 16 + Double(offset), y: 96, width: 64, height: 64)
        title.frame = Rect(x: 16, y: 16, width: max(0, bounds.size.width - 32), height: 40)
        button.frame = Rect(x: 16, y: 176, width: 120, height: 36)
        gpuCheck?.view.frame = Rect(x: 160, y: 96, width: 64, height: 64)
        field.frame = Rect(x: 16, y: 228, width: 240, height: 28)
        dropZone.frame = Rect(x: 16, y: 272, width: 240, height: 64)
        scrollView.frame =
            FrameTiming.measures
            ? Rect(
                x: 280, y: 96, width: max(0, bounds.size.width - 296),
                height: max(0, bounds.size.height - 112))
            : Rect(x: 280, y: 96, width: 240, height: 240)
    }

    private func frameDidArrive(at time: FrameTime) {
        frames += 1
        // Moving content keeps frames coming, as an animating app would.
        setNeedsLayout()
        if FrameTiming.measures {
            FrameTiming.frameArrived(scrollView, frame: frames)
            return
        }
        let size = bounds.size
        let scale = Double(window?.surfaceAssociation?.transform.backingScaleFactor.value ?? 0)
        let thread = Thread.isMainThread ? "main" : "worker"
        report(
            "frame \(frames) size \(Int(size.width))x\(Int(size.height)) scale \(scale) thread \(thread)"
        )
        check?.frameArrived(
            marker: marker, time: time, size: size, scale: scale, button: button.frame,
            field: field, dropZone: dropZone.frame, scrollView: scrollView, gpuCheck: gpuCheck)
    }
}

/// One line on standard output, unbuffered, so the harness reads each line
/// as it happens.
func report(_ line: String) {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}
