import Foundation
import ColliderCore
import SystemPackage
import Testing

private let fixturePackageRoot = FilePath("/workspace")

@Test func swiftBuildContextCanonicalizesTraitsAndPreservesFlagOrder() {
    let first = SwiftBuildContext(
        packageRoot: fixturePackageRoot,
        configuration: .debug,
        target: .host(identity: "x86_64-linux"),
        toolchainIdentity: "swiftc@fixture",
        traits: ["renderer", "diagnostics", "renderer"],
        swiftFlags: ["-enable-a", "-enable-b"],
        cFlags: ["-DC_FIRST", "-DC_SECOND"],
        cxxFlags: ["-DCXX_FIRST", "-DCXX_SECOND"])
    let equivalent = SwiftBuildContext(
        packageRoot: fixturePackageRoot,
        configuration: .debug,
        target: .host(identity: "x86_64-linux"),
        toolchainIdentity: "swiftc@fixture",
        traits: ["diagnostics", "renderer"],
        swiftFlags: ["-enable-a", "-enable-b"],
        cFlags: ["-DC_FIRST", "-DC_SECOND"],
        cxxFlags: ["-DCXX_FIRST", "-DCXX_SECOND"])
    let reorderedFlags = SwiftBuildContext(
        packageRoot: fixturePackageRoot,
        configuration: .debug,
        target: .host(identity: "x86_64-linux"),
        toolchainIdentity: "swiftc@fixture",
        traits: ["diagnostics", "renderer"],
        swiftFlags: ["-enable-b", "-enable-a"],
        cFlags: ["-DC_FIRST", "-DC_SECOND"],
        cxxFlags: ["-DCXX_FIRST", "-DCXX_SECOND"])

    #expect(first == equivalent)
    #expect(first.identityBytes == equivalent.identityBytes)
    #expect(first.identityBytes != reorderedFlags.identityBytes)
}

@Test func swiftBuildContextKeepsJobCountOutsideArtifactIdentity() {
    let defaultContext = SwiftBuildContext(
        packageRoot: fixturePackageRoot,
        configuration: .debug,
        target: .host(identity: "x86_64-linux"),
        toolchainIdentity: "swiftc@fixture")
    let narrowerContext = SwiftBuildContext(
        packageRoot: fixturePackageRoot,
        configuration: .debug,
        target: .host(identity: "x86_64-linux"),
        toolchainIdentity: "swiftc@fixture",
        maximumParallelism: 4)

    #expect(defaultContext.maximumParallelism == 16)
    #expect(narrowerContext.maximumParallelism == 4)
    #expect(defaultContext.identityBytes == narrowerContext.identityBytes)
}

@Test func swiftBuildContextIncludesBuildSystemInArtifactIdentity() {
    let swiftBuild = SwiftBuildContext(
        packageRoot: fixturePackageRoot,
        configuration: .release,
        target: .triple("x86_64-unknown-linux-gnu"),
        toolchainIdentity: "swiftc@fixture")
    let native = SwiftBuildContext(
        packageRoot: fixturePackageRoot,
        buildSystem: .native,
        configuration: .release,
        target: .triple("x86_64-unknown-linux-gnu"),
        toolchainIdentity: "swiftc@fixture")

    #expect(swiftBuild.identityBytes != native.identityBytes)
}

@Test func swiftBuildContextIncludesDebugInformationFormatInArtifactIdentity() {
    let inherited = SwiftBuildContext(
        packageRoot: fixturePackageRoot,
        configuration: .release,
        target: .host(identity: "aarch64-linux"),
        toolchainIdentity: "swiftc@fixture")
    let none = SwiftBuildContext(
        packageRoot: fixturePackageRoot,
        configuration: .release,
        debugInformationFormat: SwiftDebugInformationFormat.none,
        target: .host(identity: "aarch64-linux"),
        toolchainIdentity: "swiftc@fixture")

    #expect(inherited.identityBytes != none.identityBytes)
}

@Test func swiftPMInvocationOwnsArgumentsOutputAndSharedLock() {
    let context = SwiftBuildContext(
        packageRoot: fixturePackageRoot,
        configuration: .release,
        debugInformationFormat: SwiftDebugInformationFormat.none,
        target: .triple("aarch64-unknown-linux-gnu"),
        toolchainIdentity: "swiftc@fixture",
        sanitizer: "address",
        traits: ["diagnostics", "renderer"],
        swiftFlags: ["-enable-a"],
        cFlags: ["-DC_FEATURE"],
        cxxFlags: ["-DCXX_FEATURE"],
        linkerFlags: ["-lfixture"])
    let scratch = FilePath("/workspace/.nucleus/swiftpm/fixture")
    let invocation = SwiftPMInvocation(
        context: context,
        scratchPath: scratch,
        swiftExecutable: .path(FilePath("/toolchain/bin/swift")))
    let command = invocation.command(
        arguments: ["test"],
        workingDirectory: FilePath("/workspace/core"),
        environment: ["PATH": "/toolchain/bin"])

    #expect(
        command.arguments == [
            "test",
            "--build-system", "swiftbuild",
            "--configuration", "release",
            "--jobs", "16",
            "--scratch-path", scratch.string,
            "--package-path", fixturePackageRoot.string,
            "-debug-info-format", "none",
            "--triple", "aarch64-unknown-linux-gnu",
            "--sanitize", "address",
            "--traits", "diagnostics,renderer",
            "-Xswiftc", "-enable-a",
            "-Xcc", "-DC_FEATURE",
            "-Xcxx", "-DCXX_FEATURE",
            "-Xlinker", "-lfixture",
        ])
    #expect(command.executable == .path(FilePath("/toolchain/bin/swift")))
    #expect(command.environment == ["PATH": "/toolchain/bin"])
    #expect(
        invocation.postcondition
            == PathPostcondition(
                path: scratch.appending(".collider/products"),
                validation: .nonEmptyDirectory))
    #expect(
        invocation.lock
            == .shared(
                scratch.appending(".collider.lock")))
    #expect(
        invocation.productsDirectory
            == scratch.appending(".collider/products"))
    #expect(
        invocation.executable("Fixture")
            == scratch.appending(".collider/products/Fixture"))
    #expect(
        invocation.identityInput
            == .swiftBuildContext(context))

    #expect(
        invocation.commandArguments(
            ["run", "FixtureProbe", "loader"])
            == [
                "run",
                "--build-system", "swiftbuild",
                "--configuration", "release",
                "--jobs", "16",
                "--scratch-path", scratch.string,
                "--package-path", fixturePackageRoot.string,
                "-debug-info-format", "none",
                "--triple", "aarch64-unknown-linux-gnu",
                "--sanitize", "address",
                "--traits", "diagnostics,renderer",
                "-Xswiftc", "-enable-a",
                "-Xcc", "-DC_FEATURE",
                "-Xcxx", "-DCXX_FEATURE",
                "-Xlinker", "-lfixture",
                "FixtureProbe", "loader",
            ])
}

@Test func swiftSDKContextOwnsCrossCompilationArgumentsAndProducts() {
    let invocation = SwiftPMInvocation(
        context: SwiftBuildContext(
            packageRoot: fixturePackageRoot,
            configuration: .release,
            target: .swiftSDK(
                name: "swift-release-6.4.x_android",
                targetTriple: "aarch64-unknown-linux-android24"),
            toolchainIdentity: "swiftc@fixture",
            toolsets: [FilePath("/workspace/linux-toolset.json")],
            staticSwiftStandardLibrary: true),
        scratchPath: FilePath("/workspace/.nucleus/swiftpm/android"))

    #expect(
        invocation.commandArguments(["build"]) == [
            "build",
            "--build-system", "swiftbuild",
            "--configuration", "release",
            "--jobs", "16",
            "--scratch-path", "/workspace/.nucleus/swiftpm/android",
            "--package-path", fixturePackageRoot.string,
            "--swift-sdk", "swift-release-6.4.x_android",
            "--triple", "aarch64-unknown-linux-android24",
            "--toolset", "/workspace/linux-toolset.json",
            "--static-swift-stdlib",
        ])
    #expect(
        invocation.productsDirectory
            == FilePath("/workspace/.nucleus/swiftpm/android/.collider/products"))
}

@Test func swiftSDKTargetTripleSelectsDistinctContextIdentity() {
    let arm64 = SwiftBuildContext(
        packageRoot: fixturePackageRoot,
        configuration: .release,
        target: .swiftSDK(
            name: "swift-release-6.4.x_android",
            targetTriple: "aarch64-unknown-linux-android24"),
        toolchainIdentity: "swiftc@fixture")
    let amd64 = SwiftBuildContext(
        packageRoot: fixturePackageRoot,
        configuration: .release,
        target: .swiftSDK(
            name: "swift-release-6.4.x_android",
            targetTriple: "x86_64-unknown-linux-android24"),
        toolchainIdentity: "swiftc@fixture")

    let scratch = FilePath("/workspace/.nucleus/swiftpm/android")
    let arm64Invocation = SwiftPMInvocation(
        context: arm64,
        scratchPath: scratch)
    let amd64Invocation = SwiftPMInvocation(
        context: amd64,
        scratchPath: scratch)

    #expect(arm64.identityBytes != amd64.identityBytes)
    #expect(arm64Invocation.productsDirectory == scratch.appending(".collider/products"))
    #expect(amd64Invocation.productsDirectory == scratch.appending(".collider/products"))
}

/// A host requirement reads its sources and the compiler that builds it, and a
/// host test also reads the operating system whose frameworks it exercises.
@Test func hostProductsUseColliderOwnedPathsAndDeclaredSourceInputs() {
    let scratch = FilePath("/workspace/.nucleus/swiftpm/host")
    let invocation = SwiftPMInvocation(
        context: SwiftBuildContext(
            packageRoot: fixturePackageRoot,
            configuration: .debug,
            target: .host(identity: "arm64-macos"),
            toolchainIdentity: "swiftc@fixture"),
        scratchPath: scratch)

    #expect(
        invocation.productsDirectory
            == scratch.appending(".collider/products"))
    #expect(
        invocation.executable("Fixture")
            == scratch.appending(".collider/products/Fixture"))
    let expectedBuildInputs: [ArtifactInput] = [
        .file(fixturePackageRoot.appending("Package.swift")),
        .sourceCheckout(fixturePackageRoot),
        .tool(.named("swift")),
    ]
    #expect(
        invocation.product(
            package: "fixture",
            product: "Fixture",
            packageRoot: fixturePackageRoot,
            environment: [:]
        ).inputs == expectedBuildInputs)
    #expect(
        invocation.testProduct(
            package: "fixture",
            testProduct: "FixtureTests",
            packageRoot: fixturePackageRoot,
            environment: [:]
        ).inputs
            == expectedBuildInputs + [
                .string(
                    name: "host-operating-system",
                    value: ProcessInfo.processInfo.operatingSystemVersionString)
            ])
}

@Test func aLinuxSwiftPMExecutionRunsAtRealPathsForItsArtifactTarget() {
    let context = SwiftBuildContext(
        packageRoot: FilePath("/checkout"),
        configuration: .release,
        target: .host(identity: "x86_64-unknown-linux-gnu"),
        toolchainIdentity: "fixture-linux",
        execution: SwiftPMExecution(
            platform: .linuxX86_64Native,
            artifactTarget: .linuxX86_64,
            environment: ["PKG_CONFIG_PATH": "/usr/lib/x86_64-linux-gnu/pkgconfig"]))
    let invocation = SwiftPMInvocation(
        context: context,
        scratchPath: FilePath("/store/swiftpm"),
        swiftExecutable: .path("/opt/swift/usr/bin/swift"))

    let command = invocation.executableCommand(
        "/store/swiftpm/release/tool",
        arguments: ["--flag"],
        workingDirectory: "/checkout",
        environment: ["PKG_CONFIG_PATH": "/action"],
        artifactTarget: .linuxX86_64,
        environmentRecord: "/store/host-environment",
        inputs: ["/checkout/input"],
        outputs: ["/store/out"])

    #expect(command.workingDirectory == "/checkout")
    #expect(command.environment["PKG_CONFIG_PATH"] == "/action")
    #expect(command.inputs.contains("/checkout/input"))
    #expect(command.outputs == ["/store/out"])
    #expect(invocation.testResultsDirectory.string.hasPrefix(invocation.scratchPath.string))
}

@Test func swiftBuildContextIdentityIgnoresWhereTheCheckoutSits() {
    func context(checkout: FilePath) -> SwiftBuildContext {
        SwiftBuildContext(
            packageRoot: checkout.appending("collider"),
            configuration: .debug,
            target: .host(identity: "aarch64-linux"),
            toolchainIdentity: "swiftc@fixture",
            swiftFlags: [
                "-file-prefix-map",
                "\(checkout.string)=/nucleus-workspace",
            ],
            cFlags: ["-ffile-prefix-map=\(checkout.string)=/nucleus-workspace"],
            toolsets: [checkout.appending("toolsets/linux.json")],
            identityPathMap: IdentityPathMap(roots: [
                IdentityPathRoot(name: "workspace", path: checkout),
                IdentityPathRoot(name: "cache", path: FilePath("/store/cache")),
            ]))
    }

    let authoritative = context(checkout: FilePath("/Library/Nucleus/checkout"))
    let ci = context(checkout: FilePath("/Users/builder/work/nucleus/nucleus"))
    #expect(authoritative.identityBytes == ci.identityBytes)

    // Without a declared root there is nothing to resolve through, so the two
    // locations are genuinely different builds and must not collide.
    func unmapped(checkout: FilePath) -> SwiftBuildContext {
        SwiftBuildContext(
            packageRoot: checkout.appending("collider"),
            configuration: .debug,
            target: .host(identity: "aarch64-linux"),
            toolchainIdentity: "swiftc@fixture")
    }
    #expect(
        unmapped(checkout: FilePath("/Library/Nucleus/checkout")).identityBytes
            != unmapped(checkout: FilePath("/Users/builder/work/nucleus/nucleus"))
            .identityBytes)

    // A real difference still separates them, so canonicalization cannot be
    // hiding inputs that decide reuse. The path here differs outside every
    // declared root, which is a genuinely different toolset rather than the
    // same one seen from another location.
    let foreignToolset = SwiftBuildContext(
        packageRoot: FilePath("/Library/Nucleus/checkout/collider"),
        configuration: .debug,
        target: .host(identity: "aarch64-linux"),
        toolchainIdentity: "swiftc@fixture",
        toolsets: [FilePath("/opt/other/linux.json")],
        identityPathMap: IdentityPathMap(roots: [
            IdentityPathRoot(
                name: "workspace", path: FilePath("/Library/Nucleus/checkout")),
            IdentityPathRoot(name: "cache", path: FilePath("/store/cache")),
        ]))
    #expect(authoritative.identityBytes != foreignToolset.identityBytes)

    // Equality alone would also hold if the checkout path reached both
    // identities verbatim and simply matched, so the placement itself must be
    // absent rather than merely consistent.
    let map = IdentityPathMap(roots: [
        IdentityPathRoot(
            name: "workspace", path: FilePath("/Library/Nucleus/checkout")),
        IdentityPathRoot(name: "cache", path: FilePath("/store/cache")),
    ])
    #expect(!map.containsDeclaredRoot(inEncoded: authoritative.identityBytes))
}

@Test func releaseTestsCompileInAScratchOfTheirOwnAndDebugTestsShareTheBuild() {
    func invocation(_ configuration: SwiftBuildConfiguration) -> SwiftPMInvocation {
        SwiftPMInvocation(
            context: SwiftBuildContext(
                packageRoot: fixturePackageRoot,
                configuration: configuration,
                target: .triple("aarch64-unknown-linux-gnu"),
                toolchainIdentity: "swiftc@fixture"),
            scratchPath: FilePath("/scratch/\(configuration.rawValue)"))
    }
    func requirements(
        _ invocation: SwiftPMInvocation
    ) -> (SwiftProductRequirement, SwiftTestRequirement) {
        (
            invocation.product(
                package: "fixture", product: "App", packageRoot: fixturePackageRoot,
                environment: [:]),
            invocation.testProduct(
                package: "fixture", testProduct: "FixturePackageTests",
                packageRoot: fixturePackageRoot, environment: [:])
        )
    }

    // A release `swift test` compiles every module for testing and a release
    // `swift build` does not, so one scratch would recompile the package at
    // each alternation between them.
    let (releaseProduct, releaseTest) = requirements(invocation(.release))
    #expect(releaseTest.invocation.scratchPath != releaseProduct.invocation.scratchPath)
    #expect(
        releaseTest.invocation.context.identityBytes
            != releaseProduct.invocation.context.identityBytes)
    #expect(releaseTest.invocation.lock != releaseProduct.invocation.lock)
    #expect(releaseTest.invocation.testing == releaseTest.invocation)

    // A debug build is already compiled for testing, so its tests share it.
    let (debugProduct, debugTest) = requirements(invocation(.debug))
    #expect(debugTest.invocation == debugProduct.invocation)
}
