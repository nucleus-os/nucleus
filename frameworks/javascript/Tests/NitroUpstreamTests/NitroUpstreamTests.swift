import CxxStdlib
import Foundation
import JavaScriptExecution
import NitroUpstreamTestSupport
import Testing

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

/// A case's outcome, settled once by whichever comes first: the case or its
/// deadline.
@MainActor
private final class Outcome {
    private var continuation: CheckedContinuation<String?, Never>?

    init(_ continuation: CheckedContinuation<String?, Never>) {
        self.continuation = continuation
    }

    /// Ends the wait with why the case failed, or nil when it passed.
    func settle(_ failure: String?) {
        continuation?.resume(returning: failure)
        continuation = nil
    }
}

/// Upstream Nitro's standalone suite in the main actor's runtime, against
/// the fixture modules Collider builds from their Bitmeadow output. The
/// runtime's registry holds those modules' classes and no others.
@Suite(.serialized) @MainActor struct NitroUpstreamTests {
    /// The time a case has unless the bundle names another, as upstream's
    /// runners set it.
    private static let caseTimeoutMilliseconds: UInt32 = 10_000

    /// Runs one case of the bundle `runtime` evaluated, then the work the
    /// case left. Returns why it failed.
    private func failure(of name: String, in runtime: JavaScriptRuntime) async -> String? {
        let limit = NitroUpstreamTestTimeout(
            runtime.native, std.string(name), Self.caseTimeoutMilliseconds)
        guard limit != 0 else {
            return "getNitroTestTimeoutMs must return a positive uint32 timeout or undefined"
        }
        var deadline: Task<Void, Never>?
        let failure = await withCheckedContinuation { continuation in
            let outcome = Outcome(continuation)
            // The case settles inside the runtime, on the main actor. The
            // `std::function` owns the closure until the runtime drops it.
            let completion = unsafe NitroUpstreamTestCompletion { reason in
                let failure = unsafe reason.map { unsafe String(cString: $0) }
                MainActor.assumeIsolated { outcome.settle(failure) }
            }
            unsafe NitroUpstreamTestStart(runtime.native, std.string(name), completion)
            deadline = Task {
                guard (try? await Task.sleep(for: .milliseconds(Int(limit)))) != nil else { return }
                outcome.settle("Timed out after \(limit)ms")
            }
        }
        deadline?.cancel()
        guard failure == nil else { return failure }

        let settled = ContinuousClock.now + .milliseconds(Int(limit))
        while runtime.hasQueuedTasks {
            guard ContinuousClock.now < settled else {
                return "Timed out after \(limit)ms while the work the case left ran"
            }
            await Task.yield()
        }
        return nil
    }

    /// Runs `cases` in order in one new runtime and stops at the first
    /// failure. Returns how many cases it ran, and that failure.
    private func run(_ cases: [String], of bundle: UpstreamBundle) async -> (
        ran: Int, failure: String?
    ) {
        var classes = JavaScriptClasses()
        classes.register(NitroUpstreamTestClasses())
        let runtime = JavaScriptRuntime.main(classes: classes) {}
        defer { runtime.close() }
        NitroUpstreamTestInstall(runtime.native)
        do {
            _ = try runtime.evaluate(bundle.source, sourceURL: "runtime-tests.js")
        } catch {
            return (0, "The bundle could not load: \(error.message)\n\(error.stack)")
        }
        for (index, name) in cases.enumerated() {
            if let failure = await failure(of: name, in: runtime) {
                return (index + 1, "\(name): \(failure)")
            }
        }
        return (cases.count, nil)
    }

    @Test func theBundleHoldsSuites() throws {
        let bundle = try UpstreamBundle.shared.get()
        #expect(!bundle.suites.isEmpty)
        #expect(bundle.suites.values.allSatisfy { !$0.isEmpty })
    }

    /// Every case of a suite passes. A runtime stops at its first failure,
    /// so the cases after it run in a new one and each failure is reported.
    @Test(arguments: UpstreamBundle.suiteNames)
    func everyCasePasses(suite: String) async throws {
        let bundle = try UpstreamBundle.shared.get()
        var remaining = bundle.cases(of: suite)
        #expect(!remaining.isEmpty)
        while !remaining.isEmpty {
            let (ran, failure) = await run(remaining, of: bundle)
            guard let failure else { return }
            Issue.record("\(failure)")
            guard ran != 0 else { return }
            remaining.removeFirst(ran)
        }
    }
}
