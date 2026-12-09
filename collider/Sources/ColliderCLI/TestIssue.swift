import Foundation

/// A failing test's issue as Swift Testing prints it in a stage log:
/// `✘ Test name() recorded an issue at File.swift:12:5: message`.
struct TestIssue: Equatable {
    let test: String
    let location: String
    let message: String

    static func parse(stageLogAt path: String) -> [TestIssue] {
        guard
            let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
        else { return [] }
        return parse(String(decoding: data, as: UTF8.self))
    }

    static func parse(_ log: String) -> [TestIssue] {
        let expression = #/✘ Test (.+?) recorded an issue at ([^\s:]+:\d+:\d+): (.*)/#
        var seen: Set<String> = []
        return log.split(separator: "\n").compactMap { line in
            guard let match = line.firstMatch(of: expression) else { return nil }
            let issue = TestIssue(
                test: String(match.1), location: String(match.2), message: String(match.3))
            return seen.insert(issue.test + issue.location).inserted ? issue : nil
        }
    }
}
