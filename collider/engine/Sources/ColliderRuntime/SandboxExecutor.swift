import ColliderCore
import Foundation

package func validateSandboxPlatform(
    _ platform: ExecutionPlatform
) throws {
    // A container execution runs in a sandbox guest, or on the linux-x86_64 role
    // natively in the build sandbox against the host's image layout.
    guard platform.operatingSystem == .linux,
        platform.environment == .sandbox || platform == .linuxX86_64Native
    else {
        throw SandboxExecutorFailure.unsupportedExecutionPlatform(platform)
    }
}

func validateExecutionPolicies(
    _ execution: SandboxExecution
) throws {
    try validateSandboxPlatform(execution.executionPlatform)
    guard execution.capabilityPolicy == .dropAll,
        execution.privilegePolicy == .prohibitAcquisition,
        execution.resourceLimits.processCount > 0
    else {
        throw SandboxExecutorFailure.unsupportedPolicy
    }
    let foreignArchitectures = Set(
        execution.executableRequirements.lazy
            .map(\.architecture)
            .filter { $0 != execution.executionPlatform.architecture })
    // Every role builds for its own architecture, so nothing runs translated.
    guard foreignArchitectures.isEmpty else {
        throw SandboxExecutorFailure.invalidExecutableArchitectureContract
    }
}

package enum SandboxExecutorFailure: Error, CustomStringConvertible {
    case invalidExecutableArchitectureContract
    case unsupportedExecutionPlatform(ExecutionPlatform)
    case unsupportedPolicy
    case unsupportedRunner(RunnerPlatform)
    /// No container backend at all, which is a property of how the runtime was
    /// built rather than of the host it is running on. Distinct from
    /// `unsupportedRunner`, which a backend that exists raises when asked to run
    /// somewhere it cannot.
    case noRuntimeBackend

    package var description: String {
        switch self {
        case .invalidExecutableArchitectureContract:
            "Sandbox executable requirements cannot be satisfied by this execution platform"
        case .unsupportedExecutionPlatform(let platform):
            "unsupported Sandbox execution platform: "
                + "\(platform.environment.rawValue)/"
                + "\(platform.operatingSystem.rawValue)/"
                + platform.architecture.rawValue
        case .unsupportedPolicy:
            "Sandbox executor requires all capabilities dropped, privilege acquisition "
                + "prohibited, and a process limit"
        case .noRuntimeBackend:
            "no container runtime backend is configured"
        case .unsupportedRunner(let runner):
            "unsupported Sandbox runner: \(runner.operatingSystem.rawValue)/"
                + runner.architecture.rawValue
        }
    }
}
