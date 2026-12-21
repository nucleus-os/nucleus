internal import AndroidC
internal import AndroidPresentation
package import NucleusApp
package import NucleusUI
internal import NucleusPresentation
internal import RenderModel

internal import NucleusSynchronization

package struct AndroidRegistration: Sendable {
    package typealias Probe = @MainActor @Sendable (View?, TextField?) -> (Int64, UInt64, Bool)
    let resolve: @MainActor @Sendable () -> any App.Type
    let probe: Probe?

    package init(_ resolve: @escaping @MainActor @Sendable () -> any App.Type, probe: Probe? = nil)
    {
        self.resolve = resolve
        self.probe = probe
    }

    private static let applications = Lock<[String: AndroidRegistration]>([:])

    package static func install(_ entries: [String: AndroidRegistration]) {
        applications.withLock {
            precondition(
                $0.isEmpty && !entries.isEmpty, "Missing or duplicate application registration")
            $0 = entries
        }
    }

    static func lookup(_ name: String) -> AndroidRegistration? {
        applications.withLock { $0[name] }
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
        guard !launched, !closed, let registration = channel.registration else { return }
        launched = true
        precondition(Self.mainQueue == 1)
        let uiThread = nucleus_android_current_thread_id()
        Task { @MainActor [weak self, channel] in
            precondition(nucleus_android_current_thread_id() == uiThread)
            guard let self, !closed else { return }
            do {
                application = try AndroidApplication(
                    registration.resolve(), resources: channel.resources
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
