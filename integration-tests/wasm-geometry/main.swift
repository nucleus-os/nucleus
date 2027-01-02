import BitmeadowGeometry

let bounds = Rect(origin: Point(x: -12, y: -4), size: Size(width: 20, height: 9))
precondition(bounds.contains(bounds.origin))
precondition(!bounds.contains(Point(x: 8, y: -1)))
precondition(!bounds.contains(Point(x: -1, y: 5)))
precondition(!bounds.contains(Point(x: .nan, y: 0)))
precondition(bounds.union(Rect(width: .infinity, height: 1)) == bounds)
precondition(bounds.insetBy(20) == Rect(x: -2, y: 0.5))
let extent = bounds.union(Rect(x: 4, y: 3, width: 9, height: 8))
precondition(extent == Rect(x: -12, y: -4, width: 25, height: 15))
print(extent.x, extent.y, extent.width, extent.height)

let wide = Size(width: Double(UInt32.max), height: 2)
precondition(wide.isFinite)
precondition(UInt32(exactly: wide.width) == .max)
precondition(UInt32(exactly: wide.width + 1) == nil)
precondition(UInt32(exactly: wide.width * wide.height) == nil)
let area = Int(exactly: wide.width * wide.height)
#if arch(wasm32)
precondition(area == nil)
#else
precondition(area == 8_589_934_590)
#endif
print(UInt64(wide.width * wide.height))

let rotation = Transform.rotation(radians: .pi / 2)
let transform = Transform.scale(x: 2, y: 3)
    .concatenating(rotation)
    .concatenating(.translation(x: -7, y: 11))
let affine = transform.affineProjection
precondition(transform.isFinite)
precondition(abs(affine.a) < 1e-12 && abs(affine.d) < 1e-12)
precondition(abs(affine.b - 2) < 1e-12 && abs(affine.c + 3) < 1e-12)
precondition(affine.tx == -7 && affine.ty == 11)
precondition(!Transform.rotation(radians: .infinity).isFinite)
print(Int(affine.b.rounded()), Int(affine.c.rounded()), affine.tx, affine.ty)
