import NucleusDesktop
import NucleusSessionProtocol

let input = ApplicationInputEvent(
    kind: .keyDown, surfaceID: .init(rawValue: 7), key: .unknown, text: "é")
precondition(input.surfaceID?.rawValue == 7 && input.text == "é")
_ = NucleusDesktopHostConfiguration()
let inherited = try SessionReadinessReporter.inherited(role: .shell, arguments: [])
precondition(inherited == nil)
print("Desktop input and standalone shell startup verified")
