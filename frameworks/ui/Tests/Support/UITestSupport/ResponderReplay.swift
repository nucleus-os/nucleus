import BitmeadowUI
import Testing

/// The native adapter supplies focus transitions and key records for
/// the same retained window. Hardware positions and text are independent.
@MainActor
package struct ResponderReplay {
    package let window: Window
    private let scene: WindowScene
    private let field: TextField

    package init() {
        let scene = WindowScene(inMemoryWindows: [])
        let (window, field) = scene.uiContext.construct {
            let window = Window(title: "Input")
            let field = TextField()
            window.setContentView(field)
            window.setFrame(Rect(x: 0, y: 0, width: 200, height: 32))
            window.orderFront()
            return (window, field)
        }
        scene.addWindow(window)
        scene.transition(to: .active)
        self.scene = scene
        self.window = window
        self.field = field
    }

    package func verify(
        focus: (Bool) -> Void,
        key: (PhysicalKey, String?) -> Void
    ) throws {
        focus(true)
        try #require(scene.keyWindow === window)
        try #require(window.makeFirstResponder(field))
        key(.letterA, "q")
        key(.unknown, "é")
        key(.leftArrow, nil)
        key(.letterA, "a")
        #expect(field.stringValue == "qaé")
        let tree = scene.accessibilityTree
        tree.publish()
        let id = field.accessibilityID
        #expect(tree.snapshot.nodes[id]?.value == "qaé")
        field.setMarkedText("に", selectedRange: nil)
        try #require(field.hasMarkedText)
        focus(false)
        #expect(scene.keyWindow == nil)
        #expect(!field.hasMarkedText)
        #expect(field.stringValue == "qaé")
        focus(true)
        #expect(tree.perform(.init(target: id, action: .focus)))
        field.setMarkedText("ほん", selectedRange: nil)
        try #require(field.hasMarkedText)
        try scene.disconnect()
        #expect(!field.hasMarkedText)
        #expect(window.textInputContext.activeClient == nil)
        #expect(tree.publish().removed.contains(id))
        #expect(!tree.perform(.init(target: id, action: .focus)))
        focus(true)
        key(.unknown, "late")
        #expect(scene.windows.isEmpty)
        #expect(field.stringValue == "qaé")
    }
}
