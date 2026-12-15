import JavaScriptEventLoop
import JavaScriptKit

// Collider selects this adapter in place of the native fixture assembly.
// Only this file in the client compilation knows the browser bindings.
struct NotebookProvider: NotebookServices {
    func restore() async throws -> String? { try await perform("read") }
    func save(_ snapshot: String) async throws { _ = try await perform("write", snapshot) }

    func fetchObservation() async throws -> String {
        guard let text = try await perform("import") else { throw NotebookError.invalidData }
        return text
    }

    private func perform(_ action: String, _ text: String = "") async throws -> String? {
        try Task.checkCancellation()
        guard let document = JSObject.global.nucleusDocument.object,
            let operation = document.notebook!(action, text).object,
            let promise = operation.result.object
        else { throw NotebookError.unavailable }
        let request = Request(operation)
        let response = try await withTaskCancellationHandler {
            try await JSPromise(unsafelyWrapping: promise).value()
        } onCancel: {
            Task { @MainActor in request.cancel() }
        }
        try Task.checkCancellation()
        switch response.object?.status.string {
        case "ok":
            if action == "write" { return nil }
            guard let value = response.object?.value.string else { throw NotebookError.invalidData }
            return value
        case "missing" where action == "read": return nil
        case "quota": throw NotebookError.quota
        case "conflict": throw NotebookError.conflict
        case "cancelled": throw CancellationError()
        default: throw NotebookError.unavailable
        }
    }

    @MainActor
    private final class Request {
        let operation: JSObject
        init(_ operation: JSObject) { self.operation = operation }
        func cancel() { _ = operation.cancel!() }
    }
}
