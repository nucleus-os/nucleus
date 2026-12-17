import Testing
@testable import CompositorInput

@MainActor
struct VirtualKeymapTests {
    @Test func preparedMapInstallsOnceWithFreshState() throws {
        let keyboard = try #require(XkbKeyboard())
        let size = keyboard.keymapSize
        guard let descriptor = keyboard.duplicateKeymapDescriptor() else {
            Issue.record("no sealed keymap")
            return
        }
        let map = try descriptor.withBorrowedDescriptor { fd in
            let raw = fd.rawValue
            #expect(PreparedKeymap.read(descriptor: raw, size: size + 1) == nil)
            #expect(PreparedKeymap.read(descriptor: raw, size: size - 1) == nil)
            #expect(PreparedKeymap.read(descriptor: raw, size: UInt32.max) == nil)
            return try #require(PreparedKeymap.read(descriptor: raw, size: size))
        }
        keyboard.updateKey(evdevKeycode: 42, pressed: true, seatKeyCount: nil)
        #expect(!keyboard.pressedEvdevKeys().isEmpty)
        #expect(keyboard.installKeymap(map))
        #expect(keyboard.pressedEvdevKeys().isEmpty)
        #expect(!keyboard.installKeymap(map))
        #expect(keyboard.keymapSize > 0)
    }
}
