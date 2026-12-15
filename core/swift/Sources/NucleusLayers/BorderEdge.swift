package import NucleusComposition
internal import NucleusGraphics

/// One edge of a layer's border. Corresponds to the per-edge subset of CSS
/// `border-{top|right|bottom|left}`. Width is in points; color carries its
/// own alpha. A zero-width edge contributes nothing to the rendered stroke.
package typealias BorderEdge = NucleusComposition.BorderEdge

extension NucleusComposition.BorderEdge {
    package static let none = BorderEdge(width: 0, color: Color(0, 0, 0, 0))
}
