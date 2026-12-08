import ColliderCore
import Foundation
import LinuxHostColliderRecipe
import SystemPackage

struct GenerateReactNativeCodeAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let root: FilePath
        let nodeModules: FilePath
        let output: FilePath

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: root)
            encoder.append(path: nodeModules)
            encoder.append(path: output)
            encoder.append("android")
            encoder.append("app")
            encoder.append(true)
            // Bumped when what this action does with identical inputs changes,
            // so the stale output invalidates everywhere rather than only where
            // someone thinks to delete it. 2: discovery scans the materialized
            // workspace instead of the checkout.
            encoder.appendBehaviorRevision(2)
        }
    }

    static let kind: ActionKind = "rn.generate-codegen"

    let root: FilePath
    let nodeModules: FilePath
    let output: FilePath
    let environment: [String: String]

    var identity: Identity {
        Identity(root: root, nodeModules: nodeModules, output: output)
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            tools: [
                ActionToolRequirement(
                    "node", executable: .named("node"), role: .semantic)
            ],
            effects: [
                ActionEffect(.read, scope: .checkout(root)),
                ActionEffect(.read, scope: .input(nodeModules)),
                ActionEffect(.write, scope: .output(output)),
            ],
            executionPlatform: .macOSARM64Native)
    }

    func execute(in context: ActionContext) async throws {
        try context.files.remove(output)
        try context.files.createDirectory(output)
        let result = try await context.commands.execute(
            CommandSpec(
                executable: .named("node"),
                arguments: [
                    // Named absolutely in the materialized workspace: the
                    // checkout carries no `node_modules`, because a build that
                    // installed one there would be writing the tree it reads.
                    nodeModules.appending(
                        "react-native/scripts/generate-codegen-artifacts.js"
                    ).string,
                    // The workspace, not the checkout: the script discovers
                    // which libraries declare a codegen configuration by
                    // scanning `node_modules` under this path, and pointing it
                    // at a tree without one silently generates the application
                    // spec alone, leaving every library's component headers
                    // missing at C++ compile time rather than failing here.
                    "--path", nodeModules.removingLastComponent().string,
                    "--targetPlatform", "android",
                    "--outputPath", output.string,
                    "--source", "app",
                    "--forceOutputPath",
                ],
                workingDirectory: nodeModules.removingLastComponent(),
                environment: environment))
        guard result.succeeded else {
            throw result.executionFailure(reason: "React Native code generation failed")
        }
    }
}
