internal import CompositorRendererLinux
internal import Renderer

struct AcceptedCompositeFrame: Equatable {
    let frame: RenderFrameTelemetry
    let atomicCommitAcceptedNs: UInt64
}

struct PresentedCompositeFrame: Equatable {
    let frame: RenderFrameTelemetry
    let atomicCommitAcceptedNs: UInt64
    let pageflipNs: UInt64
    let fenceTelemetry: CompositeFenceTelemetry
}

/// Holds each accepted composed frame until its flip, by its exact output and
/// serial. A client buffer on the plane flips as serial zero, which no composed
/// frame has.
struct PresentationTelemetryCorrelator {
    private struct Key: Hashable {
        let outputID: UInt64
        let frameSerial: UInt64
    }

    private var acceptedFrames: [Key: AcceptedCompositeFrame] = [:]

    mutating func accept(
        _ frame: RenderFrameTelemetry, atomicCommitAcceptedNs: UInt64
    ) -> AcceptedCompositeFrame {
        let accepted = AcceptedCompositeFrame(
            frame: frame, atomicCommitAcceptedNs: atomicCommitAcceptedNs)
        acceptedFrames[Key(outputID: frame.outputID, frameSerial: frame.frameSerial)] = accepted
        return accepted
    }

    mutating func notePageflip(
        outputID: UInt64, frameSerial: UInt64, pageflipNs: UInt64,
        fenceTelemetry: CompositeFenceTelemetry = CompositeFenceTelemetry()
    ) -> PresentedCompositeFrame? {
        let key = Key(outputID: outputID, frameSerial: frameSerial)
        guard let accepted = acceptedFrames.removeValue(forKey: key) else { return nil }
        return PresentedCompositeFrame(
            frame: accepted.frame,
            atomicCommitAcceptedNs: accepted.atomicCommitAcceptedNs,
            pageflipNs: pageflipNs,
            fenceTelemetry: fenceTelemetry)
    }

    mutating func discard(outputID: UInt64, frameSerial: UInt64) {
        acceptedFrames[Key(outputID: outputID, frameSerial: frameSerial)] = nil
    }
}
