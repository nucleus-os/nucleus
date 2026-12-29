import DesktopClient
import FoundationClient
import PortableAuthoringClient
import SessionProtocolClient
import Testing

@Test
func foundationFacadeConstructsCanonicalValues() {
    let rect = makeFoundationValues()
    #expect(makePortableColor().a == 1)
    #expect(makePortableTiming(curve: .linear).curve == .linear)
    #expect(rect.size.width == 40)
    let (frame, transform) = portableGeometry(origin: rect.origin, size: rect.size, angle: 0)
    #expect(frame == rect)
    #expect(transform == .identity)
    #expect(editPortableText() == "aéb")
    #expect(makePointPayload()?.count == 28)
}

@Test
@MainActor
func deploymentProductsExposeTheirSupportedContracts() {
    #expect(makeSessionMilestone() == .compositorReady)
    let input = makeDesktopInput(surface: .init(rawValue: 7))
    #expect(input.surfaceID?.rawValue == 7)
    #expect(input.text == "é")
    _ = makeDesktopHost
    _ = makeDesktopConfiguration()
    _ = makePortableViewHierarchy()
}

@Test
@MainActor
func dragPreservesBinaryContent() async throws {
    let bytes: [UInt8] = [0, 255, 128]
    let received = try await portableDragBytes(bytes)
    #expect(received == bytes)
}
