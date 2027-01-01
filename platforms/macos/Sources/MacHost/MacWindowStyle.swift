// Scene roles as AppKit windows. An ordinary application window is an
// `NSWindow`. Roles macOS has no window for — shell layers, popups,
// notifications, overlays, lock surfaces — are `NSPanel`s, and a nonactivating
// scene of any role is a nonactivating panel, which takes key focus without
// activating the application.

#if os(macOS)
package import AppKit
package import BitmeadowApp
package import BitmeadowUI

package struct MacWindowStyle: Equatable {
    package enum Kind: Equatable {
        case window
        case panel
    }

    package var kind: Kind
    package var styleMask: NSWindow.StyleMask
    package var level: NSWindow.Level
    /// Panels that float stay above ordinary windows while another
    /// application is active.
    package var isFloatingPanel: Bool

    package init(role: WindowRole, activationPolicy: SceneActivationPolicy) {
        var styleMask: NSWindow.StyleMask
        switch role {
        case .application, .hostedContent:
            kind = .window
            styleMask = [.titled, .closable, .miniaturizable, .resizable]
            level = .normal
            isFloatingPanel = false
        case .layer:
            kind = .panel
            styleMask = [.borderless]
            level = .normal
            isFloatingPanel = false
        case .popup:
            kind = .panel
            styleMask = [.borderless]
            level = .popUpMenu
            isFloatingPanel = true
        case .notification, .overlay:
            kind = .panel
            styleMask = [.borderless]
            level = .statusBar
            isFloatingPanel = true
        case .lock:
            kind = .panel
            styleMask = [.borderless]
            level = .screenSaver
            isFloatingPanel = true
        }
        if activationPolicy == .nonactivating {
            kind = .panel
            styleMask.insert(.nonactivatingPanel)
        }
        self.styleMask = styleMask
    }
}
#endif
