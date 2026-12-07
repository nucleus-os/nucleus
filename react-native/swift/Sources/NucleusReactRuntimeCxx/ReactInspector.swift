import CxxStdlib
import Foundation
package import NucleusReactRuntimeCxxBridge

/// A view's page in React Native DevTools: one page for the view's whole life,
/// which every runtime the view loads attaches to, so DevTools keeps the page
/// through a reload.
///
/// The page registers with Metro's inspector proxy through the development
/// server, which lists it for DevTools; `openDebugger` asks the server to open
/// DevTools on it.
@MainActor
package final class ReactInspector {
    /// Whether this build carries React Native's inspector and Hermes's
    /// debugger. Debug builds link the development build of React Native,
    /// which does; release builds link the one applications ship, which does
    /// not.
    package nonisolated static var isAvailable: Bool {
        nucleus.react.InspectorHost.isAvailable()
    }

    /// The device's logical identifier, by which Metro names it in
    /// `/open-debugger` and in the targets it lists.
    package let deviceID: String
    private let server: ReactDevelopmentServer
    private let transport = ReactNetworkTransport()
    let host: nucleus.react.InspectorHost

    /// A page for `appIdentifier` on this device, which reaches Metro at
    /// `server`. DevTools' reload request calls `onReload`; its paused
    /// message, or `nil` when it clears it, reaches `onPausedMessage`; and
    /// `onTracing` learns when it starts and stops recording a performance
    /// trace, during which the view reports its frames with `recordFrame`.
    package init(
        appIdentifier: String,
        server: ReactDevelopmentServer,
        onReload: @escaping @MainActor @Sendable () -> Void,
        onPausedMessage: @escaping @MainActor @Sendable (String?) -> Void,
        onTracing: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        let deviceName = ProcessInfo.processInfo.hostName
        deviceID = UUID().uuidString
        self.server = server
        host = unsafe nucleus.react.InspectorHost(
            transport.makeFacade(),
            std.string(appIdentifier),
            std.string(deviceName),
            makeInspectorDelegate(
                onReload: onReload, onPausedMessage: onPausedMessage, onTracing: onTracing))
        host.connect(
            std.string(
                server.inspectorDeviceURL(
                    deviceID: deviceID, deviceName: deviceName, appIdentifier: appIdentifier
                ).absoluteString))
    }

    /// Resumes the runtime paused in the debugger.
    package func resume() {
        host.resume()
    }

    /// Records one of the view's frames for DevTools' performance panel: a
    /// frame that begins now and reaches the display at `time`,
    /// `vsyncInterval` nanoseconds after the frame before it, or zero for the
    /// first frame.
    package func recordFrame(presentingAt time: UInt64, vsyncInterval: UInt64) {
        host.recordFrame(time, vsyncInterval)
    }

    /// Asks the development server to open React Native DevTools on the page.
    package func openDebugger() async throws {
        try await server.openDebugger(deviceID: deviceID)
    }
}

/// Runs on the inspector's thread: each request hops to the main actor.
private nonisolated func makeInspectorDelegate(
    onReload: @escaping @MainActor @Sendable () -> Void,
    onPausedMessage: @escaping @MainActor @Sendable (String?) -> Void,
    onTracing: @escaping @MainActor @Sendable (Bool) -> Void
) -> nucleus.react.InspectorHostDelegate {
    unsafe nucleus.react.InspectorHostDelegate(
        .init {
            Task { @MainActor in onReload() }
        },
        .init { paused, message in
            let value = paused ? String(message) : nil
            Task { @MainActor in onPausedMessage(value) }
        },
        .init { tracing in
            Task { @MainActor in onTracing(tracing) }
        })
}
