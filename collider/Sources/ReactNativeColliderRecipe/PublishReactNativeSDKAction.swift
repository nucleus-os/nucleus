import ColliderCore
import Foundation
import LinuxHostColliderRecipe
import SystemPackage

struct PublishReactNativeSDKAction: ColliderAction {
    struct SDKLink: Hashable, Sendable {
        let name: String
        /// Names what the consumer sees, not where this host keeps it.
        let target: String

        init(_ link: (name: String, target: String)) {
            name = link.name
            target = link.target
        }
    }

    struct Identity: ColliderActionIdentity {
        let sdk: FilePath
        let boostSource: FilePath
        let boostHeaders: FilePath
        let links: [SDKLink]

        func encode(into encoder: inout IdentityEncoder) {
            encoder.append(path: sdk)
            encoder.append(path: boostSource)
            encoder.append(path: boostHeaders)
            encoder.appendSequence(links) { linkEncoder, link in
                linkEncoder.append(link.name)
                linkEncoder.append(canonicalizingPathsIn: link.target)
            }
            // Bumped when what this action does with identical inputs changes,
            // so a published tree that predates the change is republished
            // everywhere rather than only where someone thinks to delete it.
            // 2: the declared links became the complete set, and publishing
            // removes the ones it no longer names.
            encoder.appendBehaviorRevision(2)
        }
    }

    static let kind: ActionKind = "rn.publish-native-sdk"

    let sdk: FilePath
    let boostSource: FilePath
    let boostHeaders: FilePath
    let links: [(name: String, target: String)]

    var identity: Identity {
        Identity(
            sdk: sdk,
            boostSource: boostSource,
            boostHeaders: boostHeaders,
            links: links.map(SDKLink.init))
    }

    var requirements: ActionRequirements {
        ActionRequirements(
            effects: [
                ActionEffect(.read, scope: .input(boostSource)),
                // Read as well as written: publishing now reads what the
                // include directory holds so it can remove links it no longer
                // declares.
                ActionEffect(.readWrite, scope: .publication(sdk)),
            ], executionPlatform: .macOSARM64Native)
    }

    func execute(in context: ActionContext) async throws {
        try context.files.remove(boostHeaders)
        try context.files.copyTree(from: boostSource, to: boostHeaders)
        for link in links {
            try context.files.replaceSymlink(
                at: sdk.appending(link.name),
                target: link.target)
        }
        try pruneUndeclaredLinks(in: context)
    }

    /// Removes links this action no longer declares.
    ///
    /// The declared set is the whole set: a link that stops being declared
    /// keeps naming wherever it pointed when it was, which outlives the layout
    /// that produced it. Publishing writes each declared link and would
    /// otherwise leave the rest untouched, so a renamed or retired one stays on
    /// the include path forever, pointing at a tree that has since moved or
    /// disappeared. Only symbolic links are considered: the boost headers next
    /// to them are a real directory this action copies.
    private func pruneUndeclaredLinks(in context: ActionContext) throws {
        let includeRoot = sdk.appending("include")
        let prefix = "include/"
        let declared = Set(
            links.map(\.name)
                .filter { $0.hasPrefix(prefix) }
                .map { String($0.dropFirst(prefix.count)) })
        for entry in try context.files.listDirectory(includeRoot)
        where entry.metadata.type == .symbolicLink
            && !declared.contains(entry.relativePath)
        {
            try context.files.remove(entry.path)
        }
    }
}
