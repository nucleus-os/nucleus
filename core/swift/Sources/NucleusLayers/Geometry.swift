public import NucleusGeometry

// Geometry values are shared unchanged between layer authoring and UI.

/// A position in layer coordinates.
public typealias GeometryPoint = NucleusGeometry.Point
/// A two-dimensional layer extent.
public typealias GeometrySize = NucleusGeometry.Size
/// An axis-aligned rectangle in layer coordinates.
public typealias GeometryRect = NucleusGeometry.Rect

public typealias Rect = GeometryRect
public typealias Size = GeometrySize
