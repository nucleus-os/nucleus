public import Foundation
import NucleusReactRuntimeCxx

/// Where a `ReactView` loads its application's JavaScript from.
///
/// A shipped application runs Hermes bytecode: the `.hbc` file
/// `nucleus-react bundle` writes, or the resource the SDK's bundling plugin
/// adds to a target. During development the view loads from a Metro server
/// that `nucleus-react start` runs, and stays connected to it for Fast
/// Refresh, LogBox, and reload.
public struct ReactBundle: Sendable, Equatable {
    enum Source: Sendable, Equatable {
        case bytecode(URL)
        case developmentServer(ReactDevelopmentServer)
    }

    let source: Source

    private init(_ source: Source) {
        self.source = source
    }

    /// Hermes bytecode in the file at `url`.
    public static func bytecode(at url: URL) -> ReactBundle {
        ReactBundle(.bytecode(url))
    }

    /// The Hermes bytecode resource `name` in `bundle`, as the SDK's bundling
    /// plugin adds it to a target: `name` with or without its `.hbc`
    /// extension. `nil` when `bundle` has no such resource.
    public static func resource(_ name: String, in bundle: Bundle = .main) -> ReactBundle? {
        let base = name.hasSuffix(".hbc") ? String(name.dropLast(4)) : name
        return bundle.url(forResource: base, withExtension: "hbc").map(bytecode(at:))
    }

    /// The development bundle of the application whose entry point is
    /// `entryPoint` (its file name without extension), served by the Metro
    /// server at `server`.
    public static func developmentServer(
        _ server: URL = URL(string: "http://localhost:8081")!,
        entryPoint: String = "index"
    ) -> ReactBundle {
        ReactBundle(
            .developmentServer(ReactDevelopmentServer(origin: server, entryPoint: entryPoint)))
    }

    /// Whether this bundle comes from a development server.
    public var isDevelopment: Bool {
        if case .developmentServer = source { return true }
        return false
    }
}
