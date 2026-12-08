import ColliderCore
import SystemPackage

/// The Linux artifact lane: x86_64 glibc, built natively on the linux-x86_64
/// role.
package struct NativeLinuxTarget: Hashable, Sendable {
    package let architecture: PlatformArchitecture

    package init(architecture: PlatformArchitecture) {
        precondition(architecture == .x86_64, "Linux targets x86_64 only")
        self.architecture = architecture
    }

    /// The target the role's Linux builder runs as.
    package static var builder: NativeLinuxTarget {
        NativeLinuxTarget(architecture: ExecutionPlatform.linuxBuild.architecture)
    }

    /// Where the Linux role's Android NDK is. `collider-setup.sh` links the
    /// pinned NDK here, so the path every Android task names is the same on
    /// every machine and never reaches identity as a host location.
    /// Where the Linux build role's swift.org toolchain lives on every
    /// machine, so no host's install location reaches task identity.
    package static let swiftToolchainRoot = FilePath("/opt/swift")

    package static let androidNDKRoot = FilePath("/opt/android-ndk")

    /// The Linux architectures built: x86_64 alone.
    package static let builtArchitectures: [PlatformArchitecture] = [.x86_64]

    package var identifier: String {
        "linux-\(architecture.rawValue)"
    }

    package var targetTriple: String {
        switch architecture {
        case .arm64: "aarch64-unknown-linux-gnu"
        case .x86_64: "x86_64-unknown-linux-gnu"
        }
    }

    package var gnuArchitecture: String {
        switch architecture {
        case .arm64: "aarch64-linux-gnu"
        case .x86_64: "x86_64-linux-gnu"
        }
    }

    /// The CPU family meson names this architecture by, which is not always
    /// what Nucleus names it.
    package var artifactTarget: ArtifactTarget { .linuxX86_64 }

    /// The sysroot a C or C++ build compiles against: the host's own.
    package var sandboxSwiftSDKRoot: String { "/" }

    /// The build host's multiarch library directory, which native links name
    /// explicitly.
    package var sandboxSysrootLibraryRoot: String { "/usr/lib/" + gnuArchitecture }

}

/// The Linux role's recorded host environment and the store directories its
/// tasks share.
package struct NativeSandboxBaseConfiguration: Sendable {
    package let environmentRecord: ArtifactReference
    package let ccache: FilePath
    /// Where persistent workspaces live: one directory per workspace identity.
    package let workspaceRoot: FilePath
    package let environment: [String: String]
    /// Where setup links the Android NDK.
    package let androidNDKRoot: String

    package init(
        environmentRecord: ArtifactReference,
        ccache: FilePath,
        workspaceRoot: FilePath,
        environment: [String: String],
        androidNDKRoot: String
    ) {
        self.environmentRecord = environmentRecord
        self.ccache = ccache
        self.workspaceRoot = workspaceRoot
        self.environment = environment
        self.androidNDKRoot = androidNDKRoot
    }

    package var environmentRecordPath: FilePath { environmentRecord.path }
}

package struct NativeSandboxConfiguration: Sendable {
    package let base: NativeSandboxBaseConfiguration
    /// The Linux build role's own system, which is the sysroot every native
    /// build compiles and links against: its identity is the recorded host
    /// environment.
    package let nativeSysroot: ArtifactReference

    package init(base: NativeSandboxBaseConfiguration, nativeSysroot: ArtifactReference) {
        self.base = base
        self.nativeSysroot = nativeSysroot
    }

    package var environmentRecord: ArtifactReference { base.environmentRecord }
    package var environmentRecordPath: FilePath { base.environmentRecordPath }
    package var ccache: FilePath { base.ccache }
    package func ccache(for target: NativeLinuxTarget) -> FilePath {
        base.ccache.appending(target.identifier)
    }
    package var workspaceRoot: FilePath { base.workspaceRoot }
    package var environment: [String: String] { base.environment }

    /// The environment of a native Linux command: the task's environment with
    /// the host toolchain and compiler cache first on `PATH`, a fixed locale
    /// and time zone, and the NDK, then the command's own additions.
    package func commandEnvironment(
        _ taskEnvironment: [String: String],
        adding additions: [String: String] = [:]
    ) -> [String: String] {
        var environment = taskEnvironment
        environment["PATH"] =
            "/usr/lib/ccache:\(NativeLinuxTarget.swiftToolchainRoot.string)/usr/bin:"
            + (taskEnvironment["PATH"] ?? "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin")
        environment["LANG"] = "C.UTF-8"
        environment["LC_ALL"] = "C.UTF-8"
        environment["TZ"] = "UTC"
        environment["ANDROID_NDK_HOME"] = base.androidNDKRoot
        environment["CCACHE_COMPILERCHECK"] = "content"
        return environment.merging(additions) { $1 }
    }

    /// The directory of a persistent workspace.
    package func workspace(_ declaration: PersistentWorkspaceDeclaration) -> LinuxCommandWorkspace {
        LinuxCommandWorkspace(declaration, in: base.workspaceRoot)
    }
}

package struct SandboxGraphConfiguration: RecipeConfiguration {
    package let builder: NativeSandboxConfiguration
    package let nativeSDKRoot: FilePath
    package let targetArtifacts: [NativeLinuxTarget: ArtifactReferenceSet]

    package init(
        builder: NativeSandboxConfiguration,
        nativeSDKRoot: FilePath,
        targetArtifacts: [NativeLinuxTarget: ArtifactReferenceSet] = [:]
    ) {
        self.builder = builder
        self.nativeSDKRoot = nativeSDKRoot
        self.targetArtifacts = targetArtifacts
    }

    package func nativeSDK(for target: NativeLinuxTarget) -> FilePath {
        nativeSDKRoot.appending(target.identifier)
    }

    package func artifacts(for target: NativeLinuxTarget) throws
        -> ArtifactReferenceSet
    {
        guard let artifacts = targetArtifacts[target] else {
            throw SandboxGraphConfigurationFailure.missingTargetArtifacts(target)
        }
        return artifacts
    }
}

package enum SandboxGraphConfigurationFailure: Error,
    CustomStringConvertible, Sendable
{
    case missingTargetArtifacts(NativeLinuxTarget)

    package var description: String {
        switch self {
        case .missingTargetArtifacts(let target):
            "target artifacts for '\(target.identifier)' are not declared"
        }
    }
}
