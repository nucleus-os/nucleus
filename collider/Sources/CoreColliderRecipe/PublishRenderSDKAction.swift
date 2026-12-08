import ColliderCore
import Foundation
import LinuxHostColliderRecipe
import SystemPackage

struct PublishRenderSDKAction: ColliderAction {
    struct Identity: ColliderActionIdentity {
        let sdk: FilePath
        let links: [(name: String, target: String)]

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.sdk == rhs.sdk
                && lhs.links.elementsEqual(rhs.links) {
                    $0.name == $1.name && $0.target == $1.target
                }
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(sdk)
            for link in links {
                hasher.combine(link.name)
                hasher.combine(link.target)
            }
        }

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: sdk)
            encoder.appendSequence(links) { linkEncoder, link in
                linkEncoder.append(link.name)
                linkEncoder.append(canonicalizingPathsIn: link.target)
            }
        }
    }

    static let kind: ActionKind = "core.publish-render-sdk"

    let sdk: FilePath
    /// The role of the platform the SDK is for, which builds what it links.
    let executionPlatform: ExecutionPlatform
    /// Targets name what the consumer sees. This SDK's include directories are
    /// read only inside sandbox, where the checkout is mounted at its
    /// canonical location, so a link naming this host's path resolves where it
    /// is written and dangles where it is used.
    let links: [(name: String, target: String)]

    var identity: Identity { Identity(sdk: sdk, links: links) }

    var requirements: ActionRequirements {
        ActionRequirements(
            effects: [
                ActionEffect(.write, scope: .publication(sdk))
            ], executionPlatform: executionPlatform)
    }

    func execute(in context: ActionContext) async throws {
        for link in links {
            try context.files.replaceSymlink(
                at: sdk.appending(link.name),
                target: link.target)
        }
    }
}
