import ColliderCore
import ColliderRuntime
import Foundation
import SystemPackage
import Testing

@testable import ColliderSwiftPM

/// A scratch built against one native build must not survive into a build
/// against another: SwiftPM would relink nothing and run objects compiled
/// against the old headers. Its resolved dependencies survive, because a
/// container build cannot fetch them again.
@Test func aScratchDiscardsBuildOutputWhenItsLinkedLibrariesChange() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-linked-libraries-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let libraries = root.appendingPathComponent("lib")
    let scratch = root.appendingPathComponent("scratch")
    for directory in [
        libraries, scratch.appendingPathComponent("out"),
        scratch.appendingPathComponent("checkouts/dependency"),
    ] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    try Data("one".utf8).write(to: libraries.appendingPathComponent("libskia.a"))
    let files = ColliderRuntime().actionFileSystem()
    func reconcile() throws -> Bool {
        try LinkedLibraryScratch.discardOutputBuiltAgainstOtherLibraries(
            scratch: FilePath(scratch.path), libraries: [FilePath(libraries.path)], files: files)
    }
    func exists(_ relative: String) -> Bool {
        FileManager.default.fileExists(atPath: scratch.appendingPathComponent(relative).path)
    }

    #expect(try reconcile())
    #expect(!exists("out") && exists("checkouts/dependency"))

    try FileManager.default.createDirectory(
        at: scratch.appendingPathComponent("out"), withIntermediateDirectories: true)
    #expect(try !reconcile())
    #expect(exists("out"))

    try Data("two".utf8).write(to: libraries.appendingPathComponent("libskia.a"))
    #expect(try reconcile())
    #expect(!exists("out") && exists("checkouts/dependency"))
}
