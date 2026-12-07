import CxxStdlib
import NucleusReactRuntimeCxxBridge
package import NucleusUI

/// What one of React Native's development modules asks of the view running
/// the application.
package enum ReactDevelopmentRequest: Sendable, Equatable {
    /// Load the bundle again in a new runtime; the reason, when JavaScript
    /// gives one.
    case reload(reason: String)
    case showLogBox
    case hideLogBox
    /// Show the loading banner with its colors, when JavaScript names them.
    case showLoadingMessage(String, textColor: Color?, backgroundColor: Color?)
    case hideLoadingMessage
    /// Turn Fast Refresh on or off.
    case setHotLoadingEnabled(Bool)
    /// A Fast Refresh update applied.
    case fastRefreshApplied
    /// Show or hide React Native's element inspector.
    case toggleElementInspector
    /// Add an item with this title to the developer menu.
    case addMenuItem(String)
    /// Start the sampling profiler, or stop it and write its profile.
    case setProfilingEnabled(Bool)
    /// Open the developer menu.
    case showDevMenu
    /// Open React Native DevTools on the view's inspector page.
    case openDebugger

    init(_ request: nucleus.react.DevelopmentRequest) {
        switch request.kind {
        case .Reload:
            self = .reload(reason: String(request.message))
        case .ShowLogBox:
            self = .showLogBox
        case .HideLogBox:
            self = .hideLogBox
        case .ShowLoadingMessage:
            self = .showLoadingMessage(
                String(request.message),
                textColor: request.hasTextColor ? Color(argb: request.textColor) : nil,
                backgroundColor: request.hasBackgroundColor
                    ? Color(argb: request.backgroundColor) : nil)
        case .HideLoadingMessage:
            self = .hideLoadingMessage
        case .SetHotLoadingEnabled:
            self = .setHotLoadingEnabled(request.enabled)
        case .FastRefreshApplied:
            self = .fastRefreshApplied
        case .ToggleElementInspector:
            self = .toggleElementInspector
        case .AddMenuItem:
            self = .addMenuItem(String(request.message))
        case .SetProfilingEnabled:
            self = .setProfilingEnabled(request.enabled)
        case .ShowDevMenu:
            self = .showDevMenu
        case .OpenDebugger:
            self = .openDebugger
        @unknown default:
            self = .hideLoadingMessage
        }
    }
}

extension Color {
    /// A color from React Native's processed form: 32-bit ARGB.
    init(argb value: Int32) {
        let bits = UInt32(bitPattern: value)
        self.init(
            Float((bits >> 16) & 0xff) / 255,
            Float((bits >> 8) & 0xff) / 255,
            Float(bits & 0xff) / 255,
            Float((bits >> 24) & 0xff) / 255)
    }
}
