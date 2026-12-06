// The content view of one scene's window: backed by a `CAMetalLayer`, flipped
// so its points match NucleusUI's top-left window space, and the source of the
// window's input and frame pacing. It reads each AppKit event into a
// `MacInputRecord` and hands it to its controller; it forwards geometry,
// backing-scale, and live-resize changes; and its display link — which follows
// the view to whatever screen it is on — paces the scene's frames.

#if os(macOS)
import AppKit
import NucleusUI
import QuartzCore

@MainActor
final class MacSceneView: NSView {
    weak var controller: MacSceneController?
    let metalLayer = CAMetalLayer()
    private var frameLink: CADisplayLink?
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layerContentsPlacement = .topLeft
        metalLayer.contentsGravity = .topLeft
        metalLayer.needsDisplayOnBoundsChange = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("MacSceneView is created in code")
    }

    override func makeBackingLayer() -> CALayer { metalLayer }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Frame pacing

    /// Whether the display link delivers frames. A scene with nothing to draw
    /// pauses it, so an idle window costs no wakeups.
    var isDisplayLinkPaused: Bool {
        get { frameLink?.isPaused ?? true }
        set { frameLink?.isPaused = newValue }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard unsafe window != nil else {
            invalidateDisplayLink()
            return
        }
        guard frameLink == nil else { return }
        let link = displayLink(target: self, selector: #selector(displayLinkDidFire(_:)))
        // ProMotion displays pace up to 120 Hz; others clamp to their own rate.
        link.preferredFrameRateRange = CAFrameRateRange(
            minimum: 30, maximum: 120, preferred: 120)
        link.isPaused = true
        // Common modes keep frames flowing while AppKit tracks a live resize
        // or a menu.
        link.add(to: .main, forMode: .common)
        frameLink = link
        controller?.requestFrame()
    }

    func invalidateDisplayLink() {
        frameLink?.invalidate()
        frameLink = nil
    }

    @objc private func displayLinkDidFire(_ link: CADisplayLink) {
        controller?.displayLinkDidFire(targetTimestamp: link.targetTimestamp)
    }

    // MARK: Geometry

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        controller?.viewGeometryDidChange()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        controller?.viewGeometryDidChange()
    }

    override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        controller?.liveResizeDidChange(isResizing: true)
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        controller?.liveResizeDidChange(isResizing: false)
    }

    override func updateTrackingAreas() {
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [
                .mouseEnteredAndExited, .mouseMoved, .cursorUpdate,
                .activeInActiveApp, .inVisibleRect,
            ],
            owner: self)
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    override func cursorUpdate(with event: NSEvent) {
        controller?.applyCursor()
    }

    // MARK: Input

    override func mouseDown(with event: NSEvent) { deliverButton(event, .mouseDown) }
    override func mouseUp(with event: NSEvent) { deliverButton(event, .mouseUp) }
    override func mouseDragged(with event: NSEvent) { deliverButton(event, .mouseDragged) }
    override func rightMouseDown(with event: NSEvent) { deliverButton(event, .mouseDown) }
    override func rightMouseUp(with event: NSEvent) { deliverButton(event, .mouseUp) }
    override func rightMouseDragged(with event: NSEvent) {
        deliverButton(event, .mouseDragged)
    }
    override func otherMouseDown(with event: NSEvent) { deliverButton(event, .mouseDown) }
    override func otherMouseUp(with event: NSEvent) { deliverButton(event, .mouseUp) }
    override func otherMouseDragged(with event: NSEvent) {
        deliverButton(event, .mouseDragged)
    }

    override func mouseMoved(with event: NSEvent) {
        var record = pointerRecord(event, .mouseMoved)
        record.pressedMouseButtons = UInt(NSEvent.pressedMouseButtons)
        controller?.deliver(record)
    }

    override func mouseEntered(with event: NSEvent) {
        controller?.deliver(pointerRecord(event, .mouseEntered))
    }

    override func mouseExited(with event: NSEvent) {
        controller?.deliver(pointerRecord(event, .mouseExited))
    }

    override func scrollWheel(with event: NSEvent) {
        var record = pointerRecord(event, .scrollWheel)
        record.scrollingDeltaX = event.scrollingDeltaX
        record.scrollingDeltaY = event.scrollingDeltaY
        record.hasPreciseScrollingDeltas = event.hasPreciseScrollingDeltas
        record.phase = event.phase.rawValue
        record.momentumPhase = event.momentumPhase.rawValue
        controller?.deliver(record)
    }

    override func magnify(with event: NSEvent) {
        var record = pointerRecord(event, .magnify)
        record.magnification = event.magnification
        record.phase = event.phase.rawValue
        controller?.deliver(record)
    }

    override func rotate(with event: NSEvent) {
        var record = pointerRecord(event, .rotate)
        record.rotation = Double(event.rotation)
        record.phase = event.phase.rawValue
        controller?.deliver(record)
    }

    override func keyDown(with event: NSEvent) { deliverKey(event, .keyDown) }
    override func keyUp(with event: NSEvent) { deliverKey(event, .keyUp) }

    override func flagsChanged(with event: NSEvent) {
        var record = MacInputRecord(kind: .flagsChanged)
        record.timestamp = event.timestamp
        record.modifierFlags = event.modifierFlags.rawValue
        record.keyCode = event.keyCode
        controller?.deliver(record)
    }

    /// Location, time, and modifiers: what every pointer-like event carries.
    /// Button, click, and character properties raise for event types that do
    /// not carry them, so each caller reads only its own.
    private func pointerRecord(_ event: NSEvent, _ kind: MacInputKind) -> MacInputRecord {
        let point = convert(event.locationInWindow, from: nil)
        var record = MacInputRecord(kind: kind)
        record.location = Point(x: Double(point.x), y: Double(point.y))
        record.timestamp = event.timestamp
        record.modifierFlags = event.modifierFlags.rawValue
        return record
    }

    private func deliverButton(_ event: NSEvent, _ kind: MacInputKind) {
        var record = pointerRecord(event, kind)
        record.buttonNumber = event.buttonNumber
        record.clickCount = event.clickCount
        record.pressure = Double(event.pressure)
        record.pressedMouseButtons = UInt(NSEvent.pressedMouseButtons)
        controller?.deliver(record)
    }

    private func deliverKey(_ event: NSEvent, _ kind: MacInputKind) {
        var record = MacInputRecord(kind: kind)
        record.timestamp = event.timestamp
        record.modifierFlags = event.modifierFlags.rawValue
        record.keyCode = event.keyCode
        record.characters = event.characters
        record.isARepeat = event.isARepeat
        controller?.deliver(record)
    }
}
#endif
