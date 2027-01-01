internal import BitmeadowUI
internal import UIKit

/// Never sample a drawable, glyph, image or text field. Build an opaque
/// color sketch from the root and a bounded number of top-level fills.
/// UIKit may snapshot synchronously after background entry, when Metal
/// submission has already stopped.
enum PrivacyPreview {
    private typealias Pixel = SIMD4<Float>

    @MainActor
    static func image(_ root: View?, dark: Bool) -> UIImage? {
        let bounds = root?.bounds ?? .zero
        let landscape = bounds.width > bounds.height
        let w = landscape ? 64 : 32
        let h = landscape ? 32 : 64
        let base = dark ? Pixel(0.15, 0.18, 0.24, 1) : Pixel(0.84, 0.87, 0.93, 1)
        func fill(_ color: Color?, over background: Pixel) -> Pixel {
            guard let color else { return background }
            let rgb = Pixel(color.r, color.g, color.b, 1)
            return background + (rgb - background) * color.a
        }
        let background = fill(root?.backgroundColor, over: base)
        var pixels = Array(repeating: background, count: w * h)
        if let root, bounds.width > 0, bounds.height > 0 {
            func edge(_ value: Double, length: Double, count: Int) -> Int {
                let scaled = value / length * Double(count)
                return scaled.isFinite ? Int(min(Double(count), max(0, scaled)).rounded()) : 0
            }
            for view in root.subviews.prefix(64) where !view.isHidden {
                guard let color = view.backgroundColor else { continue }
                let frame = view.frame
                let x0 = edge(frame.x - bounds.x, length: bounds.width, count: w)
                let x1 = edge(frame.x + frame.width - bounds.x, length: bounds.width, count: w)
                let y0 = edge(frame.y - bounds.y, length: bounds.height, count: h)
                let y1 = edge(frame.y + frame.height - bounds.y, length: bounds.height, count: h)
                guard x0 < x1, y0 < y1 else { continue }
                for y in y0..<y1 {
                    for x in x0..<x1 {
                        let i = y * w + x
                        pixels[i] = fill(color, over: pixels[i])
                    }
                }
            }
        }
        let small = pass(pixels, w, h, down: true)
        let blurred = pass(small, w / 2, h / 2, down: false)
        var bytes = Data(capacity: w * h * 4)
        for pixel in blurred {
            let tinted = pixel * 0.8 + base * 0.2
            for i in 0..<3 {
                bytes.append(UInt8(min(1, max(0, tinted[i])) * 255))
            }
            bytes.append(255)
        }
        // The provider retains exactly four bytes per pixel. No decode table.
        guard let data = CGDataProvider(data: bytes as CFData),
            let image = unsafe CGImage(
                width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        return UIImage(cgImage: image)
    }

    // Dual Kawase with unit offset and clamped bilinear samples.
    private static func pass(_ source: [Pixel], _ w: Int, _ h: Int, down: Bool) -> [Pixel] {
        let width = down ? w / 2 : w * 2
        let height = down ? h / 2 : h * 2
        let step: Float = down ? 1 : 0.5
        func sample(_ x: Float, _ y: Float) -> Pixel {
            let u = min(Float(w - 1), max(0, x))
            let v = min(Float(h - 1), max(0, y))
            let left = Int(u), right = min(left + 1, w - 1)
            func row(_ i: Int) -> Pixel {
                let a = source[i * w + left]
                return a + (source[i * w + right] - a) * (u - Float(left))
            }
            let top = row(Int(v))
            return top + (row(min(Int(v) + 1, h - 1)) - top) * (v - Float(Int(v)))
        }
        var result = [Pixel]()
        result.reserveCapacity(width * height)
        for y in 0..<height {
            for x in 0..<width {
                let u = (Float(x) + 0.5) * Float(w) / Float(width) - 0.5
                let v = (Float(y) + 0.5) * Float(h) / Float(height) - 0.5
                let a = sample(u - step, v - step) + sample(u + step, v - step)
                let b = sample(u - step, v + step) + sample(u + step, v + step)
                if down {
                    result.append((a + b + sample(u, v) * 4) / 8)
                } else {
                    let c = sample(u - 1, v) + sample(u + 1, v)
                    let d = sample(u, v - 1) + sample(u, v + 1)
                    result.append(((a + b) * 2 + c + d) / 12)
                }
            }
        }
        return result
    }
}
