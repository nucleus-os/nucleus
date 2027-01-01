import AppKit
import Bitmeadow
import QuartzCore
import RendererScenes
@unsafe @preconcurrency import ScreenCaptureKit

/// Sample just the fixture's window. A desktop-independent capture cannot
/// report what the Spaces animation does outside that window.
@MainActor
enum WindowTransition {
    static let scenes = [
        "dense-resize", "resize-cost",
        "transition", "immersive", "immersive-close", "reverse", "close-entering", "live-resize",
    ]

    static func start() {
        Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(2))
                let ok = try await exercise()
                print("transition end ok=\(ok)")
            } catch {
                print("transition end error=\(error)")
            }
            unsafe fflush(stdout)
        }
    }

    /// Compare the same table at three cadences, then grow it near the size
    /// of a 5K display wherever the window fits. No capture competes with
    /// these steps. The ordinary dense test checks pixels.
    private static func measureResize(_ window: NSWindow, _ original: NSSize) async throws -> Bool {
        for (width, height, delay) in [
            (800, 600, 50), (800, 600, 25), (800, 600, 16), (2160, 1120, 50),
        ] {
            if width > 800 {
                guard let screen = window.screen else { return false }
                let extent = NSRect(x: 0, y: 0, width: width + 160, height: height + 120)
                let frame = window.frameRect(forContentRect: extent)
                if frame.width > screen.visibleFrame.width
                    || frame.height > screen.visibleFrame.height
                {
                    continue
                }
            }
            window.setContentSize(NSSize(width: width, height: height))
            try await Task.sleep(for: .milliseconds(300))
            let recorded = try await ResizeSamples.measure("steps-\(width)-\(delay)") {
                for index in 1...80 {
                    let offset = 40 - abs(index - 40)
                    window.setContentSize(
                        NSSize(width: width + offset * 4, height: height + offset * 3))
                    try await Task.sleep(for: .milliseconds(delay))
                }
            }
            guard recorded else { return false }
        }
        window.setContentSize(original)
        try await Task.sleep(for: .milliseconds(300))
        for phase in ["enter", "exit"] {
            let recorded = try await ResizeSamples.measure(phase) {
                window.toggleFullScreen(nil)
                try await Task.sleep(for: .milliseconds(1500))
            }
            guard recorded, window.styleMask.contains(.fullScreen) == (phase == "enter") else {
                return false
            }
        }
        return true
    }

    private static func exercise() async throws -> Bool {
        guard let window = NSApp.keyWindow, let view = window.contentView,
            let metal = view.layer as? CAMetalLayer
        else { print("missing key Metal window", NSApp.keyWindow as Any); return false }
        let original = view.bounds.size
        if CommandLine.arguments.contains("resize-cost") {
            return try await measureResize(window, original)
        }
        if CommandLine.arguments.contains("live-resize") {
            return try await resize(window, view, metal)
        }
        if CommandLine.arguments.contains("reverse") {
            return try await reverse(window, view, metal)
        }
        if CommandLine.arguments.contains("close-entering") {
            guard let scene = TransitionView.current?.window else { return false }
            let other = NSWindow(
                contentRect: window.frame, styleMask: .titled, backing: .buffered, defer: false)
            other.isReleasedWhenClosed = false
            other.orderBack(nil)
            defer { other.close() }
            guard scene.requestPresentation(.fullScreen) else { return false }
            try await Task.sleep(for: .milliseconds(180))
            print("summary close entering layouts=\(TransitionView.current?.layouts ?? 0)")
            window.close()
            try await Task.sleep(for: .seconds(1))
            return !window.isVisible && !scene.isFullScreen && !scene.supportsImmersivePresentation
        }
        if CommandLine.arguments.contains("immersive-close") {
            guard let sceneWindow = TransitionView.current?.window else { return false }
            let options = NSApp.presentationOptions
            // Keep the process alive while the last scene disconnects.
            let other = NSWindow(
                contentRect: window.frame, styleMask: .titled, backing: .buffered, defer: false)
            other.isReleasedWhenClosed = false
            other.orderBack(nil)
            guard sceneWindow.requestPresentation(.immersive) else { return false }
            try await Task.sleep(for: .seconds(1))
            guard sceneWindow.presentationMode == .immersive else { return false }
            window.close()
            return NSApp.presentationOptions == options && sceneWindow.presentationMode == .windowed
                && !sceneWindow.supportsImmersivePresentation
        }
        if CommandLine.arguments.contains("immersive") {
            return try await immersive(window, view, metal)
        }
        let control = CommandLine.arguments.contains("transition-control")
        var ok = true
        let dense = CommandLine.arguments.contains("dense-resize")
        let phases =
            dense
            ? ["initial", "resize", "restore"]
            : ["initial", "enter", "exit", "resize", "restore", "reveal", "enter", "exit"]
        for phase in phases {
            let start = CACurrentMediaTime()
            let before = TransitionView.current?.layouts ?? 0
            switch phase {
            case "enter", "exit": window.toggleFullScreen(nil)
            case "restore":
                window.setContentSize(
                    dense ? original : NSSize(width: original.width - 80, height: original.height))
            case "reveal":
                NSApp.hide(nil)
                window.setContentSize(original)
                try await Task.sleep(for: .milliseconds(120))
                NSApp.unhide(nil)
                NSApp.activate()
                window.makeKeyAndOrderFront(nil)
            default: break
            }
            var samples = 0
            var dark = 0
            var missing = 0
            var transparent = 0
            var corners = false
            var intermediate = 0
            var firstMatch: Double?
            repeat {
                let capture = try? await sample(window, allowMotion: dense && phase == "resize")
                if let sample = capture, !sample.transparent {
                    samples += 1
                    corners = control || (sample.corners && (!dense || !sample.intermediate))
                    if sample.intermediate { intermediate += 1 }
                    let size = view.bounds.size
                    if firstMatch == nil, corners,
                        control
                            || TransitionView.current?.matches(
                                width: size.width, height: size.height) == true,
                        phase != "enter" || size.width > original.width,
                        phase != "exit" || size == original
                    {
                        firstMatch = CACurrentMediaTime() - start
                    }
                    if !sample.covered { dark += 1 }
                } else {
                    missing += 1
                    if capture?.transparent == true { transparent += 1 }
                }
                let elapsed = CACurrentMediaTime() - start
                if phase == "resize", elapsed < 0.7 {
                    let amount = min(1, elapsed * 2)
                    window.setContentSize(
                        NSSize(
                            width: original.width + (160 * amount).rounded(),
                            height: original.height + (120 * amount).rounded()))
                }
                try await Task.sleep(for: .milliseconds(8))
            } while CACurrentMediaTime() - start < (phase == "initial" ? 0.3 : 1.45)
            let backing = view.convertToBacking(view.bounds).size
            if dense {
                print("summary dense \(phase) intermediate=\(intermediate)")
                if phase == "resize" { ok = ok && intermediate > 0 && view.bounds.width == 960 }
            }
            let size = view.bounds.size
            let layouts = (TransitionView.current?.layouts ?? 0) - before
            if !control, phase == "enter" || phase == "exit",
                !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            {
                ok = ok && layouts > 2
            }
            let aligned =
                control
                || TransitionView.current?.matches(width: size.width, height: size.height) == true
            // Simulate the two failure callbacks while AppKit is in the
            // corresponding surviving state. Neither may flip the scene.
            if !control {
                if phase == "enter" {
                    guard window.delegate?.windowDidFailToExitFullScreen?(window) != nil else {
                        return false
                    }
                } else if phase == "exit" {
                    guard window.delegate?.windowDidFailToEnterFullScreen?(window) != nil else {
                        return false
                    }
                }
                ok = ok && TransitionView.current?.window?.isFullScreen == (phase == "enter")
            }
            print(
                "summary \(phase) \(window.title) samples=\(samples) dark=\(dark) missing=\(missing) transparent=\(transparent) layouts=\(layouts) aligned=\(aligned) corners=\(corners) first=\(firstMatch ?? -1) bounds=\(size) backing=\(backing) drawable=\(metal.drawableSize)"
            )
            ok =
                ok && samples >= 5 && samples > missing && dark == 0
                && metal.drawableSize == backing
                && corners && aligned && firstMatch != nil
                && (control || phase != "resize" || layouts > 1)
                && window.styleMask.contains(.fullScreen) == (phase == "enter")
        }
        return ok && view.bounds.size == original
    }

    private static func reverse(_ native: NSWindow, _ view: NSView, _ metal: CAMetalLayer)
        async throws -> Bool
    {
        guard let root = TransitionView.current, let scene = root.window else { return false }
        let size = view.bounds.size
        let options = NSApp.presentationOptions
        var changes = [WindowPresentationMode]()
        scene.onPresentationModeChange = { changes.append($0) }
        for mode in [WindowPresentationMode.fullScreen, .immersive] {
            changes.removeAll()
            guard scene.requestPresentation(mode) else { return false }
            try await Task.sleep(for: .milliseconds(160))
            guard scene.requestPresentation(.windowed) else { return false }
            if mode == .immersive {
                try await Task.sleep(for: .milliseconds(60))
                guard scene.requestPresentation(mode) else { return false }
                try await Task.sleep(for: .seconds(1))
                guard scene.presentationMode == mode, scene.requestPresentation(.windowed) else {
                    return false
                }
            }
            try await Task.sleep(for: .seconds(2))
            print("summary reverse \(mode) changes=\(changes) size=\(view.bounds.size)")
            guard scene.presentationMode == .windowed, view.bounds.size == size,
                !native.styleMask.contains(.fullScreen), NSApp.presentationOptions == options,
                root.matches(width: size.width, height: size.height),
                metal.drawableSize == view.convertToBacking(view.bounds).size,
                changes.suffix(2) == [mode, .windowed]
            else { return false }
        }
        // Losing activation mid-entry must cancel the animator as well
        // as the pending confirmation and restore application chrome.
        guard scene.requestPresentation(.immersive) else { return false }
        try await Task.sleep(for: .milliseconds(60))
        NSApp.hide(nil)
        try await Task.sleep(for: .milliseconds(400))
        guard !NSApp.isActive, scene.presentationMode == .windowed,
            NSApp.presentationOptions == options
        else { return false }
        print("transition hidden")
        unsafe fflush(stdout)
        let deadline = ContinuousClock.now + .seconds(5)
        while !NSApp.isActive && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard NSApp.isActive else { return false }
        native.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .seconds(1))
        print(
            "summary reactivated \(view.bounds.size) mode=\(scene.presentationMode)",
            "active=\(NSApp.isActive) key=\(native.isKeyWindow) root=\(root.bounds)",
            "drawable=\(metal.drawableSize) options=\(NSApp.presentationOptions == options)",
            "aligned=\(root.matches(width: size.width, height: size.height))")

        return native.isKeyWindow && scene.presentationMode == .windowed && view.bounds.size == size
            && root.matches(width: size.width, height: size.height)
            && metal.drawableSize == view.convertToBacking(view.bounds).size
            && NSApp.presentationOptions == options
    }

    private static func resize(_ native: NSWindow, _ view: NSView, _ metal: CAMetalLayer)
        async throws -> Bool
    {
        guard let root = TransitionView.current else { return false }
        for moving in [false, true] {
            native.title =
                moving ? "Animated · drag corner and reverse" : "Static · drag edge and reverse"
            var tracking = 0
            var growth = 0
            var shrink = 0
            var previous = view.bounds.width
            root.observeLayout = { width, _ in
                guard view.inLiveResize else { return }
                tracking += 1
                if width > previous { growth += 1 }
                if width < previous { shrink += 1 }
                previous = width
            }
            defer { root.observeLayout = nil }
            let marker = root.marker
            var still = 0
            var longestHold = 0
            var lastSize = view.bounds.size
            let motion =
                moving
                ? root.requestFrames { _ in
                    still = view.inLiveResize && lastSize == view.bounds.size ? still + 1 : 0
                    lastSize = view.bounds.size
                    longestHold = max(longestHold, still)
                    let x = 100 + 40 * sin(CACurrentMediaTime() * 2)
                    marker.frame = Rect(x: x, y: 100, width: 12, height: 12)
                } : nil
            try await Task.sleep(for: .seconds(8))
            native.title = "Release to check the final layout"
            motion?.cancel()
            marker.frame = .zero
            var size: CGSize
            var pixels: Capture?
            repeat {
                while view.inLiveResize { try await Task.sleep(for: .milliseconds(50)) }
                size = view.bounds.size
                try await Task.sleep(for: .milliseconds(400))
                pixels = try await sample(native)
            } while view.inLiveResize || size != view.bounds.size
            print(
                "summary resize animated=\(moving) tracking=\(tracking) growth=\(growth) shrink=\(shrink) heldFrames=\(longestHold) size=\(size) drawable=\(metal.drawableSize) corners=\(pixels?.corners == true) aligned=\(root.matches(width: size.width, height: size.height))"
            )
            guard metal.drawableSize == view.convertToBacking(view.bounds).size,
                root.matches(width: size.width, height: size.height),
                pixels?.covered == true, pixels?.corners == true
            else { return false }
        }
        return true
    }

    private static func immersive(_ native: NSWindow, _ view: NSView, _ metal: CAMetalLayer)
        async throws -> Bool
    {
        guard let root = TransitionView.current, let window = root.window,
            let screen = native.screen,
            window.supportsImmersivePresentation
        else { print("missing immersive support", native); return false }
        let frame = native.frame
        let mask = native.styleMask
        let options = NSApp.presentationOptions
        let shadow = native.hasShadow
        let responder = native.firstResponder
        var changes = [WindowPresentationMode]()
        window.onPresentationModeChange = { changes.append($0) }
        defer { window.requestPresentation(.windowed) }
        guard window.requestPresentation(.immersive) else { return false }
        try await Task.sleep(for: .milliseconds(60))
        guard window.requestPresentation(.windowed) else { return false }
        try await Task.sleep(for: .seconds(1))
        print("summary interrupted", native.frame, window.presentationMode)
        guard native.frame == frame, native.styleMask == mask, window.presentationMode == .windowed,
            NSApp.presentationOptions == options, native.hasShadow == shadow
        else { return false }
        changes.removeAll()
        enum Exit: CaseIterable { case request, escape, secondWindow, hide }
        for exit in Exit.allCases {
            let before = root.layouts
            guard window.requestPresentation(.immersive) else {
                print("request declined", native, NSApp.isActive); return false
            }
            try await Task.sleep(for: .seconds(1))
            let backing = view.convertToBacking(view.bounds).size
            print(
                "summary immersive \(native.frame) \(metal.drawableSize) layouts=\(root.layouts-before) exit=\(exit)"
            )
            guard window.presentationMode == .immersive, window.isFullScreen,
                !window.requestPresentation(.fullScreen),
                native.isKeyWindow, native.frame == screen.frame, !native.hasShadow,
                view.bounds.size == screen.frame.size, metal.drawableSize == backing,
                root.matchesRegions(
                    width: screen.frame.width, height: screen.frame.height,
                    top: screen.safeAreaInsets.top),
                NSApp.presentationOptions == [.hideDock, .hideMenuBar]
            else { return false }
            for x in [screen.frame.minX + 32, screen.frame.maxX - 32] {
                let point = NSPoint(
                    x: x, y: screen.frame.maxY - max(16, screen.safeAreaInsets.top / 2))
                guard
                    NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
                        == native.windowNumber
                else { return false }
            }
            guard let pixels = try await sample(native, topInset: screen.safeAreaInsets.top),
                pixels.covered, pixels.corners
            else { print("missing upper marks"); return false }
            switch exit {
            case .escape:
                guard
                    let escape = NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: [],
                        timestamp: CACurrentMediaTime(), windowNumber: native.windowNumber,
                        context: nil,
                        characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                        isARepeat: false, keyCode: 53)
                else { return false }
                native.sendEvent(escape)
            case .secondWindow:
                let other = NSWindow(
                    contentRect: frame, styleMask: .titled, backing: .buffered, defer: false)
                other.isReleasedWhenClosed = false
                other.makeKeyAndOrderFront(nil)
                try await Task.sleep(for: .milliseconds(200))
                guard other.isKeyWindow, !window.requestPresentation(.immersive) else {
                    return false
                }
                other.close()
                native.makeKeyAndOrderFront(nil)
            case .hide:
                NSApp.hide(nil)
                try await Task.sleep(for: .milliseconds(300))
                guard !NSApp.isActive, window.presentationMode == .windowed else { return false }
            case .request:
                guard window.requestPresentation(.windowed) else { return false }
            }
            try await Task.sleep(for: .seconds(1))
            print("summary restored \(native.frame) \(metal.drawableSize) changes=\(changes.count)")
            guard window.presentationMode == .windowed, !window.isFullScreen,
                native.frame == frame, native.styleMask == mask, native.hasShadow == shadow,
                native.firstResponder === responder, NSApp.presentationOptions == options,
                view.bounds.size == NSSize(width: 800, height: 600),
                window.windowScene?.insets.displayExclusions.isEmpty == true,
                // Hidden scenes defer layout until they become visible again.
                (exit == .hide || root.matchesRegions(width: 800, height: 600, top: 0)),
                metal.drawableSize == view.convertToBacking(view.bounds).size
            else { return false }
        }
        return changes
            == Exit.allCases.flatMap { _ in [WindowPresentationMode.immersive, .windowed] }
    }

    private typealias Capture = (
        covered: Bool, corners: Bool, transparent: Bool, intermediate: Bool
    )

    private static func sample(
        _ window: NSWindow, topInset: CGFloat? = nil, allowMotion: Bool = false
    ) async throws -> Capture? {
        let content = try await SCShareableContent.currentProcess
        guard let own = content.windows.first(where: { Int($0.windowID) == window.windowNumber })
        else { return nil }
        let config = SCStreamConfiguration()
        config.width = topInset == nil ? 128 : 640
        config.ignoreShadowsSingleWindow = true
        guard own.frame.width > 0 else { return nil }
        config.height = max(
            1, Int((CGFloat(config.width) * own.frame.height / own.frame.width).rounded()))
        let size = window.frame.size
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: own), configuration: config)
        // A change of aspect ratio during capture can letterbox the sample.
        let stable = window.frame.size == size && size == own.frame.size
        guard stable || allowMotion else { return nil }
        let bitmap = NSBitmapImageRep(cgImage: image)
        var samples: [Double] = []
        for x in [5, image.width / 2, image.width - 6] {
            for y in [image.height / 4, image.height / 2, image.height * 7 / 8] {
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) {
                    // ScreenCaptureKit can include transparent padding while
                    // Spaces moves the window. Count this sample as missing.
                    guard color.alphaComponent > 0 else { return (false, false, true, false) }
                    samples.append(Double(color.blueComponent))
                }
            }
        }
        guard samples.count == 9, let lowest = samples.min() else { return nil }
        // Sample inside the upper strip in immersive mode and below chrome otherwise.
        let inset = Int((32 * Double(image.width) / size.width).rounded())
        let row =
            topInset.map { Int(max(16, $0 / 2) * CGFloat(image.height) / size.height) }
            ?? image.height - 1 - inset
        let corners = [inset, image.width - 1 - inset].allSatisfy { x in
            guard
                let color = bitmap.colorAt(x: x, y: row)?.usingColorSpace(
                    .sRGB)
            else { return false }
            return color.blueComponent > lowest + 0.1
        }
        let mark = bitmap.colorAt(x: inset, y: row)?.usingColorSpace(.sRGB)
        let intermediate = mark.map { $0.redComponent > $0.greenComponent + 0.05 } ?? false
        // A moving capture can prove the marker changed, never final alignment.
        if !stable && !(corners && intermediate) { return nil }
        return (lowest >= 0.025, stable && corners, false, corners && intermediate)
    }
}
