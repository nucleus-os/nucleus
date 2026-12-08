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

/// The rootless native builder image and its host-owned mutable caches. This
/// bootstrap configuration deliberately does not name a target Swift SDK: the
/// image is required to produce that SDK.
package struct NativeSandboxBaseConfiguration: Sendable {
    package let environmentRecord: ArtifactReference
    package let swiftPMOverlay: ArtifactReference
    package let ccache: FilePath
    package let environment: [String: String]
    package let swiftPMOverlayRevision: String
    /// Where this image unpacks the Android NDK, as its inputs manifest names
    /// it. A build that compiles against the NDK reads it from here rather
    /// than spelling the release into a path of its own.
    package let androidNDKRoot: String

    package init(
        environmentRecord: ArtifactReference,
        swiftPMOverlay: ArtifactReference,
        ccache: FilePath,
        environment: [String: String],
        swiftPMOverlayRevision: String,
        androidNDKRoot: String
    ) {
        self.environmentRecord = environmentRecord
        self.swiftPMOverlay = swiftPMOverlay
        self.ccache = ccache
        self.environment = environment
        self.swiftPMOverlayRevision = swiftPMOverlayRevision
        self.androidNDKRoot = androidNDKRoot
    }

    package var environmentRecordPath: FilePath { environmentRecord.path }
}

/// A native builder equipped with the generated target Swift SDK. Every native
/// consumer receives the typed activation artifact rather than rediscovering
/// its publication through a raw cache path.
package enum NativeSandboxConfigurationFailure: Error, CustomStringConvertible {
    case missingPackageRootView(String)

    package var description: String {
        switch self {
        case .missingPackageRootView(let identifier):
            "no package root view was declared for \(identifier)"
        }
    }
}

package struct NativeSandboxConfiguration: Sendable {
    package let base: NativeSandboxBaseConfiguration
    /// The Linux build role's own system, which is the sysroot every native
    /// build compiles and links against: its identity is the recorded host
    /// environment.
    package let nativeSysroot: ArtifactReference

    package let packageRootViews: [String: ArtifactReference]

    package init(
        base: NativeSandboxBaseConfiguration,
        nativeSysroot: ArtifactReference,
        packageRootViews: [String: ArtifactReference] = [:]
    ) {
        self.base = base
        self.nativeSysroot = nativeSysroot
        self.packageRootViews = packageRootViews
    }

    /// The package-root view a lane mounts, which must exist: a lane whose
    /// view was never declared would otherwise silently mount the checkout.
    package func packageRootView(_ identifier: String) throws -> ArtifactReference {
        guard let view = packageRootViews[identifier] else {
            throw NativeSandboxConfigurationFailure.missingPackageRootView(identifier)
        }
        return view
    }

    package var environmentRecord: ArtifactReference { base.environmentRecord }
    package var environmentRecordPath: FilePath { base.environmentRecordPath }
    package var swiftPMOverlay: ArtifactReference { base.swiftPMOverlay }
    package var ccache: FilePath { base.ccache }
    package func ccache(for target: NativeLinuxTarget) -> FilePath {
        base.ccache.appending(target.identifier)
    }
    package var environment: [String: String] { base.environment }
    package var swiftPMOverlayRevision: String { base.swiftPMOverlayRevision }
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
