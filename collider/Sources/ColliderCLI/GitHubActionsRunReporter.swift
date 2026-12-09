import ColliderCore
import ColliderPersistence
import ColliderWorkspaceCommands
import Foundation
import SystemPackage

actor GitHubActionsRunReporter {
    private let console: CommandConsole
    private let registry: RunRegistry
    private let run: RunHandle
    private let workspaceRoot: FilePath

    init(
        console: CommandConsole,
        registry: RunRegistry,
        run: RunHandle,
        workspaceRoot: FilePath
    ) {
        self.console = console
        self.registry = registry
        self.run = run
        self.workspaceRoot = workspaceRoot
    }

    func consume(_ observation: RunObservation) async {
        guard console.progressPresentation == .githubActions,
            case .event(let event) = observation,
            case .task(let taskEvent) = event.payload
        else { return }

        let task: TaskID
        let failure: ExecutionFailure?
        switch taskEvent {
        case .succeeded(let succeeded), .cancelled(let succeeded):
            task = succeeded
            failure = nil
        case .failed(let failed, let executionFailure):
            task = failed
            failure = executionFailure
        case .started, .skipped, .blocked:
            return
        }

        // Only a failed task's log goes into the job log: a successful one
        // is in the diagnostics artifact, and printing every one made the
        // job log thousands of lines of passing output.
        guard let failure else { return }
        let path = await registry.stageLogPath(for: task, in: run).string
        try? console.githubTaskLog(task: task, path: path)
        let logPath = failure.logPath ?? path
        try? console.githubFailure(
            task: task,
            reason: failure.reason,
            logPath: logPath,
            diagnostic: diagnostic(inStageLogAt: logPath))
        // Each failing test, as the task fails rather than when the run
        // ends: an annotation is readable while the job still runs, and
        // a sweep keeps going for many minutes after its first failure.
        for issue in TestIssue.parse(stageLogAt: logPath).prefix(Self.issuesPerTask) {
            try? console.githubTestIssue(
                task: task, test: issue.test, location: issue.location,
                message: issue.message)
        }
    }

    /// GitHub keeps ten error annotations per step, so one task's failures
    /// must not crowd out the next task's.
    static let issuesPerTask = 3

    /// Locate the source line a failing stage log blames, if it names one that
    /// resolves inside the checkout.
    private func diagnostic(inStageLogAt path: String) -> ResolvedSourceDiagnostic? {
        guard
            let data = try? Data(
                contentsOf: URL(fileURLWithPath: path),
                options: .mappedIfSafe)
        else { return nil }
        return SourceDiagnosticLocator.firstDiagnostic(
            in: String(decoding: data, as: UTF8.self),
            repositoryRoot: workspaceRoot.string)
    }
}
