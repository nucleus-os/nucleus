import NucleusPresentationBackendContractTestSupport
import Testing

@testable import NucleusCompositorRendererLinux

private struct DRMScanoutContractAdapter:
    PresentationBackendContractState
{
    private final class Buffer {}
    private let output = DrmOutputTests.makeOutput()
    private weak var tracked: Buffer?
    private var acquired: Buffer?
    private var paused = false
    private var removed = false

    var exposesOutput: Bool {
        !paused && !removed
    }

    var acceptsFrame: Bool {
        exposesOutput && acquired == nil && output.lifecycleState.admitsScanoutCommit
    }

    var resourceIsReusable: Bool {
        tracked == nil
    }

    mutating func acquire() {
        acquired = Buffer()
        tracked = acquired
    }

    mutating func submit() {
        guard let acquired else { return }
        output.noteScanoutCommitAccepted(retaining: acquired)
        self.acquired = nil
    }

    mutating func completePresentation() {
        _ = output.notePageFlipComplete()
    }

    mutating func replacePresentedResource() {
        output.noteScanoutCommitAccepted(retaining: Buffer())
    }

    mutating func pause() {
        paused = true
    }

    mutating func resume() {
        guard !removed else { return }
        paused = false
    }

    mutating func removeOutput() {
        removed = true
        paused = true
        if output.beginRetirement() { output.noteScanoutDisabled() }
    }
}

@Suite
struct DRMScanoutPresenterContractTests {
    @Test
    func satisfiesSharedPresentationBackendContract() {
        #expect(
            validatePresentationBackendContract(
                DRMScanoutContractAdapter()
            ).isEmpty)
    }
}
