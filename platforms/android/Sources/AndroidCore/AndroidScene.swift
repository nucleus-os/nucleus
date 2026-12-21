internal import AndroidC
internal import AndroidPresentation
internal import NucleusApp
internal import NucleusUI
internal import NucleusPresentation
internal import RenderModel

private struct ReferenceApplication: App {
    var body: some Scene {
        WindowGroup("Cape Solis") { CapeGuide() }
    }
}

/// The UI looper owns the application across surface changes. Dispatch
/// owns its main descriptor for the process, independent of any one view.
@MainActor
final class AndroidScene {
    private nonisolated static let mainQueue = nucleus_android_install_main_queue()
    private(set) var application: AndroidApplication?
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
        scale: Double, insets: SceneInsets, settled: UInt64?
    ) -> ScenePublication? {
        do {
            return try application?.frame(
                target, generation: generation, width: width, height: height,
                scale: scale, insets: insets, settled: settled)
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
