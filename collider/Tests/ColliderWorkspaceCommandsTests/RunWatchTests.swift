import ColliderCore
import ColliderPersistence
import Foundation
import Synchronization
import SystemPackage
import Testing

@testable import ColliderWorkspaceCommands

private final class WatchCapture: Sendable {
    private let storage = Mutex<[RunWatchRecord]>([])

    func append(_ record: RunWatchRecord) {
        storage.withLock { $0.append(record) }
    }

    var records: [RunWatchRecord] {
        storage.withLock { $0 }
    }
}

private func temporaryRegistry(_ name: String) -> (RunRegistry, URL) {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-run-watch-\(name)-\(UUID().uuidString)",
        isDirectory: true)
    return (RunRegistry(root: FilePath(directory.path)), directory)
}

private func plan(_ task: TaskID) -> TaskPlanEntry {
    TaskPlanEntry(
        task: task,
        identity: ArtifactDigest(bytes: [3]),
        isClean: false,
        explanation: "artifact is dirty",
        coordinates: nil)
}

@Test func runWatchFollowsALiveRunToItsFailure() async throws {
    let (registry, directory) = temporaryRegistry("live")
    defer { try? FileManager.default.removeItem(at: directory) }
    let run = try await registry.begin(command: ["collider", "test", "fixture"])
    let compiled = TaskID(rawValue: "fixture.compile")
    let broken = TaskID(rawValue: "fixture.broken")
    try await registry.recordPlan([plan(compiled), plan(broken)], in: run)
    try await registry.record(.task(.started(compiled)), in: run)

    let log = directory.appendingPathComponent("broken.log")
    try Data(
        """
        [1/9] compiling
        main.cpp:3:1: \u{1B}[1;31merror: \u{1B}[0mexpected ';'
            3 | int x
              |      ^
        ninja: build stopped: subcommand failed.
        """.utf8
    ).write(to: log)

    let capture = WatchCapture()
    let snapshot = try await registry.recordedRun(run.id)
    let watcher = RunWatcher(
        registry: registry,
        isInterrupted: { false },
        emit: { capture.append($0) },
        pollInterval: .milliseconds(10))
    let watch = Task { try await watcher.watch(snapshot) }

    try await Task.sleep(for: .milliseconds(50))
    try await registry.record(.task(.succeeded(compiled)), in: run)
    try await registry.record(.task(.started(broken)), in: run)
    try await registry.record(
        .task(
            .failed(
                task: broken,
                failure: ExecutionFailure(
                    task: broken, logPath: log.path, reason: "compile failed"))),
        in: run)
    try await registry.finish(run, status: .failed, failedTasks: [broken])

    let status = try await watch.value
    let records = capture.records
    #expect(status == .failed)
    #expect(
        records.map(\.event) == [
            .attached, .taskSucceeded, .taskStarted, .taskFailed, .finished,
        ])
    // The watch attached while the compile was already running, so it says
    // so rather than repeating a start it did not see.
    #expect(records[0].activeTasks == ["fixture.compile"])
    #expect(records[0].totalTasks == 2)
    // A task that started before the watch attached still gets its duration,
    // because the watch replays the run from its first event.
    #expect(records[1].durationSeconds != nil)
    let failure = records[3]
    #expect(failure.task == "fixture.broken")
    #expect(failure.reason == "compile failed")
    #expect(failure.log == log.path)
    #expect(failure.errors?.first == "main.cpp:3:1: error: expected ';'")
    #expect(records[4].status == .failed)
    #expect(records[4].failedTasks == ["fixture.broken"])
}

@Test func runWatchOfAFinishedRunReportsItsResultAndEnds() async throws {
    let (registry, directory) = temporaryRegistry("finished")
    defer { try? FileManager.default.removeItem(at: directory) }
    let run = try await registry.begin(command: ["collider", "build", "fixture"])
    let task = TaskID(rawValue: "fixture.build")
    try await registry.recordPlan([plan(task)], in: run)
    try await registry.record(.task(.started(task)), in: run)
    try await registry.record(.task(.succeeded(task)), in: run)
    try await registry.finish(run, status: .succeeded)

    let capture = WatchCapture()
    let status = try await RunWatcher(
        registry: registry,
        isInterrupted: { false },
        emit: { capture.append($0) }
    ).watch(try await registry.recordedRun(run.id))

    #expect(status == .succeeded)
    #expect(capture.records.map(\.event) == [.attached, .finished])
    #expect(capture.records[0].completedTasks == 1)
}

@Test func runWatchStopsWhenInterrupted() async throws {
    let (registry, directory) = temporaryRegistry("interrupted")
    defer { try? FileManager.default.removeItem(at: directory) }
    let run = try await registry.begin(command: ["collider", "build", "fixture"])
    let watcher = RunWatcher(
        registry: registry,
        isInterrupted: { true },
        emit: { _ in },
        pollInterval: .milliseconds(10))
    await #expect(throws: CancellationError.self) {
        try await watcher.watch(try await registry.recordedRun(run.id))
    }
    try await registry.finish(run, status: .succeeded)
}

@Test func runWatchTextNamesTheTaskAndItsErrors() {
    var record = RunWatchRecord(event: .taskFailed, runID: "run", time: "t")
    record.task = "swift.package.test.sha256:abc"
    record.label = "linux:nucleus:Tests"
    record.durationSeconds = 75
    record.reason = "Swift package command failed"
    record.errors = ["a.cpp:1:1: error: boom"]
    #expect(
        RunWatcher.text(record) == """
            FAILED     linux:nucleus:Tests (swift.package.test.sha256:abc)  1m 15s
              reason: Swift package command failed
              errors:
                a.cpp:1:1: error: boom
            """)
}

@Test func durationsReadAtTheirScale() {
    #expect(formatDuration(340_000_000) == "340ms")
    #expect(formatDuration(seconds: 6.14) == "6.1s")
    #expect(formatDuration(seconds: 320.2) == "5m 20s")
    #expect(formatDuration(seconds: 3_725) == "1h 2m")
}
