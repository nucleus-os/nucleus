// Touch and pen samples, as the host reads them of WM_POINTER messages, to
// BitmeadowUI events.

import BitmeadowUI
import Testing
import WindowsTranslation

struct WindowsPointerTranslationTests {
    private static let inRange: UInt32 = 0x2
    private static let contact = inRange | WindowsPointerSample.inContact

    private func sample(
        _ device: WindowsPointerSample.Device, _ message: WindowsPointerSample.Message,
        id: UInt32 = 7, flags: UInt32, penFlags: UInt32 = 0, pressure: UInt32 = 0
    ) -> WindowsPointerSample {
        WindowsPointerSample(
            device: device, message: message, pointerID: id, sourceDevice: 0x51,
            location: Point(x: 10, y: 20), timestampNanoseconds: 5, flags: flags,
            penFlags: penFlags, pressure: pressure)
    }

    private func types(_ sample: WindowsPointerSample) -> [EventType] {
        WindowsPointerTranslation.events(sample).map(\.type)
    }

    @Test("A finger touches, moves and lifts as one sequence of its own")
    func touchSequence() throws {
        let down = try #require(
            WindowsPointerTranslation.events(sample(.touch, .down, id: 3, flags: Self.contact))
                .first)
        #expect(down.type == .touchDown)
        #expect(down.sequenceID == InputSequenceID(rawValue: 3))
        #expect(down.deviceID == InputDeviceID(rawValue: 0x51))
        #expect(down.pointerTool == .finger)
        #expect(down.location == Point(x: 10, y: 20))

        #expect(types(sample(.touch, .update, flags: Self.contact)) == [.touchMoved])
        #expect(types(sample(.touch, .up, flags: Self.inRange)) == [.touchUp])
        // Two fingers are two sequences.
        let second = WindowsPointerTranslation.events(
            sample(.touch, .down, id: 4, flags: Self.contact))
        #expect(second.first?.sequenceID == InputSequenceID(rawValue: 4))
    }

    @Test("A touch Windows ends, or one another window takes, is cancelled")
    func touchCancelled() {
        let canceled = Self.contact | WindowsPointerSample.canceled
        #expect(types(sample(.touch, .update, flags: canceled)) == [.touchCancelled])
        #expect(
            types(sample(.touch, .up, flags: WindowsPointerSample.canceled)) == [.touchCancelled])
        #expect(types(sample(.touch, .captureLost, flags: 0)) == [.touchCancelled])
    }

    @Test("A finger out of contact, entering or leaving moves nothing")
    func touchHover() {
        #expect(types(sample(.touch, .update, flags: Self.inRange)).isEmpty)
        #expect(types(sample(.touch, .entered, flags: Self.inRange)).isEmpty)
        #expect(types(sample(.touch, .left, flags: 0)).isEmpty)
    }

    @Test("A pen hovers, presses with its pressure, drags and lifts")
    func penSequence() throws {
        #expect(types(sample(.pen, .entered, flags: Self.inRange)) == [.pointerEntered])
        let hover = try #require(
            WindowsPointerTranslation.events(sample(.pen, .update, flags: Self.inRange)).first)
        #expect(hover.type == .pointerMoved)
        #expect(hover.activeButtons.isEmpty)
        #expect(hover.pointerTool == .stylus)

        let down = try #require(
            WindowsPointerTranslation.events(
                sample(.pen, .down, flags: Self.contact, pressure: 512)
            ).first)
        #expect(down.type == .pointerDown)
        #expect(down.button == .left)
        #expect(down.activeButtons == [.left])
        #expect(down.pressure == 0.5)
        #expect(down.clickCount == 1)

        let drag = try #require(
            WindowsPointerTranslation.events(
                sample(.pen, .update, flags: Self.contact, pressure: 1024)
            ).first)
        #expect(drag.type == .pointerDragged)
        #expect(drag.pressure == 1)

        let up = try #require(
            WindowsPointerTranslation.events(sample(.pen, .up, flags: Self.inRange)).first)
        #expect(up.type == .pointerUp)
        #expect(up.activeButtons.isEmpty)
        #expect(up.pressure == 0)
        #expect(types(sample(.pen, .left, flags: 0)) == [.pointerExited])
    }

    @Test("The barrel button presses right, and the eraser end erases")
    func penButtons() throws {
        let barrel = try #require(
            WindowsPointerTranslation.events(
                sample(.pen, .down, flags: Self.contact, penFlags: WindowsPointerSample.barrel)
            ).first)
        #expect(barrel.button == .right)
        #expect(barrel.activeButtons == [.right])

        for flag in [WindowsPointerSample.eraser, WindowsPointerSample.inverted] {
            let erasing = WindowsPointerTranslation.events(
                sample(.pen, .down, flags: Self.contact, penFlags: flag))
            #expect(erasing.first?.pointerTool == .eraser)
        }
    }

    @Test("A pen whose contact Windows ends lifts")
    func penCaptureLost() {
        #expect(types(sample(.pen, .captureLost, flags: 0)) == [.pointerUp])
    }
}
