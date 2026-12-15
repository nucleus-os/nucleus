import NucleusDesktop
import NucleusSessionProtocol

let input = ApplicationInputEvent(
    kind: .keyDown, surfaceID: .init(rawValue: 7), key: .unknown, text: "é")
precondition(input.surfaceID?.rawValue == 7 && input.text == "é")
_ = NucleusDesktopHostConfiguration()
let inherited = try SessionReadinessReporter.inherited(role: .shell, arguments: [])
precondition(inherited == nil)
print("Desktop input and standalone shell startup verified")

// Compile the handles an application keeps across callbacks without opening a display.
@MainActor
func closeSurfaces(
    window: NucleusDesktopWindow, popup: NucleusDesktopPopup, child: NucleusDesktopSubsurface
) {
    child.close()
    popup.close()
    window.close()
}
