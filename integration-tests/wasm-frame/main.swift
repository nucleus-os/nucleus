import NucleusGraphics
import NucleusRenderModel

let pixels = RawPixelBuffer(
    width: 1, height: 2, rowStride: 8, order: .bgra,
    pixels: [50, 100, 200, 255, 0, 0, 0, 0, 20, 40, 60, 0])
precondition(pixels.normalizedRGBA() == [200, 100, 50, 255, 0, 0, 0, 0])
let layout = PixelStorageLayout(
    width: 1, height: 2, stride: 8, order: .bgra, offset: 4, alignment: 4, capacity: 16)
precondition(layout?.bytes == 4..<16)
for (width, height, stride, offset, alignment, capacity) in [
    (1, 2, 8, 4, 4, 15), (1, 2, 8, 2, 4, 16), (1, 2, 7, 4, 4, 16),
    (1, 2, 8, 4, 0, 16), (2, 2, 4, 0, 4, 16), (1, 1, 4, -4, 4, 16),
    (Int.max, 1, Int.max, 0, 1, Int.max), (1, Int.max, 4, 0, 4, Int.max),
    (1, 1, 4, Int.max, 1, Int.max),
] {
    precondition(
        PixelStorageLayout(
            width: width, height: height, stride: stride, order: .bgra, offset: offset,
            alignment: alignment, capacity: capacity) == nil)
}
print("validated BGRA storage and lease range")
