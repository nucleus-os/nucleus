import GPUViewTestSupport
import Testing

/// `GPUView` on Direct3D 12. `GPUViewChecks` holds what every platform shares.
@MainActor
@Suite(.serialized) struct GPUViewTests {
    @Test func aViewDrawsOnceFollowsItsSizeAndRests() async throws {
        try await GPUViewChecks.drawsOnceFollowsItsSizeAndRests(on: Direct3D12Renderer())
    }

    @Test func anAnimationEndsOnItsLastFrame() async throws {
        try await GPUViewChecks.animationEndsOnItsLastFrame(on: Direct3D12Renderer())
    }

    @Test(arguments: GPUViewChecks.coverages)
    func softEdgesBlendAsTheWindowDoes(coverage: Float) async throws {
        try await GPUViewChecks.softEdgesBlendAsTheWindowDoes(
            coverage: coverage, on: Direct3D12Renderer())
    }

    @Test func aBusyGPUNeverHoldsUpTheUIActor() async throws {
        try await GPUViewChecks.busyGPUNeverHoldsUpTheUIActor(on: Direct3D12Renderer())
    }

    @Test func missingShadersFailOncePerAttempt() async throws {
        try await GPUViewChecks.missingShadersFailOncePerAttempt(on: Direct3D12Renderer())
    }
}
