import Foundation
import Testing

@testable import ColliderCore

@Test func failureExcerptTakesEachDiagnosticWithTheLinesThatExplainIt() {
    let lines = [
        "[1/3] compiling a.cpp",
        "a.cpp:1:1: error: first",
        "  1 | x",
        "    | ^",
        "[2/3] compiling b.cpp",
        "[3/3] compiling c.cpp",
        "c.cpp:9:2: error: second",
        "ninja: build stopped",
    ]
    #expect(
        FailureLogExcerpt.excerpt(from: lines, maximumLines: 24, contextLines: 2) == [
            "a.cpp:1:1: error: first", "  1 | x", "    | ^",
            "...",
            "c.cpp:9:2: error: second", "ninja: build stopped",
        ])
    // The bound counts every line it returns, separators included.
    #expect(
        FailureLogExcerpt.excerpt(from: lines, maximumLines: 3, contextLines: 2).count == 3)
    // A log with no diagnostic yields nothing rather than its tail.
    #expect(
        FailureLogExcerpt.excerpt(
            from: ["[1/1] linking", "done"], maximumLines: 24, contextLines: 2
        ).isEmpty)
}

@Test func failureExcerptReadsOnlyTheEndOfALog() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-failure-excerpt-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let log = directory.appendingPathComponent("task.log")
    let early = "early.cpp:1:1: error: outside the window\n"
    let padding = String(repeating: "progress line\n", count: 200)
    let late = "late.cpp:2:3: \u{1B}[1;31merror:\u{1B}[0m inside the window\r\n"
    try Data((early + padding + late).utf8).write(to: log)

    let excerpt = FailureLogExcerpt.lines(inLogAt: log.path, windowBytes: 512)
    #expect(excerpt == ["late.cpp:2:3: error: inside the window"])
    #expect(
        FailureLogExcerpt.lines(inLogAt: directory.appendingPathComponent("absent").path).isEmpty)
}
