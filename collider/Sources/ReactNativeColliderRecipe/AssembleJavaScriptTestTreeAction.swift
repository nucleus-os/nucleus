import ColliderCore
import Foundation
import LinuxHostColliderRecipe
import SystemPackage

/// Assembles the JavaScript test tree: the installed workspace, whose
/// members hold only their manifests, with each member's sources copied in.
/// Node and Metro resolve a symbolic link to its real path, so the tree is a
/// copy rather than links into the installed workspace: a link would resolve
/// back to members that hold nothing but manifests.
struct AssembleJavaScriptTestTreeAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let root: FilePath
        let workspace: FilePath
        let output: FilePath

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: root)
            encoder.append(path: workspace)
            encoder.append(path: output)
        }
    }

    static let kind: ActionKind = "rn.assemble-javascript-test-tree"

    let root: FilePath
    let workspace: FilePath
    let output: FilePath

    var identity: Identity { Identity(root: root, workspace: workspace, output: output) }

    var requirements: ActionRequirements {
        ActionRequirements(
            effects: [
                ActionEffect(.read, scope: .checkout(root)),
                ActionEffect(.read, scope: .scratch(workspace)),
                ActionEffect(.readWrite, scope: .scratch(output)),
            ],
            lane: .hostExclusive,
            executionPlatform: .macOSARM64Native)
    }

    func execute(in context: ActionContext) async throws {
        try? context.files.remove(output)
        try context.files.copyTree(from: workspace, to: output)
        for member in try reactNativeWorkspaceMembers(root: root, in: context) {
            let source = root.appending(member)
            for entry in try context.files.listRecursively(source)
            where entry.metadata.type == .regular
                && !entry.relativePath.split(separator: "/").contains("node_modules")
            {
                try context.files.copy(
                    from: entry.path,
                    to: output.appending(member).appending(entry.relativePath))
            }
        }
    }
}
