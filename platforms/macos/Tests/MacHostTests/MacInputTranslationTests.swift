#if os(macOS)
import MacHost
import BitmeadowUI
import UITestSupport
import Testing

/// AppKit event values translate into BitmeadowUI events with no window server:
/// each test feeds the values the view reads from an `NSEvent`.
@Suite struct MacInputTranslationTests {
    @Test @MainActor func editorAndVirtualListShareKeyboardFocus() throws {
        let scene = WindowScene(inMemoryWindows: [])
        let (window, editor, list) = try scene.uiContext.construct {
            let window = Window(title: "Observations")
            let content = View()
            let editor = TextField()
            let list = ListView()
            editor.frame = Rect(x: 0, y: 0, width: 300, height: 44)
            list.frame = Rect(x: 0, y: 44, width: 300, height: 120)
            list.rowHeight = 60
            list.makeRow = { View() }
            list.applySnapshot(try CollectionSnapshot(ids: Array(0..<14)))
            list.itemSearchText = { $0.id == CollectionItemID(6) ? "Pacific" : "Reef" }
            content.addSubview(editor)
            content.addSubview(list)
            window.setContentView(content)
            window.setFrame(Rect(x: 0, y: 0, width: 300, height: 164))
            window.orderFront()
            return (window, editor, list)
        }
        scene.addWindow(window)
        scene.transition(to: .active)
        MacInputTranslation.setKey(true, for: window)
        try #require(window.makeFirstResponder(editor))
        func press(_ code: UInt16, _ text: String, shift: Bool = false) {
            for kind in [MacInputKind.keyDown, .keyUp] {
                MacInputTranslation.deliver(
                    MacInputRecord(
                        kind: kind, modifierFlags: shift ? MacModifierFlag.shift : 0,
                        keyCode: code, characters: text), to: window)
            }
        }
        press(0xFF, "é")
        press(0x30, "\t")
        try #require(window.firstResponder === list)
        press(0x77, "\u{F72B}")
        #expect(list.selectedItemIDs == [CollectionItemID(13)])
        #expect(list.contentOffset.y > 0)
        press(0x7E, "\u{F700}")
        #expect(list.selectedItemIDs == [CollectionItemID(12)])
        press(0x73, "\u{F729}")
        #expect(list.selectedItemIDs == [CollectionItemID(0)])
        #expect(list.contentOffset.y == 0)
        press(0x0C, "p")
        #expect(list.selectedItemIDs == [CollectionItemID(6)])
        press(0x30, "\u{19}", shift: true)
        #expect(window.firstResponder === editor)
        #expect(editor.stringValue == "é")
        try scene.disconnect()
    }

    @Test @MainActor func routedKeysAndCompositionFollowWindowFocus() throws {
        let replay = ResponderReplay()
        try replay.verify(
            focus: { MacInputTranslation.setKey($0, for: replay.window) },
            key: { key, text in
                let code: UInt16 =
                    switch key {
                    case .letterA: 0x00
                    case .leftArrow: 0x7B
                    case .unknown: 0xFF
                    default: preconditionFailure("unexpected replay key")
                    }
                MacInputTranslation.deliver(
                    MacInputRecord(kind: .keyDown, keyCode: code, characters: text),
                    to: replay.window)
            })
    }

    private func translate(_ record: MacInputRecord) throws -> Event {
        try #require(MacInputTranslation.event(record))
    }

    @Test func aClickCarriesItsButtonLocationClickCountAndModifiers() throws {
        let down = try translate(
            MacInputRecord(
                kind: .mouseDown, location: Point(x: 12, y: 34), timestamp: 2.5,
                modifierFlags: MacModifierFlag.command | MacModifierFlag.shift,
                buttonNumber: 0, pressedMouseButtons: 0b1, clickCount: 2, pressure: 1))
        #expect(down.type == .pointerDown)
        #expect(down.location == Point(x: 12, y: 34))
        #expect(down.timestampNanoseconds == 2_500_000_000)
        #expect(down.modifierFlags == [.command, .shift])
        #expect(down.button == .left)
        #expect(down.activeButtons == .left)
        #expect(down.clickCount == 2)
        #expect(down.pressure == 1)
        #expect(down.pointerTool == .mouse)

        let up = try translate(
            MacInputRecord(kind: .mouseUp, buttonNumber: 1, clickCount: 1))
        #expect(up.type == .pointerUp)
        #expect(up.button == .right)
        #expect(up.activeButtons.isEmpty)
    }

    @Test func otherButtonsKeepAppKitOrdering() throws {
        let back = try translate(
            MacInputRecord(kind: .mouseDown, buttonNumber: 3, pressedMouseButtons: 0b1000))
        #expect(back.button == .back)
        #expect(back.activeButtons == .back)
        let forward = try translate(MacInputRecord(kind: .mouseDown, buttonNumber: 4))
        #expect(forward.button == .forward)
    }

    @Test func movementIsADragWhileAButtonIsHeld() throws {
        #expect(try translate(MacInputRecord(kind: .mouseMoved)).type == .pointerMoved)
        #expect(
            try translate(MacInputRecord(kind: .mouseMoved, pressedMouseButtons: 0b1)).type
                == .pointerDragged)
        let drag = try translate(
            MacInputRecord(kind: .mouseDragged, buttonNumber: 0, pressedMouseButtons: 0b1))
        #expect(drag.type == .pointerDragged)
        #expect(drag.clickCount == 0)
        #expect(try translate(MacInputRecord(kind: .mouseEntered)).type == .pointerEntered)
        #expect(try translate(MacInputRecord(kind: .mouseExited)).type == .pointerExited)
    }

    @Test func everyModifierFlagMaps() {
        let all =
            MacModifierFlag.shift | MacModifierFlag.control | MacModifierFlag.option
            | MacModifierFlag.command | MacModifierFlag.capsLock
            | MacModifierFlag.numericPad | MacModifierFlag.function
        #expect(
            MacInputTranslation.modifierFlags(all)
                == [.shift, .control, .option, .command, .capsLock, .numericPad, .function])
        #expect(MacInputTranslation.modifierFlags(0).isEmpty)
    }

    // MARK: Scrolling

    @Test func trackpadScrollingForwardsItsPhaseAndFlipsToOffsetDirection() throws {
        let began = try translate(
            MacInputRecord(
                kind: .scrollWheel, scrollingDeltaX: 3, scrollingDeltaY: -8,
                hasPreciseScrollingDeltas: true, phase: MacEventPhase.began))
        #expect(began.type == .scrollWheel)
        #expect(began.scrollPhase == .began)
        #expect(began.scrollMomentumPhase == .none)
        #expect(began.scrollSource == .finger)
        #expect(began.hasPreciseScrollingDeltas)
        // Content moving up (negative) scrolls the offset down (positive).
        #expect(began.scrollDeltaX == -3)
        #expect(began.scrollDeltaY == 8)
        #expect(began.scrollDetentsY == 0)
        #expect(began.deliversScrollMomentum)

        let changed = try translate(
            MacInputRecord(
                kind: .scrollWheel, hasPreciseScrollingDeltas: true,
                phase: MacEventPhase.changed))
        #expect(changed.scrollPhase == .changed)
        let stationary = try translate(
            MacInputRecord(
                kind: .scrollWheel, hasPreciseScrollingDeltas: true,
                phase: MacEventPhase.stationary))
        #expect(stationary.scrollPhase == .changed)
        let ended = try translate(
            MacInputRecord(
                kind: .scrollWheel, hasPreciseScrollingDeltas: true,
                phase: MacEventPhase.ended))
        #expect(ended.scrollPhase == .ended)
        let cancelled = try translate(
            MacInputRecord(
                kind: .scrollWheel, hasPreciseScrollingDeltas: true,
                phase: MacEventPhase.cancelled))
        #expect(cancelled.scrollPhase == .cancelled)
    }

    @Test func momentumComesFromAppKitAfterTheGesture() throws {
        let momentum = try translate(
            MacInputRecord(
                kind: .scrollWheel, scrollingDeltaY: -20, hasPreciseScrollingDeltas: true,
                momentumPhase: MacEventPhase.changed))
        #expect(momentum.scrollPhase == .none)
        #expect(momentum.scrollMomentumPhase == .changed)
        #expect(momentum.scrollSource == .finger)
        #expect(momentum.scrollDeltaY == 20)
        let ended = try translate(
            MacInputRecord(
                kind: .scrollWheel, hasPreciseScrollingDeltas: true,
                momentumPhase: MacEventPhase.ended))
        #expect(ended.scrollMomentumPhase == .ended)
    }

    @Test func aRestingTouchArrivesAsAScrollThatMayBegin() throws {
        let resting = try translate(
            MacInputRecord(
                kind: .scrollWheel, hasPreciseScrollingDeltas: true,
                phase: MacEventPhase.mayBegin))
        #expect(resting.type == .scrollWheel)
        #expect(resting.scrollPhase == .mayBegin)
        #expect(resting.scrollSource == .finger)
        #expect(resting.scrollDeltaX == 0 && resting.scrollDeltaY == 0)
        #expect(!resting.isContinuous)
    }

    @Test func aLineWheelScrollsByDetentsWithoutPlatformMomentum() throws {
        let wheel = try translate(
            MacInputRecord(kind: .scrollWheel, scrollingDeltaY: 2))
        #expect(wheel.scrollSource == .wheel)
        #expect(!wheel.hasPreciseScrollingDeltas)
        #expect(wheel.scrollDetentsY == -2)
        #expect(wheel.scrollDistance(lineHeight: 10) == Point(x: 0, y: -20))
        #expect(!wheel.deliversScrollMomentum)
    }

    @Test func aSmoothMouseWithoutGesturePhasesIsContinuous() throws {
        let smooth = try translate(
            MacInputRecord(kind: .scrollWheel, scrollingDeltaY: 4, hasPreciseScrollingDeltas: true))
        #expect(smooth.scrollSource == .continuous)
        #expect(!smooth.deliversScrollMomentum)
        #expect(smooth.scrollDistance(lineHeight: 40) == Point(x: 0, y: -4))
    }

    // MARK: Gestures

    @Test func magnifyCarriesMagnificationAndPhase() throws {
        let began = try translate(
            MacInputRecord(
                kind: .magnify, location: Point(x: 5, y: 6), phase: MacEventPhase.began,
                magnification: 0.125))
        #expect(began.type == .magnify)
        #expect(began.magnification == 0.125)
        #expect(began.rotation == 0)
        #expect(began.scrollPhase == .began)
        #expect(began.location == Point(x: 5, y: 6))
        #expect(began.isPointerEvent)
        let ended = try translate(
            MacInputRecord(kind: .magnify, phase: MacEventPhase.ended, magnification: -0.05))
        #expect(ended.magnification == -0.05)
        #expect(ended.scrollPhase == .ended)
    }

    @Test func rotateCarriesDegreesAndPhase() throws {
        let rotate = try translate(
            MacInputRecord(kind: .rotate, phase: MacEventPhase.changed, rotation: 12.5))
        #expect(rotate.type == .rotate)
        #expect(rotate.rotation == 12.5)
        #expect(rotate.magnification == 0)
        #expect(rotate.scrollPhase == .changed)
        #expect(
            MacInputTranslation.event(
                MacInputRecord(kind: .rotate, phase: MacEventPhase.mayBegin)) == nil)
    }

    // MARK: Keyboard

    @Test func virtualKeyCodesNameKeysIndependentOfLayout() throws {
        let cases: [(UInt16, PhysicalKey)] = [
            (0x00, .letterA), (0x0B, .letterB), (0x0C, .letterQ), (0x06, .letterZ),
            (0x12, .digit1), (0x1D, .digit0), (0x17, .digit5), (0x16, .digit6),
            (0x24, .return), (0x4C, .return), (0x30, .tab), (0x31, .space),
            (0x33, .delete), (0x75, .forwardDelete), (0x35, .escape), (0x72, .insert),
            (0x7B, .leftArrow), (0x7C, .rightArrow), (0x7D, .downArrow), (0x7E, .upArrow),
            (0x73, .home), (0x77, .end), (0x74, .pageUp), (0x79, .pageDown),
            (0x1B, .minus), (0x18, .equal), (0x2C, .slash), (0x32, .grave),
            (0x7A, .f1), (0x78, .f2), (0x63, .f3), (0x76, .f4), (0x6F, .f12),
        ]
        for (code, key) in cases {
            let event = try translate(MacInputRecord(kind: .keyDown, keyCode: code))
            #expect(event.keyCode == key, "virtual key \(code)")
        }
        // Modifier keys and unassigned codes are not named keys.
        #expect(try translate(MacInputRecord(kind: .keyDown, keyCode: 0x37)).keyCode == .unknown)
        let unknown = try translate(MacInputRecord(kind: .keyDown, keyCode: 0xFF, characters: "é"))
        #expect(unknown.keyCode == .unknown)
        #expect(unknown.characters == "é")
    }

    @Test func keyEventsCarryTypedTextAndRepeat() throws {
        let typed = try translate(
            MacInputRecord(
                kind: .keyDown, modifierFlags: MacModifierFlag.shift, keyCode: 0x00,
                characters: "A", isARepeat: true))
        #expect(typed.type == .keyDown)
        #expect(typed.characters == "A")
        #expect(typed.isARepeat)
        #expect(typed.modifierFlags == .shift)
        #expect(typed.isKeyEvent)

        // AppKit spells arrow and function keys as private-use characters.
        let arrow = try translate(
            MacInputRecord(kind: .keyDown, keyCode: 0x7E, characters: "\u{F700}"))
        #expect(arrow.keyCode == .upArrow)
        #expect(arrow.characters == nil)

        let up = try translate(
            MacInputRecord(kind: .keyUp, keyCode: 0x00, characters: "a", isARepeat: true))
        #expect(up.type == .keyUp)
        #expect(!up.isARepeat)

        let flags = try translate(
            MacInputRecord(
                kind: .flagsChanged, modifierFlags: MacModifierFlag.option, keyCode: 0x3A))
        #expect(flags.type == .flagsChanged)
        #expect(flags.modifierFlags == .option)
        #expect(flags.characters == nil)
    }
}
#endif
