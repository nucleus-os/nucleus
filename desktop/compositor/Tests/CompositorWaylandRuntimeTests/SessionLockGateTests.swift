import CompositorDisplayPlanning
import CompositorServer
import Testing

@testable import CompositorWaylandRuntime

@MainActor
@Suite struct SessionLockGateTests {
    private func frame(_ output: UInt64, _ generation: UInt64, _ serial: UInt64)
        -> DisplaySubmissionID
    {
        .init(outputID: output, outputGeneration: generation, serial: serial)
    }

    @Test func onlyLockedSubmissionsOnTheCurrentBindingsCoverTheSession() throws {
        let gate = SessionLockGate(server: BitmeadowCompositorServer())
        gate.applyBindings([1: 10, 2: 20])
        gate.begin()
        let lock = try #require(gate.activeGeneration)
        gate.finish(frame(1, 10, 1), presented: true)
        gate.submitted(frame(2, 20, 2), lockGeneration: lock)
        gate.finish(frame(2, 20, 2), presented: true)
        #expect(!gate.takeAcknowledgement())

        // A rejection has no submission, a discard has no presentation.
        gate.submitted(frame(1, 10, 3), lockGeneration: lock)
        gate.finish(frame(1, 10, 3), presented: false)
        gate.finish(frame(1, 10, 3), presented: true)
        #expect(!gate.takeAcknowledgement())
        gate.submitted(frame(1, 10, 4), lockGeneration: lock)
        gate.applyBindings([1: 11, 2: 20])
        gate.submitted(frame(1, 11, 4), lockGeneration: lock)
        gate.finish(frame(1, 10, 4), presented: true)
        #expect(!gate.takeAcknowledgement())
        gate.submitted(frame(1, 11, 6), lockGeneration: lock)
        #expect(!gate.takeAcknowledgement())
        gate.finish(frame(1, 11, 4), presented: true)
        #expect(gate.takeAcknowledgement())
        gate.finish(frame(1, 11, 6), presented: true)
        #expect(!gate.takeAcknowledgement())
    }

    @Test func aReplacementLockAndVTReturnNeedFreshCoverage() throws {
        let gate = SessionLockGate(server: BitmeadowCompositorServer())
        gate.applyBindings([1: 1, 2: 2])
        gate.begin()
        let old = try #require(gate.activeGeneration)
        #expect(gate.end())
        gate.begin()
        let current = try #require(gate.activeGeneration)
        gate.submitted(frame(1, 1, 1), lockGeneration: old)
        gate.finish(frame(1, 1, 1), presented: true)
        gate.submitted(frame(2, 2, 2), lockGeneration: current)
        gate.finish(frame(2, 2, 2), presented: true)
        #expect(!gate.takeAcknowledgement())
        gate.invalidateCoverage()
        gate.submitted(frame(1, 1, 3), lockGeneration: current)
        gate.finish(frame(1, 1, 3), presented: true)
        #expect(!gate.takeAcknowledgement())
        gate.applyBindings([1: 1])
        #expect(gate.takeAcknowledgement())
    }

    @Test func headlessAcknowledgementRequiresAConfirmedInventory() {
        let gate = SessionLockGate(server: BitmeadowCompositorServer())
        gate.begin()
        #expect(!gate.takeAcknowledgement())
        gate.applyBindings([:])
        #expect(gate.takeAcknowledgement())
        #expect(!gate.takeAcknowledgement())
    }
}
