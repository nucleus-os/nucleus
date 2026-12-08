import ColliderCore
import Foundation
import LinuxHostColliderRecipe
import SystemPackage

struct VerifyAndroidProjectAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let project: FilePath
        let buildRoot: FilePath
        let ndk: FilePath
        let nucleusLibrary: FilePath
        let swiftJavaLibrary: FilePath
        let generatedJava: FilePath

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: project)
            encoder.append("verifyDebug")
            encoder.append(path: buildRoot)
            encoder.append(path: ndk)
            encoder.append(path: nucleusLibrary)
            encoder.append(path: swiftJavaLibrary)
            encoder.append(path: generatedJava)
        }
    }

    static let kind: ActionKind = "core.verify-android-project"

    let project: FilePath
    let buildRoot: FilePath
    let ndk: FilePath
    let nucleusLibrary: FilePath
    let swiftJavaLibrary: FilePath
    let generatedJava: FilePath
    let environment: [String: String]

    var identity: Identity {
        Identity(
            project: project,
            buildRoot: buildRoot,
            ndk: ndk,
            nucleusLibrary: nucleusLibrary,
            swiftJavaLibrary: swiftJavaLibrary,
            generatedJava: generatedJava)
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            tools: [
                ActionToolRequirement(
                    "gradle-wrapper",
                    executable: .path(project.appending("gradlew")),
                    role: .semantic)
            ],
            effects: [
                // Gradle reads the project and writes only where it is told.
                ActionEffect(.read, scope: .checkout(project)),
                ActionEffect(.readWrite, scope: .output(buildRoot)),
                ActionEffect(.read, scope: .input(nucleusLibrary)),
                ActionEffect(.read, scope: .input(swiftJavaLibrary)),
                ActionEffect(.read, scope: .input(generatedJava)),
            ],
            executionPlatform: .macOSARM64Native)
    }

    func execute(in context: ActionContext) async throws {
        let result = try await context.commands.execute(
            CommandSpec(
                executable: .path(project.appending("gradlew")),
                arguments: [
                    "verifyDebug",
                    // Gradle keeps its project cache beside its outputs rather
                    // than in the checkout's `.gradle`.
                    "--project-cache-dir", buildRoot.appending("project-cache").string,
                    "-Pnucleus.buildRoot=\(buildRoot.appending("projects").string)",
                    "-Pnucleus.androidNdk=\(ndk.string)",
                    "-Pnucleus.nativeLibrary=\(nucleusLibrary.string)",
                    "-Pnucleus.swiftJavaLibrary=\(swiftJavaLibrary.string)",
                    "-Pnucleus.generatedJava=\(generatedJava.string)",
                    "-Pnucleus.cxxRuntime=\(androidNDKCxxRuntimePath(ndk).string)",
                ],
                workingDirectory: project,
                environment: environment))
        guard result.succeeded else {
            throw result.executionFailure(reason: "Android project verification failed")
        }
    }
}
