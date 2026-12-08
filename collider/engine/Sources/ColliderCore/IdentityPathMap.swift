import SystemPackage

/// Where a staged native SDK's include tree links back into the checkout.
///
/// A staged SDK links to source rather than copying it, and each link records
/// the path its consumer sees rather than the path that wrote it. An include
/// path under one of these therefore names a checkout directory without being
/// written as one, so a mount set derived only from paths literally under the
/// checkout root drops it and the container follows the link to a directory it
/// cannot see. Every SDK that stages such links states them once, in the same
/// table that creates them.
public struct StagedSDKCheckoutLink: Sendable {
    /// The link's path inside the staged SDK.
    public let link: FilePath
    /// The checkout directory it resolves to.
    public let checkout: FilePath
    /// What a container reads when a flag names `link` itself rather than
    /// something under it.
    ///
    /// Stated separately because a flag names the linked root while the
    /// headers under it are written relative to that root, and a vendored root
    /// is mostly not headers. Skia's is 199,180 files, 186,748 of them a
    /// `third_party` tree, to reach about four thousand; Hermes vendors 7,704
    /// files of `external` and 3,499 more of tests, tools, and benchmarks to
    /// reach 536. Naming a root whole is right only where it is small enough
    /// that establishing which part is read would cost more than mounting it.
    public let rootRelativeSubtrees: [FilePath]

    public init(
        link: FilePath,
        checkout: FilePath,
        rootRelativeSubtrees: [FilePath]
    ) {
        self.link = link
        self.checkout = checkout
        self.rootRelativeSubtrees = rootRelativeSubtrees
    }

    /// The whole linked directory, for a link whose root is small enough that
    /// naming it entirely is cheaper than establishing which parts are read.
    public init(link: FilePath, checkout: FilePath) {
        self.init(
            link: link,
            checkout: checkout,
            rootRelativeSubtrees: [checkout])
    }
}

public struct IdentityPathRoot: Hashable, Sendable {
    public let name: String
    public let path: FilePath

    public init(name: String, path: FilePath) {
        precondition(!name.isEmpty)
        precondition(path.isAbsolute && path.isLexicallyNormal)
        precondition(path.string != "/")
        self.name = name
        self.path = path
    }
}

public struct IdentityPathMap: Hashable, Sendable {
    public static let empty = IdentityPathMap(roots: [])

    public let roots: [IdentityPathRoot]

    public init(roots: [IdentityPathRoot]) {
        precondition(Set(roots.map(\.name)).count == roots.count)
        precondition(Set(roots.map(\.path)).count == roots.count)
        self.roots = roots.sorted {
            if $0.path.string.count != $1.path.string.count {
                return $0.path.string.count > $1.path.string.count
            }
            return $0.name < $1.name
        }
    }

    public func canonicalize(_ value: String) -> String {
        roots.reduce(value) { result, root in
            replacingPathRoot(
                root.path.string,
                with: "${\(root.name)}",
                in: result)
        }
    }
}

extension IdentityPathMap {
    /// The declared root a path lies under and its path below that root, or
    /// nil for a path under no root. A task product names its outputs this
    /// way, so the machine that fetches it places them under its own roots.
    public func placement(of path: FilePath) -> (root: String, relativePath: String)? {
        for root in roots {
            let prefix = root.path.string
            if path.string == prefix { return (root.name, "") }
            guard path.string.hasPrefix(prefix + "/") else { continue }
            return (root.name, String(path.string.dropFirst(prefix.count + 1)))
        }
        return nil
    }

    /// The path a placement names on this machine, or nil when this map
    /// declares no root of that name or the relative path leaves the root.
    public func resolve(root name: String, relativePath: String) -> FilePath? {
        guard let root = roots.first(where: { $0.name == name }) else { return nil }
        guard !relativePath.split(separator: "/").contains("..") else { return nil }
        return relativePath.isEmpty ? root.path : root.path.appending(relativePath)
    }
}

extension IdentityPathMap {
    /// Where a declared root appears inside an execution environment.
    ///
    /// One declaration of placement serves identity and execution alike: the
    /// same root resolves to `${name}` in an identity and to `/nucleus-name`
    /// in a container, so the two cannot disagree about which prefix is
    /// placement. A path under no declared root is not placement and is
    /// returned unchanged.
    ///
    /// The name is a single root-level component because a container image's
    /// root filesystem is read only: the runtime binds onto a target it can
    /// reach, and a nested target would require creating its parent there.
    /// Every other mount this build system declares is root-level for the same
    /// reason.
    public func executionPath(_ path: FilePath) -> String {
        for root in roots {
            let prefix = root.path.string
            guard path.string == prefix || path.string.hasPrefix(prefix + "/")
            else { continue }
            return "/nucleus-\(root.name)" + path.string.dropFirst(prefix.count)
        }
        return path.string
    }

    /// Whether a declared root appears literally in already-encoded bytes.
    ///
    /// Identity bytes computed elsewhere may have resolved through a different
    /// map, or none. A declared root surviving into them is placement leaking
    /// into identity: the same source at another location hashes differently
    /// and shares nothing with it, which is the whole cost these roots exist to
    /// remove.
    public func containsDeclaredRoot(inEncoded bytes: [UInt8]) -> Bool {
        !declaredRoots(inEncoded: bytes).isEmpty
    }

    /// Every declared root that leaked. Naming them is what makes the failure
    /// actionable, and naming all of them at once keeps a caller from fixing
    /// one root per rebuild when a single site leaked several.
    public func declaredRoots(inEncoded bytes: [UInt8]) -> [IdentityPathRoot] {
        guard !roots.isEmpty else { return [] }
        // Identity payloads are mostly digests, so the scan looks for the roots
        // rather than decoding the bytes as text.
        return roots.filter { root in
            bytes.containsSubsequence(Array(root.path.string.utf8))
        }
    }
}

extension [UInt8] {
    /// Whether `pattern` appears anywhere in these bytes.
    ///
    /// Compared in place. Slicing a candidate window into a new array to
    /// compare it allocates once per starting offset -- for every declared root,
    /// against every task's identity payload, on every plan -- and comparing
    /// the bytes where they already are costs nothing beyond the comparison.
    fileprivate func containsSubsequence(_ pattern: [UInt8]) -> Bool {
        guard !pattern.isEmpty, count >= pattern.count else { return false }
        let first = pattern[0]
        let limit = count - pattern.count
        var start = 0
        while start <= limit {
            if self[start] == first {
                var offset = 1
                while offset < pattern.count,
                    self[start + offset] == pattern[offset]
                {
                    offset += 1
                }
                if offset == pattern.count { return true }
            }
            start += 1
        }
        return false
    }
}

public enum PortableIdentityPathFailure: Error, CustomStringConvertible, Sendable {
    case unrecognizedAbsoluteHostPath(String)

    public var description: String {
        switch self {
        case .unrecognizedAbsoluteHostPath(let value):
            "portable identity contains an unrecognized absolute host path: \(value)"
        }
    }
}

private func replacingPathRoot(
    _ root: String,
    with replacement: String,
    in value: String
) -> String {
    var result = ""
    var cursor = value.startIndex
    while let range = value.range(of: root, range: cursor..<value.endIndex) {
        let suffixIsBoundary =
            range.upperBound == value.endIndex
            || value[range.upperBound] == "/"
            || value[range.upperBound] == "="
        guard suffixIsBoundary else {
            result += value[cursor..<range.upperBound]
            cursor = range.upperBound
            continue
        }
        result += value[cursor..<range.lowerBound]
        result += replacement
        cursor = range.upperBound
    }
    result += value[cursor...]
    return result
}

/// Product identity accepts semantic values directly. A placement path is a
/// producer defect; encoding must reject it rather than repair it.
func requirePortableIdentityValue(_ value: String) throws {
    guard !containsAbsoluteHostPath(value) else {
        throw PortableIdentityPathFailure.unrecognizedAbsoluteHostPath(value)
    }
}

private func containsAbsoluteHostPath(_ value: String) -> Bool {
    if value.contains("file://") { return true }
    for index in value.indices where value[index] == "/" {
        let next = value.index(after: index)
        if next < value.endIndex, value[next] == "/" {
            continue
        }
        if index == value.startIndex { return true }
        let previous = value[value.index(before: index)]
        if previous.isWhitespace || "=,:;\"'([{".contains(previous) {
            return true
        }
        let tokenStart =
            value[..<index].lastIndex(where: { $0.isWhitespace })
            .map { value.index(after: $0) } ?? value.startIndex
        let tokenPrefix = value[tokenStart..<index]
        if tokenPrefix == "-I" || tokenPrefix == "-L" || tokenPrefix == "-F" {
            return true
        }
    }
    return false
}
