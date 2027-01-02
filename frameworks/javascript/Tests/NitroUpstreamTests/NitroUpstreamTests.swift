import Foundation
import NitroUpstreamTestSupport
import Testing

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Upstream Nitro's standalone tests as its bundler wrote them: the bundle a
/// runtime evaluates, and each suite's cases by name.
private struct UpstreamBundle: Sendable {
    let source: String
    let suites: [String: [String]]
    /// The cases upstream excludes, each by what excludes it: a platform or
    /// a release build.
    let exclusions: [String: [String: String]]

    /// The bundle in the directory the lane names, or why it cannot be read.
    static let shared = Result { try UpstreamBundle() }

    /// The suites' names, and none when the bundle cannot be read: the
    /// suite's own test reports that.
    static var suiteNames: [String] {
        (try? shared.get().suites.keys.sorted()) ?? []
    }

    private struct Missing: Error, CustomStringConvertible {
        let description =
            "BITMEADOW_TEST_FIXTURE names no directory: run the suite through its Collider lane."
    }

    private init() throws {
        guard let path = ProcessInfo.processInfo.environment["BITMEADOW_TEST_FIXTURE"] else {
            throw Missing()
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let decoder = JSONDecoder()
        source = try String(
            contentsOf: directory.appendingPathComponent("runtime-tests.js"), encoding: .utf8)
        suites = try decoder.decode(
            [String: [String]].self,
            from: Data(contentsOf: directory.appendingPathComponent("runtime-tests.json")))
        exclusions = try decoder.decode(
            [String: [String: String]].self,
            from: Data(contentsOf: directory.appendingPathComponent("runtime-test-skips.json")))
    }

    /// The cases of `suite` this build runs. Bitmeadow's modules are the
    /// Swift and C++ that upstream's Apple platforms run, so their
    /// exclusions hold here. Upstream's exclusions for a release build do
    /// not: the fork checks what JavaScript passes in every build.
    func cases(of suite: String) -> [String] {
        (suites[suite] ?? []).filter { name in exclusions[name]?["apple"] == nil }
    }
}

/// Upstream Nitro's standalone suite against the fixture modules Collider
/// builds from their Bitmeadow output.
@Suite(.serialized) struct NitroUpstreamTests {
    /// The watchdog over one case, as upstream's runners set it.
    private static let caseTimeoutMilliseconds: UInt32 = 10_000

    /// The first failure among `cases` run in one runtime, which starts with
    /// the failing case's name.
    private func firstFailure(running cases: [String], of source: String) -> String? {
        // Each name is a C string the call reads, freed after it. strdup
        // returns NULL only when memory is exhausted.
        let names = unsafe cases.map { unsafe UnsafePointer<CChar>(strdup($0)!) }
        defer {
            for unsafe name in unsafe names { unsafe free(UnsafeMutablePointer(mutating: name)) }
        }
        // The runner returns a NUL-terminated string the caller owns.
        guard
            let failure = unsafe NitroUpstreamTestRunCases(
                source, names, UInt32(cases.count), Self.caseTimeoutMilliseconds)
        else { return nil }
        defer { unsafe free(failure) }
        return unsafe String(cString: failure)
    }

    @Test func theBundleHoldsSuites() throws {
        let bundle = try UpstreamBundle.shared.get()
        #expect(!bundle.suites.isEmpty)
        #expect(bundle.suites.values.allSatisfy { !$0.isEmpty })
    }

    /// Every case of a suite passes. A runtime stops at its first failure,
    /// so the cases after it run in a new one and each failure is reported.
    @Test(arguments: UpstreamBundle.suiteNames)
    func everyCasePasses(suite: String) throws {
        let bundle = try UpstreamBundle.shared.get()
        var remaining = bundle.cases(of: suite)
        #expect(!remaining.isEmpty)
        while !remaining.isEmpty {
            guard let failure = firstFailure(running: remaining, of: bundle.source) else { return }
            Issue.record("\(failure)")
            guard let failed = remaining.firstIndex(where: { failure.hasPrefix($0) }) else {
                return
            }
            remaining.removeFirst(failed + 1)
        }
    }
}
