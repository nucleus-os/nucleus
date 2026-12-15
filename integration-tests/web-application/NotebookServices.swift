// Keep the experiment scoped to the application. No path, URL or provider
// handle crosses this boundary. The selected adapter owns those decisions.
@MainActor
protocol NotebookServices {
    func restore() async throws -> String?
    func save(_ snapshot: String) async throws
    func fetchObservation() async throws -> String
}

enum NotebookError: Error, Equatable {
    case invalidData, unavailable, quota, conflict
}
