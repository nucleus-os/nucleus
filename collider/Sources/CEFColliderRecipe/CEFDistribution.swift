import Foundation

/// The official CEF binary distribution Nucleus consumes, as
/// `cef/distribution.json` pins it. CEF builds these from its release branch
/// and the Chromium release it names; Nucleus trusts that build and binds a
/// release to it by each archive's SHA-256.
package struct CEFDistribution: Decodable, Hashable, Sendable {
    package let cefVersion: String
    package let cefCommit: String
    package let chromiumVersion: String
    package let chromiumCommit: String
    /// Every library `libcef.so` may name in `DT_NEEDED` besides the target's
    /// dynamic loader. An application embedding CEF on Linux depends on these
    /// host-owned desktop libraries.
    package let linuxHostLibraries: [String]
    package let targets: [CEFDistributionTarget]

    package static let origin = "https://cef-builds.spotifycdn.com"

    /// CEF's major version, which `cef_version_info(0)` reports.
    package var majorVersion: Int {
        Int(cefVersion.prefix { $0 != "." }) ?? 0
    }

    package func validate() throws {
        func require(_ condition: Bool, _ message: String) throws {
            guard condition else { throw CEFDistributionFailure.invalid(message) }
        }
        try require(
            cefVersion.range(
                of: #"^[0-9]+\.[0-9]+\.[0-9]+\+g[0-9a-f]{7}\+chromium-[0-9.]+$"#,
                options: .regularExpression) != nil,
            "cefVersion is not a CEF release version: \(cefVersion)")
        try require(
            cefVersion.hasSuffix("+chromium-\(chromiumVersion)"),
            "cefVersion does not name chromiumVersion \(chromiumVersion)")
        let abbreviated = cefVersion.split(separator: "+")[1].dropFirst()
        try require(
            cefCommit.hasPrefix(abbreviated),
            "cefCommit does not match the commit cefVersion abbreviates")
        for commit in [cefCommit, chromiumCommit] {
            try require(
                commit.range(of: #"^[0-9a-f]{40}$"#, options: .regularExpression) != nil,
                "not a full commit: \(commit)")
        }
        try require(majorVersion > 0, "cefVersion has no major version")
        try require(
            !linuxHostLibraries.isEmpty
                && linuxHostLibraries == linuxHostLibraries.sorted()
                && Set(linuxHostLibraries).count == linuxHostLibraries.count
                && linuxHostLibraries.allSatisfy {
                    $0.range(
                        of: #"^lib[A-Za-z0-9_.+-]+\.so(\.[0-9]+)*$"#, options: .regularExpression)
                        != nil
                },
            "linuxHostLibraries must be a sorted, unique list of shared library names")
        try require(
            targets.map(\.name) == CEFTarget.allCases.map(\.rawValue),
            "targets must be exactly \(CEFTarget.allCases.map(\.rawValue))")
        for target in targets {
            try require(
                target.sha1.range(of: #"^[0-9a-f]{40}$"#, options: .regularExpression) != nil
                    && target.sha256.range(
                        of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil
                    && target.size > 0,
                "\(target.name) needs a SHA-1, a SHA-256, and a size")
            try require(
                target.platform == CEFTarget(rawValue: target.name)?.cefPlatform,
                "\(target.name) names CEF platform \(target.platform)")
        }
    }

    package func target(_ target: CEFTarget) -> CEFDistributionTarget {
        targets.first { $0.name == target.rawValue }!
    }

    /// The directory each archive unpacks to.
    package func directoryName(_ target: CEFTarget) -> String {
        "cef_binary_\(cefVersion)_\(target.cefPlatform)_minimal"
    }

    package func archiveName(_ target: CEFTarget) -> String {
        directoryName(target) + ".tar.bz2"
    }

    package func url(_ target: CEFTarget) -> URL {
        let name = archiveName(target).replacingOccurrences(of: "+", with: "%2B")
        return URL(string: "\(Self.origin)/\(name)")!
    }
}

package struct CEFDistributionTarget: Decodable, Hashable, Sendable {
    package let name: String
    package let platform: String
    package let sha1: String
    package let sha256: String
    package let size: Int
}

package enum CEFTarget: String, CaseIterable, Hashable, Sendable {
    case linuxARM64 = "linux-arm64"
    case linuxX86_64 = "linux-x86_64"
    case macOSARM64 = "macos-arm64"

    package var cefPlatform: String {
        switch self {
        case .linuxARM64: "linuxarm64"
        case .linuxX86_64: "linux64"
        case .macOSARM64: "macosarm64"
        }
    }

    /// The architecture the Linux packaging step names; nil on macOS.
    package var linuxArchitecture: String? {
        switch self {
        case .linuxARM64: "arm64"
        case .linuxX86_64: "x86_64"
        case .macOSARM64: nil
        }
    }
}

package enum CEFDistributionFailure: Error, CustomStringConvertible {
    case invalid(String)

    package var description: String {
        switch self {
        case .invalid(let message): "cef/distribution.json: \(message)"
        }
    }
}
