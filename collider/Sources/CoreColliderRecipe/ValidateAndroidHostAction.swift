import ColliderCore
import Foundation
import LinuxHostColliderRecipe
import SystemPackage

struct ValidateAndroidHostAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let library: FilePath
        let kotlinContract: FilePath
        let readelf: FilePath
        let minimumSwiftJavaThunkCount: UInt32

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: library)
            encoder.append(path: kotlinContract)
            encoder.append(path: readelf)
            encoder.append(UInt64(minimumSwiftJavaThunkCount))
        }
    }

    static let kind: ActionKind = "core.validate-android-host"

    let library: FilePath
    let kotlinContract: FilePath
    let readelf: FilePath
    let minimumSwiftJavaThunkCount: UInt32
    let environment: [String: String]

    var identity: Identity {
        Identity(
            library: library,
            kotlinContract: kotlinContract,
            readelf: readelf,
            minimumSwiftJavaThunkCount: minimumSwiftJavaThunkCount)
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            tools: [
                ActionToolRequirement(
                    "llvm-readelf",
                    executable: .path(readelf),
                    role: .semantic)
            ],
            effects: [
                ActionEffect(.read, scope: .input(library)),
                ActionEffect(.read, scope: .input(kotlinContract)),
            ],
            executionPlatform: .macOSARM64Native)
    }

    func execute(in context: ActionContext) async throws {
        guard try context.files.metadata(for: library)?.type == .regular else {
            throw AndroidHostValidationFailure.invalidOutput(
                "Android host library is missing: \(library)")
        }
        guard try context.files.metadata(for: kotlinContract)?.type == .regular else {
            throw AndroidHostValidationFailure.invalidOutput(
                "Android Kotlin JNI contract is missing: \(kotlinContract)")
        }

        func inspect(_ arguments: [String]) async throws -> String {
            let result = try await context.commands.execute(
                CommandSpec(
                    executable: .path(readelf),
                    arguments: arguments + [library.string],
                    workingDirectory: library.removingLastComponent(),
                    environment: environment,
                    output: .captured(limit: 64 * 1_024 * 1_024)))
            guard result.succeeded else {
                throw result.executionFailure(reason: "Android host validation failed")
            }
            return result.standardOutput
        }

        let header = try await inspect(["-h"])
        let dynamic = try await inspect(["-d"])
        let symbols = try await inspect(["-Ws"])
        var failures: [String] = []
        func require(_ condition: Bool, _ description: String) {
            if !condition { failures.append(description) }
        }
        require(
            header.contains("Machine:") && header.contains("AArch64"),
            "ELF machine is not AArch64")
        for dependency in ["libandroid.so", "libvulkan.so", "libSwiftJava.so"] {
            require(
                dynamic.contains("[\(dependency)]"),
                "missing dynamic dependency \(dependency)")
        }
        require(!dynamic.contains("[libswiftCore.so]"), "must not link libswiftCore.so")
        require(symbols.contains("JNI_OnLoad"), "missing JNI_OnLoad export")
        require(
            symbols.range(
                of: #"\sFUNC\s+LOCAL\s+PROTECTED\s+\d+\s+swift_retain(?:\s|$)"#,
                options: .regularExpression) != nil,
            "missing static Swift runtime")

        let sourceBytes = try context.files.read(kotlinContract)
        guard let source = String(bytes: sourceBytes, encoding: .utf8) else {
            throw AndroidHostValidationFailure.invalidOutput(
                "Android Kotlin JNI contract is not UTF-8")
        }
        let functions = source.matches(of: /external\s+fun\s+([A-Za-z0-9_]+)/)
            .map { String($0.1) }
        require(!functions.isEmpty, "Kotlin contract declares no external functions")
        for function in functions {
            require(
                symbols.contains("Java_dev_nucleus_android_NucleusNative_\(function)"),
                "missing JNI export for NucleusNative.\(function)")
        }
        let thunkCount =
            symbols.components(separatedBy: "Java_dev_nucleus_android_AndroidHost__")
            .count - 1
        require(
            thunkCount >= Int(minimumSwiftJavaThunkCount),
            "found \(thunkCount) swift-java AndroidHost thunks; expected at least "
                + "\(minimumSwiftJavaThunkCount)")
        guard failures.isEmpty else {
            throw AndroidHostValidationFailure.invalidOutput(
                "Android host validation failed:\n  "
                    + failures.joined(separator: "\n  "))
        }
    }
}
