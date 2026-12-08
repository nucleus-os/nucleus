import ColliderCore
import Foundation
import SystemPackage
import Testing

@testable import ColliderWorkspaceCommands

private let root = FilePath("/workspace")
private let library = FilePath("/workspace/third-party/library")

/// Manifests in the shape `swift package dump-package` prints.
private var rootManifest: [String: Any] {
    [
        "name": "workspace",
        "packageKind": ["root": ["/workspace"]],
        "dependencies": [
            ["fileSystem": [["identity": "library", "path": library.string]]],
            [
                "sourceControl": [
                    [
                        "identity": "remote",
                        "location": ["remote": [["urlString": "https://example.com/remote.git"]]],
                    ]
                ]
            ],
        ],
        "products": [["name": "App", "targets": ["App"], "type": ["library": ["automatic"]]]],
        "targets": [
            [
                "name": "App", "type": "regular",
                "dependencies": [
                    ["byName": ["Core", NSNull()]],
                    ["byName": ["Library", NSNull()]],
                ],
                "settings": [
                    ["tool": "c", "kind": ["headerSearchPath": ["_0": "include"]]]
                ],
            ],
            ["name": "Core", "type": "regular", "path": "domains/core", "dependencies": []],
            [
                "name": "Networked", "type": "regular",
                "dependencies": [["product": ["Remote", "remote", NSNull(), NSNull()]]],
            ],
            [
                "name": "Generated", "type": "regular", "dependencies": [],
                "pluginUsages": [["plugin": ["Generator", "library"]]],
            ],
            ["name": "tool", "type": "executable", "dependencies": []],
            ["name": "AppTests", "type": "test", "dependencies": [["target": ["App", NSNull()]]]],
        ],
    ]
}

private var libraryManifest: [String: Any] {
    [
        "name": "library",
        "dependencies": [],
        "products": [
            ["name": "Library", "targets": ["Library"]],
            ["name": "Generator", "targets": ["Generator"]],
        ],
        "targets": [
            ["name": "Library", "type": "regular", "dependencies": []],
            ["name": "Generator", "type": "plugin", "dependencies": []],
        ],
    ]
}

private let directories: Set<FilePath> = [
    root.appending("Sources/App"), root.appending("Sources/Networked"),
    root.appending("Sources/Generated"), root.appending("Sources/tool"),
    root.appending("Tests/AppTests"), library.appending("Sources/Library"),
    library.appending("Plugins/Generator"),
]

private func graph(withPins: Bool = true) throws -> SwiftPackageSourceGraph {
    let document = try JSONSerialization.data(withJSONObject: [
        root.string: String(
            decoding: try JSONSerialization.data(withJSONObject: rootManifest), as: UTF8.self),
        library.string: String(
            decoding: try JSONSerialization.data(withJSONObject: libraryManifest), as: UTF8.self),
    ])
    return try SwiftPackageManifests(document: document).sourceGraph(
        root: root,
        directoryExists: { directories.contains($0) },
        fileExists: { withPins && $0 == root.appending("Package.resolved") })
}

private func target(_ name: String, in graph: SwiftPackageSourceGraph) throws
    -> SwiftPackageSourceGraph.Target
{
    try #require(graph.rootPackage?.targets.first { $0.name == name })
}

@Test func targetsResolveDeclaredAndConventionalSourceDirectories() throws {
    let graph = try graph()
    #expect(try target("Core", in: graph).path == root.appending("domains/core"))
    #expect(try target("App", in: graph).path == root.appending("Sources/App"))
    #expect(try target("AppTests", in: graph).path == root.appending("Tests/AppTests"))
    #expect(try target("AppTests", in: graph).isTest)
}

@Test func dependenciesSplitIntoTargetsLocalProductsAndPins() throws {
    let graph = try graph()
    let app = try target("App", in: graph)
    #expect(app.targetDependencies == ["Core"])
    #expect(app.productDependencies == ["Library"])
    #expect(!app.readsPinnedDependencies)
    #expect(try target("Networked", in: graph).readsPinnedDependencies)
    #expect(try target("Generated", in: graph).productDependencies == ["Generator"])
    #expect(try target("AppTests", in: graph).targetDependencies == ["App"])
}

@Test func headerSearchPathsResolveAgainstTheirTarget() throws {
    #expect(
        try target("App", in: try graph()).headerSearchPaths
            == [root.appending("Sources/App/include")])
}

@Test func anUndeclaredRootExecutableGetsItsOwnProduct() throws {
    let products = try #require(try graph().rootPackage?.products)
    #expect(products.map(\.name) == ["App", "tool"])
    #expect(
        products.first { $0.name == "tool" }?.manifestConfiguration
            == #"{"name":"tool","targets":["tool"],"type":{"executable":null}}"#)
}

@Test func theWorkspaceManifestOmitsWhereItWasFoundAndWhatItDependsOn() throws {
    let configuration = try #require(try graph().rootPackage?.manifestConfiguration)
    #expect(configuration == #"{"name":"workspace"}"#)
}

@Test func aProductOfALocalDependencyReadsThatPackagesSources() throws {
    let graph = try graph()
    let sources = Set(graph.sourcePaths(forProduct: "App"))
    #expect(sources.contains(library.appending("Sources/Library")))
    #expect(sources.contains(library.appending("Package.swift")))
    #expect(!sources.contains(root.appending("Package.resolved")))
}

@Test func remoteDependenciesWithoutPinsAreRefused() {
    #expect(throws: SwiftPackageGraphFailure.self) { try graph(withPins: false) }
}
