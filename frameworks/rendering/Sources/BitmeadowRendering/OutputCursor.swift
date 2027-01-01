/// Authorized pointer image at one output's pixel position. Capture,
/// composition and plane upload use the same premultiplied BGRA source.
package struct OutputCursor: Equatable, Sendable {
    package let pixels: [UInt8]
    package let width: Int32
    package let height: Int32
    package let x: Int32
    package let y: Int32
    package let generation: UInt64

    package init(
        pixels: [UInt8], width: Int32, height: Int32, x: Int32, y: Int32, generation: UInt64
    ) {
        self.pixels = pixels
        self.width = width
        self.height = height
        self.x = x
        self.y = y
        self.generation = generation
    }
}
