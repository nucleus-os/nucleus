public enum PlatformOperatingSystem: String, Codable, Hashable, Sendable {
    case android
    case linux
    case macOS = "macos"
}

public enum PlatformArchitecture: String, CaseIterable, Codable, Hashable, Sendable {
    case arm64
    case x86_64
}

public struct RunnerPlatform: Codable, Hashable, Sendable {
    public let operatingSystem: PlatformOperatingSystem
    public let architecture: PlatformArchitecture

    public init(
        operatingSystem: PlatformOperatingSystem,
        architecture: PlatformArchitecture
    ) {
        self.operatingSystem = operatingSystem
        self.architecture = architecture
    }

    public static let current = RunnerPlatform(
        operatingSystem: currentOperatingSystem,
        architecture: currentArchitecture)
}

public struct ExecutionPlatform: Codable, Hashable, Sendable {
    public enum Environment: String, Codable, Hashable, Sendable {
        case native
        case oci
    }

    public let environment: Environment
    public let operatingSystem: PlatformOperatingSystem
    public let architecture: PlatformArchitecture

    public init(
        environment: Environment,
        operatingSystem: PlatformOperatingSystem,
        architecture: PlatformArchitecture
    ) {
        self.environment = environment
        self.operatingSystem = operatingSystem
        self.architecture = architecture
    }

    public static let linuxAMD64OCI = ExecutionPlatform(
        environment: .oci,
        operatingSystem: .linux,
        architecture: .x86_64)

    public static let linuxARM64OCI = ExecutionPlatform(
        environment: .oci,
        operatingSystem: .linux,
        architecture: .arm64)

    public static let macOSARM64Native = ExecutionPlatform(
        environment: .native,
        operatingSystem: .macOS,
        architecture: .arm64)

    public static let linuxARM64Native = ExecutionPlatform(
        environment: .native,
        operatingSystem: .linux,
        architecture: .arm64)

    public static let linuxX86_64Native = ExecutionPlatform(
        environment: .native,
        operatingSystem: .linux,
        architecture: .x86_64)
}

public struct ArtifactTarget: Codable, Hashable, Sendable {
    public let operatingSystem: PlatformOperatingSystem
    public let architecture: PlatformArchitecture
    public let abi: String?
    public let androidAPILevel: UInt32?

    public init(
        operatingSystem: PlatformOperatingSystem,
        architecture: PlatformArchitecture,
        abi: String? = nil,
        androidAPILevel: UInt32? = nil
    ) {
        self.operatingSystem = operatingSystem
        self.architecture = architecture
        self.abi = abi
        self.androidAPILevel = androidAPILevel
    }

    public static let linuxX86_64 = ArtifactTarget(
        operatingSystem: .linux,
        architecture: .x86_64,
        abi: "glibc")

    public static let linuxARM64 = ArtifactTarget(
        operatingSystem: .linux,
        architecture: .arm64,
        abi: "glibc")

    public static func androidARM64(apiLevel: UInt32) -> ArtifactTarget {
        ArtifactTarget(
            operatingSystem: .android,
            architecture: .arm64,
            abi: "bionic",
            androidAPILevel: apiLevel)
    }

    public static func androidX86_64(apiLevel: UInt32) -> ArtifactTarget {
        ArtifactTarget(
            operatingSystem: .android,
            architecture: .x86_64,
            abi: "bionic",
            androidAPILevel: apiLevel)
    }
}

public enum ExecutionBackend: String, Codable, Hashable, Sendable {
    case appleContainer = "apple-container"
    case bubblewrap
    case native
}

/// A host Collider builds on, named by the platform it runs as.
///
/// Each role builds everything it can on its own architecture, so a build tool
/// always builds for the machine that executes it. Linux arm64 has no role: it
/// is not a supported target, and nothing builds there.
public enum BuildRole: String, CaseIterable, Codable, Hashable, Sendable {
    case macOSARM64 = "macos-arm64"
    case linuxX86_64 = "linux-x86_64"

    public var runner: RunnerPlatform {
        switch self {
        case .macOSARM64: RunnerPlatform(operatingSystem: .macOS, architecture: .arm64)
        case .linuxX86_64: RunnerPlatform(operatingSystem: .linux, architecture: .x86_64)
        }
    }

    /// The role a runner plays, or nil for a runner that has none.
    public init?(runner: RunnerPlatform) {
        guard let role = Self.allCases.first(where: { $0.runner == runner }) else {
            return nil
        }
        self = role
    }
}

/// One way a role executes actions: the platform an action sees and the
/// backend that provides it.
public struct BuildExecutor: Hashable, Sendable {
    public let platform: ExecutionPlatform
    public let backend: ExecutionBackend
    /// The architectures whose executables run here, the platform's own first.
    /// A foreign one runs under translation.
    public let executableArchitectures: [PlatformArchitecture]

    public init(
        platform: ExecutionPlatform,
        backend: ExecutionBackend,
        executableArchitectures: [PlatformArchitecture]
    ) {
        self.platform = platform
        self.backend = backend
        self.executableArchitectures = executableArchitectures
    }
}

/// What the current build role can execute.
///
/// Planning places every action through this context, so where an action can
/// run is a property of the role the host plays, not of the platform Collider
/// was compiled for.
public struct BuildExecutorContext: Hashable, Sendable {
    public let role: BuildRole
    public let executors: [BuildExecutor]

    public init(role: BuildRole) {
        self.role = role
        switch role {
        case .macOSARM64:
            // The Linux arm64 guest remains until the Linux role builds the
            // Linux graph natively; Rosetta runs the x86_64 tools it needs.
            executors = [
                BuildExecutor(
                    platform: .macOSARM64Native,
                    backend: .native,
                    executableArchitectures: [.arm64]),
                BuildExecutor(
                    platform: .linuxARM64OCI,
                    backend: .appleContainer,
                    executableArchitectures: [.arm64, .x86_64]),
            ]
        case .linuxX86_64:
            executors = [
                BuildExecutor(
                    platform: .linuxX86_64Native,
                    backend: .bubblewrap,
                    executableArchitectures: [.x86_64])
            ]
        }
    }

    public var runner: RunnerPlatform { role.runner }

    /// Native execution on this role's own host.
    public var host: ExecutionPlatform {
        ExecutionPlatform(
            environment: .native,
            operatingSystem: runner.operatingSystem,
            architecture: runner.architecture)
    }

    public func executor(for platform: ExecutionPlatform) -> BuildExecutor? {
        executors.first { $0.platform == platform }
    }

    /// The executor that builds Linux artifacts on this role.
    public var linuxExecutor: BuildExecutor {
        guard let executor = executors.first(where: { $0.platform.operatingSystem == .linux })
        else {
            preconditionFailure("every build role builds Linux artifacts")
        }
        return executor
    }

    /// The context of the host this process runs on.
    public static func current() throws -> BuildExecutorContext {
        guard let role = BuildRole(runner: .current) else {
            throw BuildRoleFailure.noRole(.current)
        }
        return BuildExecutorContext(role: role)
    }
}

extension ExecutionPlatform {
    /// Where this host's role builds Linux artifacts: the Apple container
    /// guest on macos-arm64, the host itself on linux-x86_64.
    public static var linuxBuild: ExecutionPlatform {
        ((try? BuildExecutorContext.current())?.linuxExecutor.platform) ?? .linuxARM64OCI
    }
}

extension ArtifactTarget {
    /// The Linux target this host's role builds its own Linux tools for: the
    /// architecture of `ExecutionPlatform.linuxBuild`.
    public static var linuxBuild: ArtifactTarget {
        ExecutionPlatform.linuxBuild.architecture == .x86_64 ? .linuxX86_64 : .linuxARM64
    }
}

public enum BuildRoleFailure: Error, CustomStringConvertible, Sendable {
    case noRole(RunnerPlatform)

    public var description: String {
        switch self {
        case .noRole(let runner):
            "\(runner.operatingSystem.rawValue)/\(runner.architecture.rawValue) plays no build role; "
                + "Collider builds on "
                + BuildRole.allCases.map(\.rawValue).joined(separator: " and ")
        }
    }
}

private let currentOperatingSystem: PlatformOperatingSystem = {
    #if os(macOS)
    .macOS
    #elseif os(Linux)
    .linux
    #else
    #error("Collider requires a supported runner operating system")
    #endif
}()

private let currentArchitecture: PlatformArchitecture = {
    #if arch(arm64)
    .arm64
    #elseif arch(x86_64)
    .x86_64
    #else
    #error("Collider requires a supported runner architecture")
    #endif
}()
