import Foundation

@main
struct NotebookCheck {
    @MainActor
    static func main() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let server = URL(string: CommandLine.arguments[2])!
        let provider = NotebookProvider(
            directory: directory, survey: server.appendingPathComponent("survey.txt"))
        guard try await provider.restore() == nil else { throw NotebookError.invalidData }
        let data = "شاطئ البحر\nTide 🌕\ne\u{301}"
        try await provider.save(data)
        let reopened = NotebookProvider(directory: directory)
        guard try await reopened.restore() == data else { throw NotebookError.invalidData }
        try await reopened.save("Second")
        guard try await provider.restore() == "Second" else { throw NotebookError.invalidData }
        guard try await provider.fetchObservation() == CommandLine.arguments[3] else {
            throw NotebookError.invalidData
        }
        for path in ["missing", "redirect", "oversized"] {
            let client = NotebookProvider(
                directory: directory, survey: server.appendingPathComponent(path))
            do {
                _ = try await client.fetchObservation()
                fatalError("Accepted \(path)")
            } catch NotebookError.unavailable where path != "oversized" {
            } catch NotebookError.invalidData where path == "oversized" {}
        }
        try Data([0xff]).write(to: directory.appendingPathComponent("observations.txt"))
        do {
            _ = try await provider.restore()
            fatalError("Accepted malformed UTF-8")
        } catch NotebookError.invalidData {}
        print("Native notebook storage, UTF-8 and survey checks passed")
    }
}
