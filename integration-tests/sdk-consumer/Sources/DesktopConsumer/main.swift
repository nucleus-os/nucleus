import NucleusDesktop
import NucleusSessionProtocol
import Renderer

precondition(FrameDriver(frames: 3).frames == 3)
let input = ApplicationInputEvent(
    kind: .keyDown, surfaceID: .init(rawValue: 7), key: .unknown, text: "é")
precondition(input.surfaceID?.rawValue == 7 && input.text == "é")
_ = NucleusDesktopHostConfiguration()
let inherited = try SessionReadinessReporter.inherited(role: .shell, arguments: [])
precondition(inherited == nil)
let transform = GlobalToOutputTransform(
    outputLogicalOriginX: 100, outputLogicalOriginY: 50, scale: 2)
let region = transform.rect(GlobalLogicalRect(x: 101, y: 52, width: 6, height: 8))
precondition(region == OutputPixelRect(x: 2, y: 4, width: 12, height: 16))

let clipboard = Pasteboard(adapter: InMemoryPasteboardAdapter())
try await clipboard.writeString("é")
let pasted = try await clipboard.readString()
precondition(pasted == input.text)
clipboard.shutdown()
do {
    _ = try await clipboard.readString()
    fatalError("Pasteboard remained available after shutdown")
} catch PasteboardFailure.unavailable {}
print("Desktop input, output coordinates, pasteboard and standalone shell startup verified")

// Compile the handles an application keeps across callbacks without opening a display.
@MainActor
func closeSurfaces(
    window: NucleusDesktopWindow, popup: NucleusDesktopPopup, child: NucleusDesktopSubsurface
) {
    child.close()
    popup.close()
    window.close()
}
