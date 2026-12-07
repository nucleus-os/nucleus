import ColliderCore
import ColliderPersistence
import Foundation

/// One line of `collider runs watch` output.
///
/// The stream exists so a person, a script, or an agent can follow a run
/// without parsing the event log: it says when the watch attached and how far
/// the run had got, then one record per task that starts, succeeds, fails, or
/// is cancelled, then exactly one `finished` record. Skipped tasks are counted
/// in the attach record rather than listed, because a mostly reused run would
/// otherwise bury the work it does under the work it does not.
struct RunWatchRecord: Codable, Equatable, Sendable {
    enum Event: String, Codable, Sendable {
        case attached
        case taskStarted
        case taskSucceeded
        case taskFailed
        case taskCancelled
        case taskBlocked
        case finished
    }

    let event: Event
    let runID: String
    let time: String
    var task: String?
    var label: String?
    var durationSeconds: Double?
    var status: RunStatus?
    var failedTasks: [String]?
    /// The failed tasks a blocked task depends on.
    var blockedBy: [String]?
    var reason: String?
    var log: String?
    var errors: [String]?
    var completedTasks: Int?
    var totalTasks: Int?
    var activeTasks: [String]?
}

/// Follows one recorded run to its end.
///
/// The watch replays the run's events from the start so it knows when every
/// running task began, reports where the run stands, and then reads only what
/// the owner appends. It ends on the run's terminal event, or, when the owner
/// exits without writing one, as soon as the owner's lease is free: the kernel
/// releases that lease with the process, so a watch never outlives the run it
/// follows. Collider owns SIGINT and SIGTERM, so an interrupt reaches the watch
/// through `isInterrupted` rather than by cancelling it.
struct RunWatcher {
    let registry: RunRegistry
    let isInterrupted: @Sendable () async -> Bool
    let emit: (RunWatchRecord) throws -> Void
    var pollInterval: Duration = .seconds(1)
    var livenessPolls = 5

    func watch(_ initial: RecordedRunSnapshot) async throws -> RunStatus {
        let timestamps = ISO8601DateFormatter()
        timestamps.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var snapshot = initial
        let runID = snapshot.run.id
        var reducer = RunEventReducer()
        var planConsumed = false
        var labels: [TaskID: String] = [:]
        var started: [TaskID: Date] = [:]
        var offset: UInt64 = 0

        func consumePlanIfRecorded() throws {
            guard !planConsumed, let tasks = snapshot.manifest.tasks else { return }
            let plan = tasks.values.map(\.plan).sorted { $0.task.rawValue < $1.task.rawValue }
            try reducer.consumePlan(plan, runID: runID)
            for entry in plan {
                if let attribution = entry.attribution { labels[entry.task] = attribution }
            }
            planConsumed = true
        }

        func record(_ event: RunWatchRecord.Event, at time: String) -> RunWatchRecord {
            RunWatchRecord(event: event, runID: runID.rawValue, time: time)
        }

        func taskRecord(
            _ event: RunWatchRecord.Event, _ task: TaskID, at time: String
        ) -> RunWatchRecord {
            var value = record(event, at: time)
            value.task = task.rawValue
            value.label = labels[task]
            if event != .taskStarted, let begin = started[task],
                let end = timestamps.date(from: time)
            {
                value.durationSeconds = (end.timeIntervalSince(begin) * 10).rounded() / 10
            }
            return value
        }

        func finished(
            _ status: RunStatus, failedTasks: [TaskID], reason: String?, at time: String
        ) throws -> RunStatus {
            var value = record(.finished, at: time)
            value.status = status
            value.failedTasks = failedTasks.isEmpty ? nil : failedTasks.map(\.rawValue)
            value.reason = reason
            let progress = reducer.progressSnapshot(at: Date())
            value.completedTasks = progress.completedTaskCount
            value.totalTasks = progress.totalTaskCount
            try emit(value)
            return status
        }

        /// Applies one event and reports it. Returns the run's final status
        /// when the event is the terminal one.
        func apply(_ event: RunEvent, reporting: Bool) throws -> RunStatus? {
            try reducer.consume(event)
            switch event.payload {
            case .task(.started(let task)):
                started[task] = timestamps.date(from: event.timestamp)
                if reporting { try emit(taskRecord(.taskStarted, task, at: event.timestamp)) }
            case .task(.succeeded(let task)):
                if reporting { try emit(taskRecord(.taskSucceeded, task, at: event.timestamp)) }
            case .task(.cancelled(let task)):
                if reporting { try emit(taskRecord(.taskCancelled, task, at: event.timestamp)) }
            case .task(.blocked(let task, let causes)):
                if reporting {
                    var value = taskRecord(.taskBlocked, task, at: event.timestamp)
                    value.blockedBy = causes.map(\.rawValue)
                    try emit(value)
                }
            case .task(.failed(let task, let failure)):
                if reporting {
                    var value = taskRecord(.taskFailed, task, at: event.timestamp)
                    value.reason = failure.reason
                    value.log = failure.logPath
                    let errors = failure.logPath.map { FailureLogExcerpt.lines(inLogAt: $0) }
                    value.errors = errors?.isEmpty == false ? errors : nil
                    try emit(value)
                }
            case .terminal(let terminal):
                return try finished(
                    terminal.status, failedTasks: terminal.failedTasks, reason: nil,
                    at: event.timestamp)
            default:
                break
            }
            return nil
        }

        try consumePlanIfRecorded()
        let replay = try await registry.events(in: snapshot, after: 0)
        offset = replay.offset
        var terminal: RunEvent?
        for event in replay.events {
            if case .terminal = event.payload {
                terminal = event
                continue
            }
            _ = try apply(event, reporting: false)
        }

        var attached = record(.attached, at: timestamps.string(from: Date()))
        attached.status = snapshot.manifest.status
        let progress = reducer.progressSnapshot(at: Date(), maximumRows: 64)
        attached.completedTasks = progress.completedTaskCount
        attached.totalTasks = progress.totalTaskCount
        attached.activeTasks = progress.activeRows.map { labels[$0.task] ?? $0.task.rawValue }
        try emit(attached)

        if let terminal, let status = try apply(terminal, reporting: true) { return status }
        if snapshot.manifest.status != .running {
            return try finished(
                snapshot.manifest.status, failedTasks: snapshot.manifest.failedTasks,
                reason: nil, at: snapshot.manifest.finishedAt ?? attached.time)
        }

        var idlePolls = 0
        while true {
            try await Task.sleep(for: pollInterval)
            if await isInterrupted() { throw CancellationError() }
            if !planConsumed {
                snapshot = try await registry.recordedRun(runID)
                try consumePlanIfRecorded()
            }
            let next = try await registry.events(in: snapshot, after: offset)
            offset = next.offset
            for event in next.events {
                if let status = try apply(event, reporting: true) { return status }
            }
            idlePolls = next.events.isEmpty ? idlePolls + 1 : 0
            guard idlePolls >= livenessPolls else { continue }
            idlePolls = 0
            guard !(try await registry.ownerHoldsLease(snapshot)) else { continue }
            // The owner may have written its terminal event just before it
            // exited; read once more before declaring the run abandoned.
            let last = try await registry.events(in: snapshot, after: offset)
            offset = last.offset
            for event in last.events {
                if let status = try apply(event, reporting: true) { return status }
            }
            return try finished(
                .interrupted, failedTasks: [],
                reason: "owning Collider process exited before finalization",
                at: timestamps.string(from: Date()))
        }
    }

    static func text(_ record: RunWatchRecord) -> String {
        let name =
            if let task = record.task {
                record.label.map { "\($0) (\(task))" } ?? task
            } else {
                ""
            }
        let duration = record.durationSeconds.map { "  \(formatDuration(seconds: $0))" } ?? ""
        switch record.event {
        case .attached:
            var line = "watching \(record.runID)"
            if let status = record.status { line += " (\(status.rawValue))" }
            line += ": \(record.completedTasks ?? 0)/\(record.totalTasks ?? 0) tasks done"
            if let active = record.activeTasks, !active.isEmpty {
                line += "\nrunning: " + active.joined(separator: ", ")
            }
            return line
        case .taskStarted:
            return "started    \(name)"
        case .taskSucceeded:
            return "succeeded  \(name)\(duration)"
        case .taskCancelled:
            return "cancelled  \(name)\(duration)"
        case .taskBlocked:
            return "blocked    \(name)  by \((record.blockedBy ?? []).joined(separator: ", "))"
        case .taskFailed:
            var lines = ["FAILED     \(name)\(duration)"]
            if let reason = record.reason { lines.append("  reason: \(reason)") }
            if let log = record.log { lines.append("  log: \(log)") }
            if let errors = record.errors {
                lines.append("  errors:")
                lines += errors.map { "    \($0)" }
            }
            return lines.joined(separator: "\n")
        case .finished:
            var line = "finished   \(record.status?.rawValue ?? "unknown")"
            if let failed = record.failedTasks {
                line += "  failed tasks: \(failed.joined(separator: ", "))"
            }
            if let reason = record.reason { line += "  (\(reason))" }
            return line
        }
    }
}
