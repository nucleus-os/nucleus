#if os(macOS)
import AppKit
import BitmeadowUI

/// A borderless application window must retain keyboard focus, including
/// the host's exit gesture, even when the scene handles all key events.
@MainActor
final class MacApplicationWindow: NSWindow {
    var leaveImmersive: (() -> Void)?
    private var consumedEscape = false

    override var canBecomeKey: Bool { leaveImmersive != nil || super.canBecomeKey }
    override var canBecomeMain: Bool { leaveImmersive != nil || super.canBecomeMain }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53, let leaveImmersive {
            consumedEscape = true
            leaveImmersive()
            return
        }
        if event.type == .keyUp, event.keyCode == 53, consumedEscape {
            consumedEscape = false
            return
        }
        super.sendEvent(event)
    }

    override func toggleFullScreen(_ sender: Any?) {
        if let leaveImmersive { leaveImmersive() } else { super.toggleFullScreen(sender) }
    }
}

/// The application owns presentation options, so only the key scene
/// can borrow them. The original window and its Metal layer stay together.
@MainActor
final class MacImmersivePresentation {
    let screenFrame: NSRect
    private let screenNumber: NSNumber?
    private let scale: CGFloat
    private let top: CGFloat
    let window: MacApplicationWindow
    let content: NSRect
    var exiting = false
    private let frame: NSRect
    private let style: NSWindow.StyleMask
    private let shadow: Bool
    private let options: NSApplication.PresentationOptions
    private weak var responder: NSResponder?

    init(_ window: MacApplicationWindow, screen: NSScreen) {
        self.window = window
        screenFrame = screen.frame
        screenNumber = screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber
        scale = screen.backingScaleFactor
        top = screen.safeAreaInsets.top
        frame = window.frame
        content = window.contentRect(forFrameRect: window.frame)
        style = window.styleMask
        shadow = window.hasShadow
        responder = window.firstResponder
        options = NSApp.presentationOptions
    }

    var isOnOriginalDisplay: Bool {
        guard let screen = window.screen else { return false }
        return screen.frame == screenFrame && screen.backingScaleFactor == scale
            && screen.safeAreaInsets.top == top
            && (screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber) == screenNumber
    }

    func enter(exit: @escaping () -> Void) {
        window.leaveImmersive = exit
        NSApp.presentationOptions = [.hideMenuBar, .hideDock]
        guard window.leaveImmersive != nil else { return }
        window.styleMask = .borderless
        guard window.leaveImmersive != nil else { return }
        window.hasShadow = false
        window.setFrame(content, display: true)
        if let responder { window.makeFirstResponder(responder) }
    }

    func restore(closing: Bool, interrupted: Bool) {
        // A direct setFrame does not supersede an in-flight animator proxy.
        if interrupted && !closing {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                window.animator().setFrame(content, display: true)
            }
        }
        NSApp.presentationOptions = options
        window.leaveImmersive = nil
        guard !closing else { return }
        window.styleMask = style
        window.hasShadow = shadow
        window.setFrame(frame, display: true)
        if let responder { window.makeFirstResponder(responder) }
    }

    /// AppKit gives global bottom-up coordinates. Intersect with the
    /// moving content before converting to the flipped scene.
    func insets(in view: NSView) -> SceneInsets {
        guard let screen = window.screen else { return SceneInsets() }
        let depth = screen.safeAreaInsets.top
        guard depth > 0 else { return SceneInsets() }
        func local(_ area: NSRect) -> Rect? {
            let bounds = view.convert(window.convertFromScreen(area), from: nil).intersection(
                view.bounds)
            guard !bounds.isEmpty else { return nil }
            return Rect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height)
        }
        let strip = screen.frame.divided(atDistance: depth, from: .maxYEdge).slice
        guard let visible = local(strip) else { return SceneInsets() }
        let left = screen.auxiliaryTopLeftArea
        let right = screen.auxiliaryTopRightArea
        let start = left?.maxX ?? strip.minX
        let end = right?.minX ?? strip.maxX
        let gap = NSRect(x: start, y: strip.minY, width: max(0, end - start), height: depth)
        return SceneInsets(
            displayCutout: EdgeInsets(top: visible.height),
            additionalSafeAreas: [left, right].compactMap { $0.flatMap(local) },
            displayExclusions: [gap].compactMap(local))
    }
}
#endif
