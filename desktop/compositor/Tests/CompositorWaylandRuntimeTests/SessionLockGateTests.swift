import CompositorServer
import Testing

@testable import CompositorWaylandRuntime

@MainActor
@Suite struct SessionLockGateTests {
    @Test func onlyLockedSubmissionsOnTheCurrentBindingsCoverTheSession() throws {
        let gate = SessionLockGate(server: NucleusCompositorServer())
        gate.applyBindings([1: 10, 2: 20])
        gate.begin()
        let lock = try #require(gate.activeGeneration)
        gate.finish(outputID: 1, binding: 10, submission: 1, presented: true)
        gate.submitted(outputID: 2, binding: 20, submission: 2, lockGeneration: lock)
        gate.finish(outputID: 2, binding: 20, submission: 2, presented: true)
        #expect(!gate.takeAcknowledgement())

        // A rejection has no submission, a discard has no presentation.
        gate.submitted(outputID: 1, binding: 10, submission: 3, lockGeneration: lock)
        gate.finish(outputID: 1, binding: 10, submission: 3, presented: false)
        gate.finish(outputID: 1, binding: 10, submission: 3, presented: true)
        #expect(!gate.takeAcknowledgement())
        gate.submitted(outputID: 1, binding: 10, submission: 4, lockGeneration: lock)
        gate.applyBindings([1: 11, 2: 20])
        gate.finish(outputID: 1, binding: 10, submission: 4, presented: true)
        #expect(!gate.takeAcknowledgement())
        gate.submitted(outputID: 1, binding: 11, submission: 5, lockGeneration: lock)
        gate.submitted(outputID: 1, binding: 11, submission: 6, lockGeneration: lock)
        #expect(!gate.takeAcknowledgement())
        gate.finish(outputID: 1, binding: 11, submission: 5, presented: true)
        #expect(gate.takeAcknowledgement())
        gate.finish(outputID: 1, binding: 11, submission: 6, presented: true)
        #expect(!gate.takeAcknowledgement())
    }

    @Test func aReplacementLockAndVTReturnNeedFreshCoverage() throws {
        let gate = SessionLockGate(server: NucleusCompositorServer())
        gate.applyBindings([1: 1, 2: 2])
        gate.begin()
        let old = try #require(gate.activeGeneration)
        #expect(gate.end())
        gate.begin()
        let current = try #require(gate.activeGeneration)
        gate.submitted(outputID: 1, binding: 1, submission: 1, lockGeneration: old)
        gate.finish(outputID: 1, binding: 1, submission: 1, presented: true)
        gate.submitted(outputID: 2, binding: 2, submission: 2, lockGeneration: current)
        gate.finish(outputID: 2, binding: 2, submission: 2, presented: true)
        #expect(!gate.takeAcknowledgement())
        gate.invalidateCoverage()
        gate.submitted(outputID: 1, binding: 1, submission: 3, lockGeneration: current)
        gate.finish(outputID: 1, binding: 1, submission: 3, presented: true)
        #expect(!gate.takeAcknowledgement())
        gate.applyBindings([1: 1])
        #expect(gate.takeAcknowledgement())
    }

    @Test func headlessAcknowledgementRequiresAConfirmedInventory() {
        let gate = SessionLockGate(server: NucleusCompositorServer())
        gate.begin()
        #expect(!gate.takeAcknowledgement())
        gate.applyBindings([:])
        #expect(gate.takeAcknowledgement())
        #expect(!gate.takeAcknowledgement())
    }
}
