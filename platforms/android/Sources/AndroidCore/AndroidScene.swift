internal import AndroidC
package import AndroidPresentation
package import NucleusUI
internal import NucleusPresentation
internal import RenderModel

package struct AndroidRegistration: Sendable {
    package typealias Probe = @MainActor @Sendable (View?, TextField?) -> (Int64, UInt64, Bool)
    let entry: @MainActor @Sendable () -> Void
    let probe: Probe?
    let composer: WindowComposer?

    /// Graphite draws the application's frames unless `composer` does.
    package init(
        _ entry: @escaping @MainActor @Sendable () -> Void, probe: Probe? = nil,
        composer: WindowComposer? = nil
    ) {
        self.entry = entry
        self.probe = probe
        self.composer = composer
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

    func start(_ channel: AndroidRenderChannel, filesDirectory: String?) -> Bool {
        guard !closed else { return false }
        guard !launched else { return application != nil }
        guard let registration = channel.registration else { return false }
        launched = true
        guard Self.mainQueue == 1 else { return false }
        do {
            let host = try AndroidApplication(
                entry: registration.entry, resources: channel.resources,
                images: channel.images,
                filesDirectory: filesDirectory
            ) {
                [weak channel] in channel?.requestFrame()
            }
            guard !closed else {
                host.close()
                return false
            }
            application = host
            return true
        } catch {
            return false
        }
    }

    func trimMemory() { application?.trimMemory() }

    func receiveTouch(_ event: TouchEvent) {
        application?.touch(
            action: event.action, pointer: event.pointer_id, tool: event.tool_type,
            x: event.x, y: event.y, pressure: event.pressure, time: event.event_time_nanos)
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
