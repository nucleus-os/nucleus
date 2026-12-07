import ColliderCore
import ColliderRuntime
import ColliderTesting
import Foundation
import SwiftTargetSDKColliderRecipe
import SystemPackage
import Testing

@Test func targetSDKGenerationBuildsBothLinuxArchitecturesOnARM64() async throws {
    let root = FilePath(
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent().path)
    let inputsFile = root.appending("swift-sdk/target-sdk-inputs.json")
    let inputs = try SwiftTargetSDKInputs.load(from: inputsFile)
    let temporary = FilePath(
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).path)
    defer { try? FileManager.default.removeItem(atPath: temporary.string) }
    let linuxTargets = inputs.linuxTargets.map { target in
        SwiftLinuxTargetBuildConfiguration(
            target: target,
            toolchain: temporary.appending(
                "linux-toolchains/\(target.architecture.rawValue)"))
    }
    let configuration = SwiftTargetSDKGenerationConfiguration(
        inputs: inputs,
        inputsFile: inputsFile,
        androidAPILevel: 24,
        downloadRoot: temporary.appending("downloads"),
        linuxTargets: linuxTargets,
        pkgConfigDirectory: root.appending("swift-sdk/pkgconfig"),
        candidate: temporary.appending("candidate"),
        generation: temporary.appending("generation"),
        active: temporary.appending("current"),
        nativeSysroot: temporary.appending("native-sysroots/fixture-native-id"),
        ndkRoot: temporary.appending("ndk"),
        validationFixture: root.appending(
            "swift-sdk/validation/AndroidSDKConsumer"),
        swiftExecutable: FilePath("/usr/bin/swift"),
        sdkDiscoveryRoot: temporary.appending("swift-sdks"),
        displacedRoot: temporary.appending("displaced"),
        environment: [:])

    let result = try SwiftTargetSDKColliderRecipe.generation(configuration)

    #expect(
        result.selected
            == [
                TaskID(rawValue: "swift-sdk.publish-active-generation"),
                TaskID(rawValue: "swift-sdk.publish-native-sysroot"),
            ])
    #expect(result.nativeSysroot.path == configuration.nativeSysroot)
    #expect(result.activeSDK.path == configuration.active.appending("swift-sdks"))
    #expect(
        result.activeSwift.path
            == configuration.active.appending("toolchain/usr/bin/swift"))
    #expect(
        result.tasks.filter { $0.id.rawValue.hasPrefix("swift-sdk.download-") }.count
            == 2 + inputs.linuxTargets.count
            + inputs.linuxTargets.flatMap(\.ubuntuPackages).count)
    #expect(
        !result.tasks.contains { $0.id.rawValue == "swift-sdk.download-linux-target" })
    let ubuntuDownloads = result.tasks.filter { task in
        guard task.id.rawValue.hasPrefix("swift-sdk.download-ubuntu-"),
            let action = task.action
        else { return false }
        return action.kind == "swift-sdk.download-input"
    }
    #expect(ubuntuDownloads.count == inputs.linuxTargets.flatMap(\.ubuntuPackages).count)
    // Nucleus compiles no Swift runtime: each target unpacks the official
    // toolchain it downloads, and nothing in the graph runs in a container.
    for target in linuxTargets {
        let architecture = target.target.architecture.rawValue
        let unpack = try #require(
            result.tasks.first {
                $0.id.rawValue == "swift-sdk.unpack-linux-\(architecture)-toolchain"
            })
        #expect(
            unpack.dependencies
                == [TaskID(rawValue: "swift-sdk.download-linux-\(architecture)-toolchain")])
        #expect(unpack.action?.kind == ActionKind(rawValue: "swift-sdk.unpack-linux-toolchain"))
    }
    #expect(!result.tasks.contains { $0.id.rawValue.hasSuffix("-runtime") })
    var executions: [OCIExecution] = []
    for task in result.tasks {
        executions += try await ociExecutions(in: task.action)
    }
    #expect(executions.isEmpty)
    #expect(
        result.tasks.filter {
            $0.id.rawValue.hasPrefix("swift-sdk.validate-")
                && $0.id.rawValue.hasSuffix("-consumer")
        }.count == 4)

    // Each architecture's pinned packages become one sysroot, which the
    // assembly lays the toolchain's target half over.
    let assembly = try #require(
        result.tasks.first { $0.id.rawValue == "swift-sdk.assemble-target-sdks" })
    for target in linuxTargets {
        let architecture = target.target.architecture.rawValue
        let sysroot = try #require(
            result.tasks.first { $0.id.rawValue == "swift-sdk.ubuntu-\(architecture)-sysroot" })
        #expect(sysroot.action?.kind == ActionKind(rawValue: "swift-sdk.assemble-linux-sysroot"))
        #expect(
            sysroot.dependencies.count == target.target.ubuntuPackages.count
                && sysroot.dependencies.allSatisfy {
                    $0.rawValue.hasPrefix("swift-sdk.download-ubuntu-")
                })
        #expect(assembly.dependencies.contains(sysroot.id))
    }
    guard let assemblyAction = assembly.action else {
        Issue.record("SDK assembly must be a recipe-owned action")
        return
    }
    #expect(
        assemblyAction.kind
            == ActionKind(rawValue: "swift-sdk.assemble-target-sdks"))
    #expect(
        assembly.inputs.contains(
            .sourceCheckout(configuration.pkgConfigDirectory)))
    #expect(
        assemblyAction.requirements.effects.contains(
            ActionEffect(.read, scope: .input(configuration.pkgConfigDirectory))))
    for target in linuxTargets {
        #expect(
            assemblyAction.requirements.effects.contains(
                ActionEffect(.read, scope: .input(target.toolchain))))
    }

    let consumerValidations = result.tasks.filter {
        $0.id.rawValue.hasPrefix("swift-sdk.validate-")
            && $0.id.rawValue.hasSuffix("-consumer")
    }
    #expect(
        Set(consumerValidations.map(\.id.rawValue))
            == Set([
                "swift-sdk.validate-linux-arm64-consumer",
                "swift-sdk.validate-linux-x86_64-consumer",
                "swift-sdk.validate-android-arm64-consumer",
                "swift-sdk.validate-android-amd64-consumer",
            ]))
    for consumer in consumerValidations {
        let action = try #require(consumer.action)
        #expect(
            action.kind
                == ActionKind(rawValue: "swift-sdk.validate-target-sdk-consumer"))
        #expect(consumer.outputs.count == 1)
        #expect(
            !consumer.dependencies.contains {
                $0.rawValue.hasPrefix("swift-sdk.validate-")
                    && $0.rawValue.hasSuffix("-consumer")
            })
    }

    let activeSDKRoot = configuration.generation.appending("swift-sdks/fixture")
    let activeSwift = configuration.generation.appending("toolchain/usr/bin/swift")
    try FileManager.default.createDirectory(
        atPath: activeSDKRoot.string,
        withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
        atPath: activeSwift.removingLastComponent().string,
        withIntermediateDirectories: true)
    #expect(
        FileManager.default.createFile(
            atPath: activeSDKRoot.appending("info.json").string, contents: Data("{}".utf8)))
    #expect(FileManager.default.createFile(atPath: activeSwift.string, contents: Data()))
    #expect(
        FileManager.default.createFile(
            atPath: configuration.generation.appending(
                ".nucleus-target-sdk-generation"
            ).string,
            contents: Data()))
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755],
        ofItemAtPath: activeSwift.string)
    try FileManager.default.createSymbolicLink(
        atPath: configuration.active.string,
        withDestinationPath: configuration.generation.string)

    let reused = try SwiftTargetSDKColliderRecipe.prepare(configuration)
    #expect(reused.component.tasks.count == 5)
    #expect(
        Set(reused.component.tasks.map(\.id.rawValue))
            == Set([
                "swift-sdk.activate-target-sdks",
                "swift-sdk.discover-\(inputs.linuxBundleID)",
                "swift-sdk.discover-\(inputs.androidBundleID)",
                "swift-sdk.publish-active-generation",
                "swift-sdk.publish-native-sysroot",
            ]))
    #expect(
        reused.component.entrypoints[.build]?.roots
            == [
                TaskID(rawValue: "swift-sdk.publish-active-generation"),
                TaskID(rawValue: "swift-sdk.publish-native-sysroot"),
            ])
    let discoveryTasks = reused.component.tasks.filter {
        $0.id.rawValue.hasPrefix("swift-sdk.discover-")
    }
    #expect(discoveryTasks.allSatisfy { $0.assessmentPolicy == .always })
    #expect(
        discoveryTasks.allSatisfy {
            $0.dependencies == [TaskID(rawValue: "swift-sdk.activate-target-sdks")]
        })
    let ready = try #require(
        reused.component.tasks.first {
            $0.id.rawValue == "swift-sdk.publish-active-generation"
        })
    #expect(
        Set(ready.dependencies)
            == Set([
                TaskID(rawValue: "swift-sdk.activate-target-sdks"),
                TaskID(rawValue: "swift-sdk.discover-\(inputs.linuxBundleID)"),
                TaskID(rawValue: "swift-sdk.discover-\(inputs.androidBundleID)"),
            ]))
    #expect(reused.activeSDK.path == configuration.active.appending("swift-sdks"))
    #expect(
        reused.activeSwift.path
            == configuration.active.appending("toolchain/usr/bin/swift"))

    // One generation has one identity, whichever path established it. Every
    // field planning encodes into a task identity has to match across the two
    // paths; the generation subgraph reaches activation as an ordering edge,
    // which identity deliberately excludes. Comparing the declarations is what
    // makes the SDK artifact identity, and therefore every consumer of it,
    // survive a run that reuses a generation instead of producing one.
    let activatedByGeneration = try #require(
        result.tasks.first { $0.id.rawValue == "swift-sdk.activate-target-sdks" })
    let activatedByReuse = try #require(
        reused.component.tasks.first {
            $0.id.rawValue == "swift-sdk.activate-target-sdks"
        })
    #expect(activatedByGeneration.component == activatedByReuse.component)
    #expect(activatedByGeneration.dependencies == activatedByReuse.dependencies)
    #expect(activatedByGeneration.dependencies.isEmpty)
    #expect(
        activatedByGeneration.artifactReferences
            == activatedByReuse.artifactReferences)
    #expect(activatedByGeneration.artifactReferences.isEmpty)
    #expect(activatedByGeneration.outputSlots == activatedByReuse.outputSlots)
    #expect(activatedByGeneration.inputs == activatedByReuse.inputs)
    #expect(activatedByGeneration.postconditions == activatedByReuse.postconditions)
    #expect(activatedByGeneration.locks == activatedByReuse.locks)
    #expect(
        activatedByGeneration.assessmentPolicy == activatedByReuse.assessmentPolicy)
    #expect(activatedByGeneration.action?.kind == activatedByReuse.action?.kind)

    // The generation's consumers must all build before it is activated, and
    // the reuse path has nothing to wait for.
    #expect(activatedByReuse.orderingDependencies.isEmpty)
    #expect(activatedByReuse.executionDependencies.isEmpty)
    #expect(
        Set(activatedByGeneration.executionDependencies)
            == Set(consumerValidations.map(\.id)))

    // Exactly one task in the component names the active artifact. The run
    // record keys that by component, so a second claimant makes the recorded
    // digest depend on which task last executed rather than on which SDK is
    // active: a run that reused a generation reported the activation task's
    // identity while a run that published one reported this task's, for the
    // same generation directory. `publish-active-generation` is the claimant
    // because its outputs are what every consumer of the SDK resolves.
    #expect(
        result.tasks.filter(\.recordsActiveArtifact).map(\.id.rawValue)
            == ["swift-sdk.publish-active-generation"])
    #expect(
        reused.component.tasks.filter(\.recordsActiveArtifact).map(\.id.rawValue)
            == ["swift-sdk.publish-active-generation"])

    // The native facet is published the same way on both paths, and reaches the
    // active bundle by ordering rather than by consuming it. Consuming it would
    // put the whole SDK back into the identity of every C and C++ build, which
    // is the dependency the facet exists to remove.
    for tasks in [result.tasks, reused.component.tasks] {
        let facet = try #require(
            tasks.first { $0.id.rawValue == "swift-sdk.publish-native-sysroot" })
        #expect(facet.assessmentPolicy == .always)
        #expect(facet.dependencies.isEmpty)
        #expect(facet.artifactReferences.isEmpty)
        #expect(facet.orderingDependencies.count == 1)
        #expect(
            facet.outputSlots.map(\.path) == [configuration.nativeSysroot])
    }

    // The facet's directory is named by a digest over the native half alone, so
    // it is a different path from the generation the Swift half names.
    #expect(
        configuration.nativeSysroot.removingLastComponent()
            != configuration.generation.removingLastComponent())
}

@Test func checkedInTargetSDKInputsAreComplete() throws {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let inputs = try SwiftTargetSDKInputs.load(
        from: FilePath(
            root.appendingPathComponent(
                "swift-sdk/target-sdk-inputs.json"
            ).path))

    #expect(inputs.androidBundleID.hasSuffix("_android"))
    #expect(inputs.linuxBundleID == "nucleus-swift-6.4-linux")
    #expect(inputs.linuxTargets.map(\.architecture) == [.arm64, .amd64])
    for target in inputs.linuxTargets {
        #expect(target.ubuntuPackages.count == 101)
        #expect(target.swiftToolchain.sha256.count == 64)
        #expect(
            target.swiftToolchain.url.hasPrefix(
                "https://download.swift.org/swift-6.4.3-release/"))
        // The sysroot is closed under dependency, and the closure is transitive
        // rather than one level deep. Payload assembly walks the whole dynamic
        // graph and requires every undefined symbol in it to be defined
        // somewhere in it, so it descends into host-provided libraries too:
        // their exports are what satisfy the artifacts.
        #expect(target.ubuntuPackages.contains { $0.path.contains("libbsd0_") })
        #expect(target.ubuntuPackages.contains { $0.path.contains("libmd0_") })
        // libwayland needs libffi; libinput needs libevdev, libmtdev, and
        // libwacom; libwacom reaches libgudev and libglib; libcurl reaches its
        // TLS and Kerberos closure; and pam.pc requires audit.pc, which
        // requires libcap-ng.pc.
        #expect(target.ubuntuPackages.contains { $0.path.contains("libffi8_") })
        #expect(target.ubuntuPackages.contains { $0.path.contains("libevdev2_") })
        #expect(target.ubuntuPackages.contains { $0.path.contains("libwacom9_") })
        #expect(target.ubuntuPackages.contains { $0.path.contains("libaudit-dev_") })
        #expect(target.ubuntuPackages.contains { $0.path.contains("libcap-ng-dev_") })
        #expect(target.ubuntuPackages.contains { $0.path.contains("libgssapi-krb5-2_") })
        // Built from the release the builder image runs.
        #expect(target.ubuntuPackages.contains { $0.path.contains("libc6_2.43") })
        // Linux links the system's C++ standard library, which the official
        // runtime and its C++ overlay are built against, and FoundationXML
        // binds the system's libxml2.
        #expect(target.ubuntuPackages.contains { $0.path.contains("libstdc++-16-dev_") })
        #expect(target.ubuntuPackages.contains { $0.path.contains("libstdc++6_") })
        #expect(target.ubuntuPackages.contains { $0.path.contains("libxml2-16_") })
        #expect(target.ubuntuPackages.allSatisfy { !$0.path.contains("/libc++") })
        #expect(target.ubuntuPackages.allSatisfy { !$0.path.contains("libicu") })
        #expect(target.ubuntuPackages.contains { $0.path.contains("liblzma5_") })
        #expect(target.ubuntuPackages.contains { $0.path.contains("libvulkan-dev_") })
        #expect(target.ubuntuPackages.contains { $0.path.contains("libvulkan1_") })
        #expect(target.ubuntuPackages.contains { $0.path.contains("libpam0g-dev_") })
        #expect(target.ubuntuPackages.contains { $0.path.contains("libpam0g_") })
        #expect(target.ubuntuPackages.contains { $0.path.contains("libdrm-dev_") })
        #expect(target.ubuntuPackages.contains { $0.path.contains("libdrm2_") })
        #expect(target.ubuntuPackages.contains { $0.path.contains("libgbm-dev_") })
        #expect(target.ubuntuPackages.contains { $0.path.contains("libgbm1_") })
        #expect(target.ubuntuPackages.contains { $0.path.contains("libsystemd-dev_") })
        #expect(target.ubuntuPackages.contains { $0.path.contains("libsystemd0_") })
        #expect(target.ubuntuPackages.contains { $0.path.contains("x11proto-dev_") })
        #expect(target.ubuntuPackages.contains { $0.path.contains("libexpat1-dev_") })
        #expect(target.ubuntuPackages.contains { $0.path.contains("libzstd-dev_") })
        #expect(
            target.ubuntuPackages.allSatisfy {
                $0.path.hasSuffix("_\(target.architecture.debianArchitecture).deb")
                    || $0.path.hasSuffix("_all.deb")
            })
    }
    #expect(inputs.artifacts.macOSHostPackage.sha256.count == 64)
    #expect(inputs.artifacts.androidSDK.sha256.count == 64)

    // One archive, stated once. A pool path holds only the current version of
    // a package and loses the file when a new one publishes, so a package that
    // named a live pool host would stop resolving without anything here
    // changing -- and the recorded hash would then describe a file nobody can
    // obtain. The timestamp being a single declared field is what keeps 204
    // packages from drifting onto different archives, which is the state the
    // builder image reached while installing from two snapshots at once.
    #expect(inputs.ubuntuSnapshot.hasSuffix("Z"))
    let resolved = inputs.linuxTargets
        .flatMap(\.ubuntuPackages)
        .map { inputs.url(for: $0) }
    #expect(resolved.count == 202)
    #expect(
        resolved.allSatisfy {
            $0.hasPrefix("https://snapshot.ubuntu.com/ubuntu/\(inputs.ubuntuSnapshot)/pool/")
        })
}

@Test func discoveryPublicationPreservesADisplacedMutableInstallation() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "swift-sdk-discovery-publication-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let link = directory.appendingPathComponent("active")
    let displaced = directory.appendingPathComponent("legacy-active")
    try FileManager.default.createDirectory(
        at: link,
        withIntermediateDirectories: true)
    try Data("legacy".utf8).write(
        to: link.appendingPathComponent("payload"))

    try await ColliderRuntime().execute(
        PublishSwiftSDKDiscoveryAction(
            path: FilePath(link.path),
            target: "/immutable/generation",
            displacedItem: FilePath(displaced.path)))

    #expect(
        try FileManager.default.destinationOfSymbolicLink(atPath: link.path)
            == "/immutable/generation")
    #expect(
        try String(
            contentsOf: displaced.appendingPathComponent("payload"),
            encoding: .utf8) == "legacy")
}

@Test func discoveryPublicationReplacesAnExistingLinkWithoutDisplacement() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "swift-sdk-discovery-replacement-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let previous = directory.appendingPathComponent("previous")
    let replacement = directory.appendingPathComponent("replacement")
    let link = directory.appendingPathComponent("active")
    let displaced = directory.appendingPathComponent("displaced")
    for path in [previous, replacement] {
        try FileManager.default.createDirectory(
            at: path,
            withIntermediateDirectories: true)
    }
    try FileManager.default.createSymbolicLink(
        atPath: link.path,
        withDestinationPath: previous.lastPathComponent)

    try await ColliderRuntime().execute(
        PublishSwiftSDKDiscoveryAction(
            path: FilePath(link.path),
            target: replacement.lastPathComponent,
            displacedItem: FilePath(displaced.path)))

    #expect(
        try FileManager.default.destinationOfSymbolicLink(atPath: link.path)
            == replacement.lastPathComponent)
    #expect(!FileManager.default.fileExists(atPath: displaced.path))
}

private func ociExecutions(
    in action: AnyColliderAction?
) async throws -> [OCIExecution] {
    try await recordOCIActionExecution(action).ociExecutions
}
