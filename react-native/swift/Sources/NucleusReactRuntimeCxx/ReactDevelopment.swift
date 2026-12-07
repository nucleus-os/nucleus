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
