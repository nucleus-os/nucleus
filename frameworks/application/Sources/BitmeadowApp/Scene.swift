// The `Scene` half of the SwiftUI-shaped entry vocabulary. A `Scene` is a declarative
// description of one or more windows; an `App`'s `body` is a `Scene`. Scenes compose:
// a custom `Scene`'s `body` is another `Scene`, walked until a *primitive* scene
// (`WindowGroup`, `_SceneList`, `EmptyScene`) records its declarations for the
// platform host. As in SwiftUI, primitives set `Body = Never` and don't implement
// `body` (a `where Body == Never` default traps), and are recognized structurally
// (`_PrimitiveScene`) rather than by having their `body` evaluated.

import BitmeadowUI

/// A part of an app's window content. Conform a `struct` and describe your windows in
/// `body`; compose scenes by returning them from another scene's `body`.
@MainActor
public protocol Scene {
    associatedtype Body: Scene
    @SceneBuilder var body: Body { get }
}

extension Scene where Body == Never {
    /// Primitive scenes (`Body == Never`) never have `body` evaluated — the walk
    /// recognizes them via `_PrimitiveScene` first. This default satisfies the
    /// requirement without each primitive re-declaring the trap, and (being a
    /// protocol-extension default, not a conforming-type witness) is not subject to the
    /// `@SceneBuilder` transform.
    public var body: Never { fatalError("a primitive Scene has no body") }
}

/// Collect reusable declarations before any native session needs a root.
@MainActor
protocol _PrimitiveScene {
    func collectGroups(into groups: inout [SceneGroup])
}

extension Scene {
    func collectDeclarations(into groups: inout [SceneGroup]) {
        if let primitive = self as? any _PrimitiveScene {
            primitive.collectGroups(into: &groups)
        } else {
            body.collectDeclarations(into: &groups)
        }
    }
}

/// `Never` terminates the `Body` chain for primitive scenes. Its `body` comes from the
/// `where Body == Never` default and is never evaluated.
extension Never: Scene {
    public typealias Body = Never
}

/// An empty scene — the result of an empty `@SceneBuilder` block. Materializes nothing.
public struct EmptyScene: Scene, _PrimitiveScene {
    public typealias Body = Never
    public init() {}
    func collectGroups(into groups: inout [SceneGroup]) {}
}

/// An ordered group of scenes — the result of a multi-statement `@SceneBuilder` block.
/// Materializes each child in order. The `_`-prefix marks it builder-internal: apps write
/// several scenes in a body and never name this type.
public struct _SceneList: Scene, _PrimitiveScene {
    public typealias Body = Never
    let scenes: [any Scene]
    init(_ scenes: [any Scene]) { self.scenes = scenes }
    func collectGroups(into groups: inout [SceneGroup]) {
        for scene in scenes {
            scene.collectDeclarations(into: &groups)
        }
    }
}

/// Result builder for scene bodies (`@SceneBuilder var body`). Normalizes each scene to an
/// existential and collects a block into a `_SceneList`, with the usual optional / either /
/// array forms so `if`, `if/else`, and `for` work in a body. `@MainActor` because the
/// scenes it constructs are main-actor-isolated (`Scene` is `@MainActor`).
@resultBuilder
@MainActor
public enum SceneBuilder {
    public static func buildExpression<S: Scene>(_ scene: S) -> any Scene { scene }
    public static func buildBlock(_ scenes: any Scene...) -> _SceneList { _SceneList(scenes) }
    public static func buildOptional(_ scenes: _SceneList?) -> _SceneList {
        scenes ?? _SceneList([])
    }
    public static func buildEither(first scenes: _SceneList) -> _SceneList { scenes }
    public static func buildEither(second scenes: _SceneList) -> _SceneList { scenes }
    public static func buildArray(_ lists: [_SceneList]) -> _SceneList {
        _SceneList(lists.flatMap { $0.scenes })
    }
}
