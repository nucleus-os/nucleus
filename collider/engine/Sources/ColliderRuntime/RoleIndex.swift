import ColliderCore
import Foundation
import SystemPackage

/// The identities one build role produced for one revision, by task.
///
/// The other role fetches that role's products through it and never hashes
/// that role's tasks itself, because their tools exist only on that role's
/// hosts. CI hands it between the jobs of one run.
public struct RoleIndex: Equatable, Sendable {
    public let identities: [TaskID: ArtifactDigest]

    public init(identities: [TaskID: ArtifactDigest]) {
        self.identities = identities
    }

    public init(contentsOf path: FilePath) throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: path.string))
        let entries = try JSONDecoder().decode([String: String].self, from: data)
        var identities: [TaskID: ArtifactDigest] = [:]
        for (task, digest) in entries {
            guard let parsed = ArtifactDigest(sha256Hex: digest) else {
                throw RoleIndexFailure.malformedDigest(path: path, task: task)
            }
            identities[TaskID(rawValue: task)] = parsed
        }
        self.identities = identities
    }

    public func write(to path: FilePath) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let entries = Dictionary(
            uniqueKeysWithValues: identities.map { ($0.key.rawValue, $0.value.hexadecimal) })
        try FileManager.default.createDirectory(
            atPath: path.removingLastComponent().string, withIntermediateDirectories: true)
        try encoder.encode(entries).write(to: URL(fileURLWithPath: path.string))
    }
}

public enum RoleIndexFailure: Error, CustomStringConvertible {
    case malformedDigest(path: FilePath, task: String)

    public var description: String {
        switch self {
        case .malformedDigest(let path, let task):
            "role index \(path) names a malformed identity for '\(task)'"
        }
    }
}
