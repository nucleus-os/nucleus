import ColliderCore
import Foundation
import SystemPackage

/// Builds the DocC site of the SDK's supported surface from a local snapshot.
///
/// The products are facades whose symbol graphs repeat other modules' symbols
/// without their doc comments, so the site documents each module the products
/// reach through `@_exported` imports, under its own name. The SDK builds
/// cleanly only as a dependency, which is how games see it, so the symbol
/// graphs come from a host package that depends on every product, with the
/// compiler emitting public symbol graphs for every module it builds.
///
/// Only the publisher knows the version a site belongs to, so the site's base
/// path carries a placeholder the publisher replaces. DocC writes the base
/// path only into its HTML pages; the action fails if that ever changes, so
/// substituting in HTML pages stays complete.
package struct BuildMacOSSDKDocsAction: ColliderAction, ColliderActionIdentity {
    package static let kind: ActionKind = "core.build-macos-sdk-docs"
    private static let swift = CommandSpec.Executable.path("/usr/bin/swift")
    private static let xcrun = CommandSpec.Executable.path("/usr/bin/xcrun")
    private static let tar = CommandSpec.Executable.path("/usr/bin/tar")
    private static let sdkURL = "https://github.com/nucleus-os/nucleus-sdk"
    /// The site's base path. The repository name is the Pages path; the
    /// version segment is filled in by the publisher.
    package static let versionPlaceholder = "NUCLEUS-SDK-VERSION"
    static let hostingBasePath = "nucleus-sdk/\(versionPlaceholder)"
    private static let environment = ["PATH": "/usr/bin:/bin"]

    let snapshot: FilePath
    let sources: [SDKPackageTree.Source]
    let productTargets: [String]
    let dependencies: [String: [String]]
    let workspace: FilePath

    package init(
        snapshot: FilePath, sources: [SDKPackageTree.Source],
        productTargets: [String], dependencies: [String: [String]], workspace: FilePath
    ) {
        self.snapshot = snapshot
        self.sources = sources
        self.productTargets = productTargets
        self.dependencies = dependencies
        self.workspace = workspace
    }

    package var identity: Self { self }

    package var site: FilePath { workspace.appending("site") }

    /// The site as one archive. DocC names operator pages with characters
    /// such as `:` that artifact transports reject, so the site travels packed.
    package var archive: FilePath { workspace.appending("site.tar.gz") }

    package func encode(into encoder: inout IdentityEncoder) {
        encoder.append(path: snapshot)
        encoder.appendSequence(sources) { encoder, source in
            encoder.append(source.name)
            encoder.append(path: source.path)
        }
        encoder.appendSequence(productTargets) { $0.append($1) }
        encoder.appendSequence(dependencies.keys.sorted()) { encoder, name in
            encoder.append(name)
            encoder.appendSequence(dependencies[name] ?? []) { $0.append($1) }
        }
        encoder.append(path: workspace)
        encoder.append(Self.sdkURL)
        encoder.append(Self.hostingBasePath)
        for (name, value) in Self.environment.sorted(by: { $0.key < $1.key }) {
            encoder.append(name)
            encoder.append(value)
        }
    }

    package var requirements: ActionRequirements {
        ActionRequirements(
            tools: [
                ActionToolRequirement("swift", executable: Self.swift, role: .semantic),
                ActionToolRequirement("xcrun", executable: Self.xcrun, role: .semantic),
                ActionToolRequirement("tar", executable: Self.tar, role: .semantic),
            ],
            effects: [ActionEffect(.read, scope: .input(snapshot))]
                + sources.map { ActionEffect(.read, scope: .input($0.path)) } + [
                    ActionEffect(.readWrite, scope: .output(workspace))
                ],
            executionPlatform: .macOSARM64Native)
    }

    package func execute(in context: ActionContext) async throws {
        if try context.files.metadataWithoutFollowingSymlinks(for: workspace) != nil {
            try context.files.remove(workspace)
        }
        let host = workspace.appending("host")
        let graphs = workspace.appending("symbol-graphs")
        let archives = workspace.appending("archives")
        for directory in [host.appending("Sources/DocsHost"), graphs, archives] {
            try context.files.createDirectory(directory)
        }
        try context.files.write(Array(hostManifest.utf8), to: host.appending("Package.swift"))
        try context.files.write([], to: host.appending("Sources/DocsHost/DocsHost.swift"))

        // Like the consumer test, the host resolves the snapshot as a fresh
        // machine resolves the published package.
        let state = workspace.appending("swiftpm-state")
        let isolation = [
            "--security-path", state.appending("security").string,
            "--cache-path", state.appending("cache").string,
        ]
        let mirror = URL(fileURLWithPath: snapshot.appending("nucleus-sdk.git").string)
        try await run(
            Self.swift,
            [
                "package", "config", "set-mirror", "--original", Self.sdkURL, "--mirror",
                mirror.absoluteString,
            ], in: host, context: context)
        try await run(
            Self.swift,
            ["build", "--disable-dependency-cache"] + isolation + [
                "-Xswiftc", "-emit-symbol-graph", "-Xswiftc", "-emit-symbol-graph-dir",
                "-Xswiftc", graphs.string,
            ], in: host, context: context)

        let modules = try documentedModules(files: context.files)
        let graphFiles = try context.files.listDirectory(graphs).map(\.relativePath)
        var coverage: [String: Coverage] = [:]
        for module in try conversionOrder(of: modules) {
            let moduleGraphs = workspace.appending("module-graphs/\(module)")
            try context.files.createDirectory(moduleGraphs)
            let owned = graphFiles.filter {
                $0 == "\(module).symbols.json" || $0.hasPrefix("\(module)@")
            }
            guard !owned.isEmpty else { throw Failure.missingSymbolGraph(module) }
            for name in owned {
                try context.files.copy(
                    from: graphs.appending(name), to: moduleGraphs.appending(name))
                coverage[module, default: Coverage()].add(
                    try Self.coverage(ofSymbolGraph: context.files.read(graphs.appending(name))))
            }
            var arguments = ["docc", "convert"]
            if let catalog = try catalog(of: module, files: context.files) {
                arguments.append(catalog.string)
            }
            arguments += [
                "--additional-symbol-graph-dir", moduleGraphs.string,
                "--fallback-display-name", module,
                "--fallback-bundle-identifier", "org.nucleus-os.\(module)",
                "--output-path", archives.appending("\(module).doccarchive").string,
                "--enable-experimental-external-link-support",
            ]
            for dependency in transitiveDependencies(of: module).filter(modules.contains) {
                arguments += [
                    "--dependency", archives.appending("\(dependency).doccarchive").string,
                ]
            }
            try await run(Self.xcrun, arguments, in: workspace, context: context)
        }

        let merged = workspace.appending("NucleusSDK.doccarchive")
        try await run(
            Self.xcrun,
            ["docc", "merge"]
                + modules.sorted().map { archives.appending("\($0).doccarchive").string } + [
                    "--output-path", merged.string,
                    "--synthesized-landing-page-name", "Nucleus SDK",
                    "--synthesized-landing-page-kind", "SDK",
                ], in: workspace, context: context)
        try await run(
            Self.xcrun,
            [
                "docc", "process-archive", "transform-for-static-hosting", merged.string,
                "--output-path", site.string, "--hosting-base-path", Self.hostingBasePath,
            ], in: workspace, context: context)
        try validateSite(modules: modules, files: context.files)
        try await context.logger.log(Self.coverageReport(coverage))
        try await run(
            Self.tar,
            [
                "--no-xattrs", "--no-mac-metadata", "--no-acls", "--uid", "0", "--gid", "0",
                "--options", "gzip:!timestamp", "-czf", archive.string, "-C", site.string, ".",
            ], in: workspace, context: context)
    }

    private var hostManifest: String {
        let products = SDKSourceClosure.productNames.map {
            "                .product(name: \"\($0)\", package: \"nucleus-sdk\"),"
        }.joined(separator: "\n")
        return """
            // swift-tools-version: 6.2
            import PackageDescription

            let package = Package(
                name: "DocsHost",
                platforms: [.macOS("27.0")],
                dependencies: [.package(url: "\(Self.sdkURL)", from: "0.1.0")],
                targets: [
                    .target(
                        name: "DocsHost",
                        dependencies: [
            \(products)
                        ],
                        swiftSettings: [.interoperabilityMode(.Cxx)])
                ])

            """
    }

    /// The modules the products reach through `@_exported` imports on macOS,
    /// excluding the products' own facade targets.
    ///
    /// A re-export counts only where the importing module depends on the
    /// imported one on macOS: an import of anything else cannot compile there,
    /// so it sits in a branch, such as `#if os(Linux)`, that macOS does not
    /// build.
    package func documentedModules(files: ActionFileSystem) throws -> Set<String> {
        let byName = Dictionary(uniqueKeysWithValues: sources.map { ($0.name, $0.path) })
        var reached: Set<String> = []
        var pending = productTargets
        while let module = pending.popLast() {
            guard let path = byName[module] else { continue }
            let macOSDependencies = Set(dependencies[module] ?? [])
            for entry in try files.listRecursively(path)
            where entry.metadata.type == .regular && entry.relativePath.hasSuffix(".swift") {
                let text = String(decoding: try files.read(entry.path), as: UTF8.self)
                for exported in Self.reexports(in: text)
                where byName[exported] != nil && macOSDependencies.contains(exported)
                    && reached.insert(exported).inserted
                {
                    pending.append(exported)
                }
            }
        }
        return reached.subtracting(productTargets)
    }

    package static func reexports(in source: String) -> [String] {
        source.split(separator: "\n").compactMap { line in
            var words = line.split(separator: " ").map(String.init)
            guard words.first == "@_exported" else { return nil }
            words.removeFirst()
            if words.first == "public" { words.removeFirst() }
            guard words.count >= 2, words[0] == "import" else { return nil }
            return words[1]
        }
    }

    package func transitiveDependencies(of module: String) -> [String] {
        var seen: Set<String> = []
        var pending = dependencies[module] ?? []
        while let next = pending.popLast() {
            if seen.insert(next).inserted { pending += dependencies[next] ?? [] }
        }
        return seen.sorted()
    }

    /// Dependencies before dependents, ties broken by name.
    package func conversionOrder(of modules: Set<String>) throws -> [String] {
        var order: [String] = []
        var placed: Set<String> = []
        var remaining = modules
        while !remaining.isEmpty {
            let ready = remaining.filter { module in
                transitiveDependencies(of: module).allSatisfy {
                    !modules.contains($0) || placed.contains($0)
                }
            }.sorted()
            guard let next = ready.first else {
                throw Failure.dependencyCycle(remaining.sorted())
            }
            order.append(next)
            placed.insert(next)
            remaining.remove(next)
        }
        return order
    }

    private func catalog(of module: String, files: ActionFileSystem) throws -> FilePath? {
        guard let path = sources.first(where: { $0.name == module })?.path else { return nil }
        return try files.listDirectory(path).first {
            $0.metadata.type == .directory && $0.relativePath.hasSuffix(".docc")
        }?.path
    }

    private func validateSite(modules: Set<String>, files: ActionFileSystem) throws {
        for module in modules {
            let page = site.appending("documentation/\(module.lowercased())/index.html")
            guard try files.metadata(for: page) != nil else {
                throw Failure.missingModulePage(module)
            }
        }
        let placeholder = Array(Self.versionPlaceholder.utf8)
        for entry in try files.listRecursively(site)
        where entry.metadata.type == .regular && !entry.relativePath.hasSuffix(".html") {
            let bytes = try files.read(entry.path)
            if bytes.count >= placeholder.count,
                bytes.indices.dropLast(placeholder.count - 1).contains(where: {
                    bytes[$0..<($0 + placeholder.count)].elementsEqual(placeholder)
                })
            {
                throw Failure.placeholderOutsideHTML(entry.relativePath)
            }
        }
    }

    /// Public symbols with and without a doc comment. Reported with every
    /// build so coverage can be watched as it grows; it never fails the build.
    package struct Coverage: Equatable, Sendable {
        package var documented = 0
        package var total = 0

        package init(documented: Int = 0, total: Int = 0) {
            self.documented = documented
            self.total = total
        }

        mutating func add(_ other: Coverage) {
            documented += other.documented
            total += other.total
        }
    }

    /// Counts a symbol graph's public declarations. Members the compiler
    /// synthesizes, such as protocol default implementations, have no source
    /// to document and are left out.
    package static func coverage(ofSymbolGraph bytes: [UInt8]) throws -> Coverage {
        guard
            let graph = try JSONSerialization.jsonObject(with: Data(bytes)) as? [String: Any],
            let symbols = graph["symbols"] as? [[String: Any]]
        else { return Coverage() }
        var coverage = Coverage()
        for symbol in symbols {
            guard ["public", "open"].contains(symbol["accessLevel"] as? String),
                let identifier = symbol["identifier"] as? [String: Any],
                let precise = identifier["precise"] as? String,
                !precise.contains("::SYNTHESIZED::")
            else { continue }
            coverage.total += 1
            if symbol["docComment"] != nil { coverage.documented += 1 }
        }
        return coverage
    }

    package static func coverageReport(_ coverage: [String: Coverage]) -> String {
        func line(_ name: String, _ value: Coverage) -> String {
            let percent = value.total == 0 ? 100 : value.documented * 100 / value.total
            return "\(name)  \(value.documented)/\(value.total)  \(percent)%"
        }
        var total = Coverage()
        var lines = ["documented public symbols:"]
        for (module, value) in coverage.sorted(by: { $0.key < $1.key }) {
            total.add(value)
            lines.append("  " + line(module, value))
        }
        lines.append("  " + line("all modules", total))
        return lines.joined(separator: "\n")
    }

    private func run(
        _ executable: CommandSpec.Executable, _ arguments: [String], in directory: FilePath,
        context: ActionContext
    ) async throws {
        let result = try await context.commands.execute(
            CommandSpec(
                executable: executable, arguments: arguments, workingDirectory: directory,
                environment: Self.environment, output: .logged))
        guard result.succeeded else {
            throw result.executionFailure(reason: "SDK documentation build failed")
        }
    }

    enum Failure: Error, CustomStringConvertible {
        case missingSymbolGraph(String)
        case missingModulePage(String)
        case dependencyCycle([String])
        case placeholderOutsideHTML(String)

        var description: String {
            switch self {
            case .missingSymbolGraph(let module):
                "the host build emitted no symbol graph for \(module)"
            case .missingModulePage(let module):
                "the documentation site has no page for \(module)"
            case .dependencyCycle(let modules):
                "documented modules depend on each other in a cycle: "
                    + modules.joined(separator: ", ")
            case .placeholderOutsideHTML(let path):
                "the version placeholder appears outside an HTML page, in \(path), "
                    + "so the publisher's substitution would be incomplete"
            }
        }
    }
}
