package import FramePlanning
package import RenderModel

/// Premultiplied colors, row by row, that are sampled as a GPU samples an
/// image: blended between the nearest pixels, with the outermost ones going on
/// past the edges.
package struct ReferenceImage: Sendable {
    package let width: Int
    package let height: Int
    package var pixels: [SIMD4<Double>]

    package init(width: Int, height: Int, pixels: [SIMD4<Double>]) {
        precondition(pixels.count == width * height)
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    /// An image nobody has drawn into. Whatever is made with one of its pixels
    /// is no number either.
    package init(undrawn width: Int, _ height: Int) {
        self.init(
            width: width, height: height,
            pixels: Array(repeating: SIMD4(repeating: .nan), count: width * height))
    }

    package subscript(x: Int, y: Int) -> SIMD4<Double> {
        get { pixels[y * width + x] }
        set { pixels[y * width + x] = newValue }
    }

    /// The color at a point, where the first pixel's center is (0.5, 0.5).
    package func sample(_ x: Double, _ y: Double) -> SIMD4<Double> {
        func around(_ position: Double, _ length: Int) -> [(pixel: Int, weight: Double)] {
            let at = min(max(position, 0.5), Double(length) - 0.5) - 0.5
            let first = Int(at)
            let rest = at - Double(first)
            // A pixel that adds nothing is not read.
            return rest == 0 ? [(first, 1)] : [(first, 1 - rest), (first + 1, rest)]
        }
        var color = SIMD4<Double>()
        for row in around(y, height) {
            for column in around(x, width) {
                color += self[column.pixel, row.pixel] * (column.weight * row.weight)
            }
        }
        return color
    }
}

/// True Dual Kawase, worked out one pixel at a time and apart from any
/// renderer. It knows nothing of parts, but for the pixels it is told to draw.
package enum KawaseReference {
    /// Draw `area` of `image` from the next larger size.
    package static func descend(
        _ source: ReferenceImage, into image: inout ReferenceImage, area: RegionRect? = nil,
        offset: Double
    ) {
        // Half a pixel of the smaller image, which is the one drawn.
        let step = SIMD2(offset / 2 / Double(image.width), offset / 2 / Double(image.height))
        draw(into: &image, area) { at in
            var sum = 4 * sample(source, at)
            for (x, y) in [(-1.0, -1.0), (1, -1), (-1, 1), (1, 1)] {
                sum += sample(source, at + step * SIMD2(x, y))
            }
            return sum / 8
        }
    }

    /// Draw `area` of `image` from the next smaller size.
    package static func ascend(
        _ source: ReferenceImage, into image: inout ReferenceImage, area: RegionRect? = nil,
        offset: Double
    ) {
        // Half a pixel of the smaller image, which is the one sampled.
        let step = SIMD2(offset / 2 / Double(source.width), offset / 2 / Double(source.height))
        draw(into: &image, area) { at in
            var sum = SIMD4<Double>()
            for (x, y) in [(-2.0, 0.0), (2, 0), (0, -2), (0, 2)] {
                sum += sample(source, at + step * SIMD2(x, y))
            }
            for (x, y) in [(-1.0, -1.0), (1, -1), (-1, 1), (1, 1)] {
                sum += 2 * sample(source, at + step * SIMD2(x, y))
            }
            return sum / 12
        }
    }

    /// Every image on the way, the last of which is `source` filtered.
    package static func images(
        of source: ReferenceImage, levels: Int, offset: Double
    ) -> [ReferenceImage] {
        var images = [source]
        for _ in 0..<levels {
            let last = images[images.count - 1]
            var next = ReferenceImage(undrawn: max(last.width / 2, 1), max(last.height / 2, 1))
            descend(last, into: &next, offset: offset)
            images.append(next)
        }
        for level in (0..<levels).reversed() {
            var next = ReferenceImage(undrawn: images[level].width, images[level].height)
            ascend(images[images.count - 1], into: &next, offset: offset)
            images.append(next)
        }
        return images
    }

    /// Which of `images` a graph leaves in `resource` once a blur of `levels`
    /// is done. The way back draws over what the way down left, except that its
    /// half size is the one the output keeps. Nil for an image of no blur.
    package static func index(of resource: FrameGraph.Resource, levels: Int) -> Int? {
        switch resource {
        case .filtered: 2 * levels - 1
        case .level(1, beneath: _): 1
        case .level(let level, beneath: _): 2 * levels - level
        default: nil
        }
    }

    /// The color at a point of an image whose sides are 1 long.
    private static func sample(_ image: ReferenceImage, _ at: SIMD2<Double>) -> SIMD4<Double> {
        image.sample(at.x * Double(image.width), at.y * Double(image.height))
    }

    private static func draw(
        into image: inout ReferenceImage, _ area: RegionRect?,
        _ color: (SIMD2<Double>) -> SIMD4<Double>
    ) {
        let columns = area.map { Int($0.x)..<Int($0.x + $0.width) } ?? 0..<image.width
        let rows = area.map { Int($0.y)..<Int($0.y + $0.height) } ?? 0..<image.height
        for y in rows {
            for x in columns {
                image[x, y] = color(
                    SIMD2(
                        (Double(x) + 0.5) / Double(image.width),
                        (Double(y) + 0.5) / Double(image.height)))
            }
        }
    }
}
