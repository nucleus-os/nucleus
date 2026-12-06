import ColliderCore
import Foundation
import SystemPackage
import Testing

@testable import ColliderPersistence

#if os(macOS)
/// Xcode's `/usr/bin/swift` is a shim whose bytes never change, so a host
/// build keyed on it would survive a toolchain update. Its identity follows the
/// selected developer directory's own tool and Xcode build instead, and keeps
/// the shim's path so machines with Xcode elsewhere agree.
@Test func xcodeShimToolIsIdentifiedByTheSelectedToolchain() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "collider-xcode-shim-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let developer = directory.appendingPathComponent("Xcode.app/Contents/Developer")
    let tools = developer.appendingPathComponent(
        "Toolchains/XcodeDefault.xctoolchain/usr/bin")
    try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
    let swift = tools.appendingPathComponent("swift")
    try Data("#!/bin/sh\n".utf8).write(to: swift)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: swift.path)
    let version = developer.deletingLastPathComponent().appendingPathComponent(
        "version.plist")
    try Data("build A".utf8).write(to: version)

    func identity() throws -> ToolIdentitySnapshot {
        try PlanningInputProvider(
            digestIndex: FilePath(directory.appendingPathComponent("index").path)
        ).semanticToolIdentity(
            .path("/usr/bin/swift"), environment: ["DEVELOPER_DIR": developer.path])
    }

    let first = try identity()
    #expect(first.path == FilePath("/usr/bin/swift"))
    #expect(try identity().digest == first.digest)

    try Data("build B".utf8).write(to: version)
    let updatedXcode = try identity()
    #expect(updatedXcode.digest != first.digest)

    try Data("#!/bin/sh\n# another compiler\n".utf8).write(to: swift)
    #expect(try identity().digest != updatedXcode.digest)
}
#endif
