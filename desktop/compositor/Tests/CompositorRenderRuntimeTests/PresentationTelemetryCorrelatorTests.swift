import Renderer
import Testing

@testable import CompositorRenderRuntime
@testable import CompositorRendererLinux

private func frame(outputID: UInt64, serial: UInt64) -> RenderFrameTelemetry {
    var value = RenderFrameTelemetry()
    value.outputID = outputID
    value.frameSerial = serial
    return value
}

@Test func aFlipCarriesItsFramesAcceptanceAndFences() {
    var correlator = PresentationTelemetryCorrelator()
    let accepted = correlator.accept(
        frame(outputID: 7, serial: 42), atomicCommitAcceptedNs: 1_000)
    #expect(accepted.frame.frameSerial == 42)

    var fences = CompositeFenceTelemetry()
    fences.clientAcquireFenceCount = 2
    fences.latestClientAcquireSignalNs = 1_400
    fences.renderCompleteNs = 1_600
    let presented = correlator.notePageflip(
        outputID: 7, frameSerial: 42, pageflipNs: 2_000, fenceTelemetry: fences)
    #expect(presented?.frame.outputID == 7)
    #expect(presented?.atomicCommitAcceptedNs == 1_000)
    #expect(presented?.pageflipNs == 2_000)
    #expect(presented?.fenceTelemetry == fences)
}

@Test func serialMatchingIsIndependentAcrossOutputs() {
    var correlator = PresentationTelemetryCorrelator()
    _ = correlator.accept(frame(outputID: 10, serial: 1), atomicCommitAcceptedNs: 100)
    _ = correlator.accept(frame(outputID: 20, serial: 2), atomicCommitAcceptedNs: 200)

    #expect(
        correlator.notePageflip(
            outputID: 20, frameSerial: 2, pageflipNs: 300)?.atomicCommitAcceptedNs == 200)
    #expect(
        correlator.notePageflip(
            outputID: 10, frameSerial: 1, pageflipNs: 400)?.atomicCommitAcceptedNs == 100)
}

@Test func directScanoutSerialZeroCannotShiftCompositeTelemetry() {
    var correlator = PresentationTelemetryCorrelator()
    _ = correlator.accept(frame(outputID: 5, serial: 9), atomicCommitAcceptedNs: 900)
    #expect(
        correlator.notePageflip(outputID: 5, frameSerial: 0, pageflipNs: 1_000) == nil)
    #expect(
        correlator.notePageflip(
            outputID: 5, frameSerial: 9, pageflipNs: 1_100)?.frame.frameSerial == 9)
}

@Test func staleUnknownAndDiscardedPageflipsMatchNoFrame() {
    var correlator = PresentationTelemetryCorrelator()
    _ = correlator.accept(frame(outputID: 1, serial: 11), atomicCommitAcceptedNs: 100)

    #expect(correlator.notePageflip(outputID: 1, frameSerial: 10, pageflipNs: 150) == nil)
    #expect(correlator.notePageflip(outputID: 2, frameSerial: 11, pageflipNs: 175) == nil)
    #expect(
        correlator.notePageflip(
            outputID: 1, frameSerial: 11, pageflipNs: 200)?.frame.frameSerial == 11)
    #expect(correlator.notePageflip(outputID: 1, frameSerial: 11, pageflipNs: 250) == nil)

    _ = correlator.accept(frame(outputID: 1, serial: 12), atomicCommitAcceptedNs: 300)
    correlator.discard(outputID: 1, frameSerial: 12)
    #expect(correlator.notePageflip(outputID: 1, frameSerial: 12, pageflipNs: 350) == nil)
}
