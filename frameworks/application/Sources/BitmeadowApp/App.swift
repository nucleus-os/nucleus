// The `App` half of the entry vocabulary. A `struct` conforming to `App`, marked `@main`,
// is the app's entry point; its `body` is a `Scene`. This is the SwiftUI shape an iOS/
// macOS developer already knows, sitting on top of the imperative `Application` / `Window`
// / `View` surface, which stays as the layer it builds on.
//
// `Application.withContexts` installs the host's UI and visual contexts while the scene tree
// materializes. It is package-scoped runtime assembly, not part of the app-authoring contract.

import BitmeadowUI

/// The entry point for a Bitmeadow app. Conform a `struct`, describe your windows in `body`,
/// and mark it `@main`:
///
///     @main
///     struct MyApp: App {
///         var body: some Scene {
///             WindowGroup { RootView() }
///         }
///     }
///
/// `@main` calls `main()`, which the `Bitmeadow` umbrella provides: it resolves the
/// platform host, builds `body` into that host's rendering context, and hands off to
/// the host's run loop. `BitmeadowApp` never spins a loop of its own and names no
/// platform host — see `PlatformAppHost`.
@MainActor
public protocol App {
    associatedtype Body: Scene
    init()
    @SceneBuilder var body: Body { get }
}
