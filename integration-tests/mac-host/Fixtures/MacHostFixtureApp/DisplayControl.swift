import AppKit
import Metal
import QuartzCore
@unsafe @preconcurrency import ScreenCaptureKit

/// An AppKit window with the same display link and Metal 4 presentation
/// sequence as the host. Each case draws thirty frames, rests, and then
/// draws one frame or several in a slightly different dark color. There is
/// no scene or retry. After a single frame it looks at the window, since
/// the system gives a frame that follows a rest no time.
@MainActor
final class DisplayControl: NSObject, NSWindowDelegate, @preconcurrency CAMetalDisplayLinkDelegate {
    struct Case {
        /// Seconds at rest before the first frame.
        var rest: Double
        var frames: Int
        /// Offset the clear within the callback to model time spent preparing a frame.
        var drawAfter: Double = 0
    }

    private struct Frame {
        let part: Int
        let resumed: Double
        let callback: Double
        let target: Double
        let submit: Double
        var shown: Double?
    }

    private let window = NSWindow(
        contentRect: NSRect(x: 200, y: 200, width: 900, height: 600),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    private let layer = CAMetalLayer()
    private let device = MTLCreateSystemDefaultDevice()!
    private lazy var queue = device.makeMTL4CommandQueue()!
    private lazy var link = CAMetalDisplayLink(metalLayer: layer)
    /// Without a timing sequence, clear continuously through AppKit's transitions.
    private let cases: [Case]
    private var continuous: Bool { cases.isEmpty }
    private var current = 0
    /// Frames of this case so far. It resumes at zero.
    private var step = -30
    private var resumed = 0.0
    private var frames: [Frame] = []
    private var pending: [Int: (any MTL4CommandBuffer, any MTL4CommandAllocator)] = [:]
    private var serial = 0
    /// The window's red a while after a case's only frame, by case.
    private var reds: [Int: Double] = [:]

    private init(_ cases: [Case]) { self.cases = cases }

    static func run(_ cases: [Case]) {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let control = DisplayControl(cases)
        DispatchQueue.main.async { control.show() }
        withExtendedLifetime(control) { app.run() }
    }

    private func show() {
        window.delegate = self
        window.collectionBehavior = .fullScreenPrimary
        window.backgroundColor = NSColor(srgbRed: 0.09, green: 0.10, blue: 0.12, alpha: 1)
        layer.device = device
        layer.isOpaque = true
        window.contentView?.layer = layer
        window.contentView?.wantsLayer = true
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        if continuous || CommandLine.arguments.contains("--windowed") {
            window.setContentSize(NSSize(width: 800, height: 600))
            window.title = "AppKit control"
            startLink()
            return
        }
        // Let the previous fixture's fullscreen Space close before entering ours.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            self.window.toggleFullScreen(nil)
        }
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        guard !continuous else { return }
        startLink()
    }

    private func startLink() {
        updateSize()
        link.preferredFrameLatency = 1
        link.delegate = self
        link.add(to: .main, forMode: .common)
    }

    func windowDidResize(_ notification: Notification) {
        if continuous { updateSize() }
    }

    private func updateSize() {
        let view = window.contentView!
        layer.contentsScale = window.backingScaleFactor
        layer.drawableSize = view.convertToBacking(view.bounds).size
    }

    private static func red(_ part: Int) -> Double { 0.09 + 0.01 * Double(part) }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update)
    {
        guard !link.isPaused, continuous || current < cases.count else { return }
        let callback = CACurrentMediaTime()
        let drawable = update.drawable
        let delay = continuous ? 0 : callback + cases[current].drawAfter - CACurrentMediaTime()
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        let allocator = device.makeCommandAllocator()!
        let command = device.makeCommandBuffer()!
        command.beginCommandBuffer(allocator: allocator)
        command.useResidencySet(layer.residencySet)
        let pass = MTL4RenderPassDescriptor()
        let color = pass.colorAttachments[0]!
        color.texture = drawable.texture
        color.loadAction = .clear
        color.clearColor = MTLClearColor(
            red: Self.red(step < 0 ? current : current + 1), green: 0.10, blue: 0.12, alpha: 1)
        color.storeAction = .store
        command.makeRenderCommandEncoder(descriptor: pass)!.endEncoding()
        command.endCommandBuffer()
        let options = MTL4CommitOptions()
        serial += 1
        let id = serial
        pending[id] = (command, allocator)
        options.addFeedbackHandler { feedback in
            precondition(feedback.error == nil)
            DispatchQueue.main.async { self.pending[id] = nil }
        }
        if step >= 0 {
            let index = frames.count
            drawable.addPresentedHandler { drawable in
                let time = drawable.presentedTime
                DispatchQueue.main.async { self.frames[index].shown = time }
            }
        }
        queue.waitForDrawable(drawable)
        queue.commit([command], options: options)
        queue.signalDrawable(drawable)
        drawable.present()
        if continuous { return }
        if step >= 0 {
            frames.append(
                Frame(
                    part: current, resumed: resumed, callback: callback,
                    target: update.targetPresentationTimestamp, submit: CACurrentMediaTime()))
        }
        step += 1
        if step == 0 {
            link.isPaused = true
            DispatchQueue.main.asyncAfter(deadline: .now() + cases[current].rest) {
                self.resumed = CACurrentMediaTime()
                self.link.isPaused = false
            }
        } else if step == cases[current].frames {
            link.isPaused = true
            let part = current
            // Longer than any frame takes to show and be reported.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                Task {
                    if self.cases[part].frames == 1 { self.reds[part] = await self.shownRed() }
                    self.advance()
                }
            }
        }
    }

    /// The window's red in the middle, as the system would compose it now.
    private func shownRed() async -> Double? {
        guard let content = try? await SCShareableContent.currentProcess,
            let own = content.windows.first(where: {
                $0.windowID == CGWindowID(window.windowNumber)
            })
        else { return nil }
        let configuration = SCStreamConfiguration()
        configuration.width = 64
        configuration.height = 64
        let image = try? await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: own),
            configuration: configuration)
        return image.flatMap { NSBitmapImageRep(cgImage: $0).colorAt(x: 32, y: 32) }
            .map { Double($0.redComponent) }
    }

    private func advance() {
        current += 1
        step = -30
        guard current == cases.count else {
            link.isPaused = false
            return
        }
        for frame in frames {
            // Milliseconds since it resumed.
            func since(_ time: Double?) -> String {
                guard let time else { return "missing" }
                guard time > 0 else { return "untimed" }
                return "\(((time - frame.resumed) * 100_000).rounded() / 100)"
            }
            print(
                "control rest=\(cases[frame.part].rest) of=\(cases[frame.part].frames)"
                    + " series=\(frame.part) draw_after_ms=\(cases[frame.part].drawAfter * 1000)"
                    + " callback=\(since(frame.callback)) submit=\(since(frame.submit))"
                    + " target=\(since(frame.target)) shown=\(since(frame.shown))")
        }
        let complete = pending.isEmpty && frames.allSatisfy { $0.shown != nil }
        // Whether the window holds each only frame instead of the one before.
        let kept = cases.indices.filter { cases[$0].frames == 1 }.allSatisfy { part in
            guard let seen = reds[part] else { return false }
            return abs(seen - Self.red(part + 1)) < abs(seen - Self.red(part))
        }
        print("control end complete=\(complete) kept=\(kept)")
        unsafe fflush(stdout)
    }
}
