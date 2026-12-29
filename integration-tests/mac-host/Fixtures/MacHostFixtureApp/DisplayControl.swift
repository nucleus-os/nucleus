import AppKit
import Metal
import QuartzCore

/// An AppKit window with the same display link and Metal 4 presentation
/// sequence as the host. After warming up, draw twelve frames and then
/// a single update, each case after two seconds asleep. Each resume
/// changes the dark clear color slightly. There is no scene or retry.
@MainActor
final class DisplayControl: NSObject, @preconcurrency CAMetalDisplayLinkDelegate {
    private let window = NSWindow(
        contentRect: NSRect(x: 200, y: 200, width: 900, height: 600),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    private let layer = CAMetalLayer()
    private let device = MTLCreateSystemDefaultDevice()!
    private lazy var queue = device.makeMTL4CommandQueue()!
    private lazy var link = CAMetalDisplayLink(metalLayer: layer)
    private var step = -100
    private var starts: [Double] = []
    private var frames: [Frame] = []
    private var pending: [Int: (any MTL4CommandBuffer, any MTL4CommandAllocator)] = [:]

    private struct Frame {
        let callback: Double
        let deadline: Double
        let target: Double
        let submit: Double
        var shown: Double?
        var reported: Double?
    }

    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let control = DisplayControl()
        DispatchQueue.main.async { control.show() }
        withExtendedLifetime(control) { app.run() }
    }

    private func show() {
        window.collectionBehavior = .fullScreenPrimary
        window.backgroundColor = NSColor(srgbRed: 0.09, green: 0.10, blue: 0.12, alpha: 1)
        layer.device = device
        layer.isOpaque = true
        window.contentView?.layer = layer
        window.contentView?.wantsLayer = true
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        window.toggleFullScreen(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            self.layer.contentsScale = self.window.backingScaleFactor
            self.layer.drawableSize =
                self.window.contentView!.convertToBacking(
                    self.window.contentView!.bounds
                ).size
            self.link.preferredFrameLatency = 1
            self.link.delegate = self
            self.link.add(to: .main, forMode: .common)
        }
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update)
    {
        guard !link.isPaused else { return }
        let callback = CACurrentMediaTime()
        let drawable = update.drawable
        let allocator = device.makeCommandAllocator()!
        let command = device.makeCommandBuffer()!
        command.beginCommandBuffer(allocator: allocator)
        command.useResidencySet(layer.residencySet)
        let pass = MTL4RenderPassDescriptor()
        let color = pass.colorAttachments[0]!
        color.texture = drawable.texture
        color.loadAction = .clear
        color.clearColor = MTLClearColor(
            red: 0.09 + 0.005 * Double(starts.count), green: 0.10, blue: 0.12, alpha: 1)
        color.storeAction = .store
        command.makeRenderCommandEncoder(descriptor: pass)!.endEncoding()
        command.endCommandBuffer()
        let options = MTL4CommitOptions()
        let serial = step
        pending[serial] = (command, allocator)
        options.addFeedbackHandler { feedback in
            precondition(feedback.error == nil)
            DispatchQueue.main.async { self.pending[serial] = nil }
        }
        if step >= 0 {
            let index = frames.count
            drawable.addPresentedHandler { drawable in
                let time = drawable.presentedTime
                let report = CACurrentMediaTime()
                DispatchQueue.main.async {
                    self.frames[index].shown = time
                    self.frames[index].reported = report
                }
            }
        }
        queue.waitForDrawable(drawable)
        queue.commit([command], options: options)
        queue.signalDrawable(drawable)
        drawable.present()
        if step >= 0 {
            frames.append(
                Frame(
                    callback: callback, deadline: update.targetTimestamp,
                    target: update.targetPresentationTimestamp, submit: CACurrentMediaTime()))
        }
        step += 1
        if step == 0 || step == 12 {
            link.isPaused = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                self.starts.append(CACurrentMediaTime())
                self.link.isPaused = false
            }
        } else if step == 13 {
            link.isPaused = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                for (index, time) in self.starts.enumerated() {
                    print("control start \(index + 1) \(time)")
                }
                for (index, frame) in self.frames.enumerated() {
                    print(
                        "control \(index) \(frame.callback) \(frame.submit)"
                            + " \(frame.deadline) \(frame.target) \(frame.shown ?? -1)"
                            + " \(frame.reported ?? -1)")
                }
                let complete = self.pending.isEmpty && self.frames.allSatisfy { $0.shown != nil }
                print("control end complete=\(complete)")
                unsafe fflush(stdout)
            }
        }
    }
}
