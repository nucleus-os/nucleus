import NucleusUI
import NucleusUITestSupport
import Testing

@MainActor
@Suite(.uiContext) struct SecureFieldTests {
    @Test func takingFromAFieldEmptiesIt() {
        let field = TextField(string: "hunter2", isSecure: true)
        let secret = field.takeSecureCredential()

        let decoded = unsafe secret.withUnsafeBytes {
            unsafe String(decoding: $0, as: UTF8.self)
        }
        #expect(decoded == "hunter2")
        #expect(field.stringValue.isEmpty)
    }

    /// Taking from a field notifies observers, so a lock screen's status and any
    /// input-method state stay consistent with an emptied field.
    @Test func takingFromAFieldReportsTheChange() {
        let field = TextField(string: "hunter2", isSecure: true)
        var changes = 0
        field.onChange = { _ in changes += 1 }
        _ = field.takeSecureCredential()
        #expect(changes == 1)
    }

    @Test func takingFromAnEmptyFieldYieldsNothing() {
        let field = TextField(string: "", isSecure: true)
        let secret = field.takeSecureCredential()
        let isEmpty = secret.isEmpty
        #expect(isEmpty)
    }
}
