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
    public let operatingSystem: PlatformOperatingSystem
    public let architecture: PlatformArchitecture

    public init(
        operatingSystem: PlatformOperatingSystem,
        architecture: PlatformArchitecture
    ) {
        self.operatingSystem = operatingSystem
        self.architecture = architecture
    }

    public static let macOSARM64Native = ExecutionPlatform(
        operatingSystem: .macOS,
        architecture: .arm64)

    public static let linuxX86_64Native = ExecutionPlatform(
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

    /// Whether this role's native builds produce a target's artifacts: its own
    /// platform's, and on Linux also Android's, which the NDK cross-compiles.
    public func produces(_ artifact: ArtifactTarget) -> Bool {
        switch (self, artifact.operatingSystem, artifact.architecture) {
        case (.macOSARM64, .macOS, .arm64), (.linuxX86_64, .linux, .x86_64),
            (.linuxX86_64, .android, .arm64):
            true
        default:
            false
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
            // Linux and Android work belongs to the linux-x86_64 role; this
            // role fetches its products.
            executors = [
                BuildExecutor(
                    platform: .macOSARM64Native,
                    backend: .native,
                    executableArchitectures: [.arm64])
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
            operatingSystem: runner.operatingSystem,
            architecture: runner.architecture)
    }

    public func executor(for platform: ExecutionPlatform) -> BuildExecutor? {
        executors.first { $0.platform == platform }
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
    /// Where Linux artifacts build: natively on the linux-x86_64 role, which
    /// every other role fetches them from.
    public static let linuxBuild = ExecutionPlatform.linuxX86_64Native
}

extension ArtifactTarget {
    /// The one Linux target: x86_64 glibc.
    public static let linuxBuild = ArtifactTarget.linuxX86_64
}

/// The part of a role's verification one job executes, so CI can spread a
/// role across parallel runners. The dependencies part executes every task a
/// leaf of the role consumes; each shard executes its share of the leaves,
/// and fetches the dependencies part's products from the task product store.
public enum RolePartition: Hashable, Sendable, CustomStringConvertible {
    case dependencies
    /// Shard `index` of `count`, counting from 1.
    case shard(index: Int, count: Int)

    /// Parses `dependencies` or `<index>/<count>`.
    public init?(_ text: String) {
        if text == "dependencies" {
            self = .dependencies
            return
        }
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let index = Int(parts[0]), let count = Int(parts[1]),
            count >= 1, (1...count).contains(index)
        else { return nil }
        self = .shard(index: index, count: count)
    }

    public var description: String {
        switch self {
        case .dependencies: "dependencies"
        case .shard(let index, let count): "\(index)/\(count)"
        }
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
