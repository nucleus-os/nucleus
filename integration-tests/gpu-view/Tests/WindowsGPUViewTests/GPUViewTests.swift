import GPUViewTestSupport
import Testing

/// What the window draws with. An application always draws with Direct3D 12.
enum WindowPath: CaseIterable {
    case direct3D12, vulkan

    @MainActor func renderer() throws -> any GPUViewTestRenderer {
        switch self {
        case .direct3D12: try Direct3D12Renderer()
        case .vulkan: try VulkanRenderer()
        }
    }
}

/// `GPUView` on Windows. `GPUViewChecks` holds what every platform shares.
@MainActor
@Suite(.serialized) struct GPUViewTests {
    @Test(arguments: WindowPath.allCases)
    func aViewDrawsOnceFollowsItsSizeAndRests(path: WindowPath) async throws {
        try await GPUViewChecks.drawsOnceFollowsItsSizeAndRests(on: path.renderer())
    }

    @Test(arguments: WindowPath.allCases)
    func anAnimationEndsOnItsLastFrame(path: WindowPath) async throws {
        try await GPUViewChecks.animationEndsOnItsLastFrame(on: path.renderer())
    }

    @Test(arguments: WindowPath.allCases)
    func framesBindAnyNumberOfTimes(path: WindowPath) async throws {
        try await GPUViewChecks.framesBindAnyNumberOfTimes(on: path.renderer())
    }

    @Test(arguments: GPUViewChecks.coverages, WindowPath.allCases)
    func softEdgesBlendAsTheWindowDoes(coverage: Float, path: WindowPath) async throws {
        try await GPUViewChecks.softEdgesBlendAsTheWindowDoes(
            coverage: coverage, on: path.renderer())
    }

    @Test(arguments: WindowPath.allCases)
    func aBusyGPUNeverHoldsUpTheUIActor(path: WindowPath) async throws {
        try await GPUViewChecks.busyGPUNeverHoldsUpTheUIActor(on: path.renderer())
    }

    @Test(arguments: WindowPath.allCases)
    func missingShadersFailOncePerAttempt(path: WindowPath) async throws {
        try await GPUViewChecks.missingShadersFailOncePerAttempt(on: path.renderer())
    }
}
