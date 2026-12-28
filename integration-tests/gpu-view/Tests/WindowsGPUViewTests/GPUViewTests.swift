import GPUViewTestSupport
import Testing

/// `GPUView` on Windows. `GPUViewChecks` holds what every platform shares.
@MainActor
@Suite(.serialized) struct GPUViewTests {
    @Test func aViewDrawsOnceFollowsItsSizeAndRests() async throws {
        try await GPUViewChecks.drawsOnceFollowsItsSizeAndRests(on: VulkanRenderer())
    }

    @Test func anAnimationEndsOnItsLastFrame() async throws {
        try await GPUViewChecks.animationEndsOnItsLastFrame(on: VulkanRenderer())
    }

    @Test func framesBindAnyNumberOfTimes() async throws {
        try await GPUViewChecks.framesBindAnyNumberOfTimes(on: VulkanRenderer())
    }

    @Test(arguments: GPUViewChecks.coverages)
    func softEdgesBlendAsTheWindowDoes(coverage: Float) async throws {
        try await GPUViewChecks.softEdgesBlendAsTheWindowDoes(
            coverage: coverage, on: VulkanRenderer())
    }

    @Test func aBusyGPUNeverHoldsUpTheUIActor() async throws {
        try await GPUViewChecks.busyGPUNeverHoldsUpTheUIActor(on: VulkanRenderer())
    }

    @Test func missingShadersFailOncePerAttempt() async throws {
        try await GPUViewChecks.missingShadersFailOncePerAttempt(on: VulkanRenderer())
    }
}
