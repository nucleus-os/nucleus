import DesktopClient
import FoundationClient
import PortableAuthoringClient
import SessionProtocolClient
import Testing

@Test
func foundationFacadeConstructsCanonicalValues() {
    let (color, rect) = makeFoundationValues()
    #expect(color.a == 1)
    #expect(rect.size.width == 40)
    let (frame, transform) = portableGeometry(origin: rect.origin, size: rect.size, angle: 0)
    #expect(frame == rect)
    #expect(transform == .identity)
    #expect(makePointPayload()?.count == 28)
}

@Test
@MainActor
func deploymentProductsExposeTheirSupportedContracts() {
    #expect(makeSessionMilestone() == .compositorReady)
    _ = makeDesktopConfiguration()
    _ = makePortableViewHierarchy
}
