internal import AndroidC
internal import AndroidPresentation
internal import NucleusApp
internal import NucleusUI
internal import NucleusPresentation
internal import RenderModel

private struct ReferenceApplication: App {
    var body: some Scene {
        WindowGroup("Android") { ReferenceView() }
    }
}

private final class ReferenceView: View {
    private var selected = false

    override init() {
        super.init()
        backgroundColor = Color(0, 1, 0, 1)
    }

    override func handleEvent(_ event: Event) -> EventHandling {
        switch event.type {
        case .pointerDown, .pointerDragged: return .handled
        case .pointerUp:
            selected.toggle()
            backgroundColor = selected ? Color(0, 0, 1, 1) : Color(0, 1, 0, 1)
            return .handled
        default: return super.handleEvent(event)
        }
    }
}

/// The UI looper owns the application across surface changes. Dispatch
/// owns its main descriptor for the process, independent of any one view.
@MainActor
final class AndroidScene {
    private nonisolated static let mainQueue = nucleus_android_install_main_queue()
    private var application: AndroidApplication?
    private var launched = false
    private var closed = false

    nonisolated init() {}

    func start(_ channel: AndroidRenderChannel) {
        guard !launched, !closed else { return }
        launched = true
        precondition(Self.mainQueue == 1)
        let uiThread = nucleus_android_current_thread_id()
        Task { @MainActor [weak self, channel] in
            precondition(nucleus_android_current_thread_id() == uiThread)
            guard let self, !closed else { return }
            do {
                application = try AndroidApplication(
                    ReferenceApplication.self, resources: channel.resources
                ) { [weak channel] in
                    channel?.requestFrame()
                }
                channel.requestFrame()
            } catch {
                preconditionFailure("Android application launch failed: \(error)")
            }
        }
    }

    func receiveTouch(_ event: TouchEvent) {
        application?.touch(
            action: event.action, x: event.x, y: event.y, time: event.event_time_nanos)
    }

    func frame(
        _ target: FrameTarget, generation: Int64, width: Int32, height: Int32,
        settled: UInt64?
    ) -> ScenePublication? {
        do {
            return try application?.frame(
                target, generation: generation, width: width, height: height,
                settled: settled)
        } catch {
            preconditionFailure("Android frame failed: \(error)")
        }
    }

    func close() {
        closed = true
        application?.close()
        application = nil
    }
}
