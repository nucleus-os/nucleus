import ColliderCore
import ColliderRuntime
import Foundation
import SystemPackage
import Testing

/// A fetched Swift build product: the products link into SwiftPM's bin
/// directory, and an executable that lies beneath it.
private struct BuildProductFixture {
    let directory: FilePath
    let root: FilePath
    let placement: IdentityPathMap
    let link: TaskProductManifest.Entry
    let tool: TaskProductManifest.Entry

    init() throws {
        directory = FilePath(
            FileManager.default.temporaryDirectory.appendingPathComponent(
                "collider-product-placement-\(UUID().uuidString)"
            ).path)
        root = directory.appending("cache")
        try FileManager.default.createDirectory(
            atPath: root.string, withIntermediateDirectories: true)
        placement = IdentityPathMap(roots: [IdentityPathRoot(name: "cache", path: root)])
        link = TaskProductManifest.Entry(
            root: "cache",
            relativePath: "scratch/.collider/products",
            validation: .nonEmptyDirectory,
            archivePath: "products")
        tool = TaskProductManifest.Entry(
            root: "cache",
            relativePath: "scratch/.collider/products/Tool",
            validation: .executableFile,
            archivePath: "Tool")
    }

    /// The extracted layers: the link exactly as the producer archived it, and
    /// the executable.
    func staged(linkTarget: String) throws -> [(
        entry: TaskProductManifest.Entry, staged: FilePath
    )] {
        let staging = directory.appending("staging")
        try FileManager.default.createDirectory(
            atPath: staging.string, withIntermediateDirectories: true)
        let stagedLink = staging.appending("products")
        try FileManager.default.createSymbolicLink(
            atPath: stagedLink.string, withDestinationPath: linkTarget)
        let stagedTool = staging.appending("Tool")
        try Data("tool".utf8).write(to: URL(fileURLWithPath: stagedTool.string))
        return [(tool, stagedTool), (link, stagedLink)]
    }

    var binTool: FilePath { root.appending("scratch/release/Tool") }
    var linkedTool: FilePath { root.appending("scratch/.collider/products/Tool") }

    func remove() { try? FileManager.default.removeItem(atPath: directory.string) }
}

/// On a machine that never built the context, the bin directory does not
/// exist: importing must create it, so the executable lands where a local
/// build of that context puts it.
@Test func aBuildProductImportsIntoAScratchThatNeverBuilt() throws {
    let fixture = try BuildProductFixture()
    defer { fixture.remove() }

    try RegistryTaskProductStore.place(
        fixture.staged(linkTarget: "../release"), placement: fixture.placement)

    #expect(
        try FileManager.default.destinationOfSymbolicLink(
            atPath: fixture.root.appending("scratch/.collider/products").string)
            == "../release")
    #expect(FileManager.default.contents(atPath: fixture.binTool.string) == Data("tool".utf8))
    #expect(FileManager.default.contents(atPath: fixture.linkedTool.string) == Data("tool".utf8))
}

/// Products published before links were relative name the producer's
/// absolute bin directory, which is this machine's own when both place the
/// store at the same path, as hosted runners do.
@Test func anAbsoluteLinkInsideThePlacementRootImports() throws {
    let fixture = try BuildProductFixture()
    defer { fixture.remove() }

    try RegistryTaskProductStore.place(
        fixture.staged(linkTarget: fixture.root.appending("scratch/release").string),
        placement: fixture.placement)

    #expect(FileManager.default.contents(atPath: fixture.binTool.string) == Data("tool".utf8))
}

/// A link naming a directory outside its placement root names the producer's
/// host, so the entries beneath it have nowhere to land here.
@Test func anAbsoluteLinkOutsideThePlacementRootRefusesTheProduct() throws {
    let fixture = try BuildProductFixture()
    defer { fixture.remove() }

    #expect(throws: (any Error).self) {
        try RegistryTaskProductStore.place(
            fixture.staged(linkTarget: "/home/runner/elsewhere/release"),
            placement: fixture.placement)
    }
    #expect(!FileManager.default.fileExists(atPath: fixture.linkedTool.string))
}

/// Builds sharing a context share one products link: importing one build's
/// product keeps what another build already put in the bin directory.
@Test func importingIntoABuiltContextKeepsItsOtherProducts() throws {
    let fixture = try BuildProductFixture()
    defer { fixture.remove() }
    let release = fixture.root.appending("scratch/release")
    try FileManager.default.createDirectory(
        atPath: release.string, withIntermediateDirectories: true)
    try Data("other".utf8).write(
        to: URL(fileURLWithPath: release.appending("Other").string))
    try FileManager.default.createDirectory(
        atPath: fixture.root.appending("scratch/.collider").string,
        withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
        atPath: fixture.root.appending("scratch/.collider/products").string,
        withDestinationPath: release.string)

    try RegistryTaskProductStore.place(
        fixture.staged(linkTarget: "../release"), placement: fixture.placement)

    #expect(
        FileManager.default.contents(
            atPath: fixture.root.appending("scratch/.collider/products/Other").string)
            == Data("other".utf8))
    #expect(FileManager.default.contents(atPath: fixture.linkedTool.string) == Data("tool".utf8))
}
