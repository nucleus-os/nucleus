import AppKit
import QuartzCore
@unsafe @preconcurrency import ScreenCaptureKit

/// Sample just the fixture's window. A desktop-independent capture cannot
/// report what the Spaces animation does outside that window.
@MainActor
enum WindowTransition {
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

    private static func exercise() async throws -> Bool {
        guard let window = NSApp.keyWindow, let view = window.contentView,
            let metal = view.layer as? CAMetalLayer
        else { return false }
        let original = view.bounds.size
        let control = CommandLine.arguments.contains("transition-control")
        var ok = true
        for phase in ["initial", "enter", "exit", "resize", "restore", "reveal", "enter", "exit"] {
            let start = CACurrentMediaTime()
            let before = TransitionView.current?.layouts ?? 0
            switch phase {
            case "enter", "exit": window.toggleFullScreen(nil)
            case "restore":
                window.setContentSize(NSSize(width: original.width - 80, height: original.height))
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
            var firstMatch: Double?
            repeat {
                let capture = try? await sample(window)
                if let sample = capture, !sample.transparent {
                    samples += 1
                    corners = control || sample.corners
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

    private static func sample(_ window: NSWindow) async throws -> (
        covered: Bool, corners: Bool, transparent: Bool
    )? {
        let content = try await SCShareableContent.currentProcess
        guard let own = content.windows.first(where: { Int($0.windowID) == window.windowNumber })
        else { return nil }
        let config = SCStreamConfiguration()
        config.width = 128
        guard own.frame.width > 0 else { return nil }
        config.height = max(1, Int((128 * own.frame.height / own.frame.width).rounded()))
        let size = window.frame.size
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: own), configuration: config)
        // A change of aspect ratio during capture can letterbox the sample.
        guard window.frame.size == size, size == own.frame.size else { return nil }
        let bitmap = NSBitmapImageRep(cgImage: image)
        var samples: [Double] = []
        for x in [5, 64, 122] {
            for y in [image.height / 4, image.height / 2, image.height * 7 / 8] {
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) {
                    // ScreenCaptureKit can include transparent padding while
                    // Spaces moves the window. Count this sample as missing.
                    guard color.alphaComponent > 0 else { return (false, false, true) }
                    samples.append(Double(color.blueComponent))
                }
            }
        }
        guard samples.count == 9, let lowest = samples.min() else { return nil }
        // The two lower marks sit 32 points inside the frame, away from chrome.
        let inset = Int((32 * Double(image.width) / size.width).rounded())
        let corners = [inset, image.width - 1 - inset].allSatisfy { x in
            guard
                let color = bitmap.colorAt(x: x, y: image.height - 1 - inset)?.usingColorSpace(
                    .sRGB)
            else { return false }
            return color.blueComponent > lowest + 0.1
        }
        return (lowest >= 0.025, corners, false)
    }
}
