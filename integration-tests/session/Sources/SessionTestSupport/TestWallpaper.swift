import Foundation

/// The wallpaper a test session shows, which the harness writes itself so
/// nothing in the developer's home reaches the session and captures have a
/// known background.
package enum TestWallpaper: Sendable {
    /// `TestSession.wallpaperColor` everywhere.
    case solid
    /// `color` everywhere.
    case color(TestColor)
    /// Vertical stripes of black and white, each `stripe` pixels wide, at
    /// `width` by `height`: an output of that size shows them pixel for
    /// pixel. Blurred, they average to one gray; unblurred, neighboring
    /// pixels differ by the whole range.
    case stripes(width: Int, height: Int, stripe: Int)

    /// The wallpaper as a 24-bit BMP.
    var bitmap: Data {
        switch self {
        case .solid:
            let color = TestSession.wallpaperColor
            return Self.makeBitmap(width: 16, height: 16) { _ in color }
        case .color(let color):
            return Self.makeBitmap(width: 16, height: 16) { _ in color }
        case .stripes(let width, let height, let stripe):
            let black = TestColor(red: 0, green: 0, blue: 0)
            let white = TestColor(red: 0xFF, green: 0xFF, blue: 0xFF)
            return Self.makeBitmap(width: width, height: height) {
                ($0 / max(1, stripe)) % 2 == 0 ? black : white
            }
        }
    }

    /// A bottom-up 24-bit BMP whose column `x` is `color(x)`.
    private static func makeBitmap(
        width: Int, height: Int, color: (Int) -> TestColor
    ) -> Data {
        let rowBytes = (width * 3 + 3) / 4 * 4
        let pixelBytes = rowBytes * height
        var data = Data()
        data.reserveCapacity(54 + pixelBytes)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { unsafe data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("BM".utf8))
        append(UInt32(54 + pixelBytes))
        append(UInt32(0))
        append(UInt32(54))
        append(UInt32(40))  // BITMAPINFOHEADER
        append(Int32(width))
        append(Int32(height))
        append(UInt16(1))
        append(UInt16(24))
        append(UInt32(0))  // BI_RGB
        append(UInt32(pixelBytes))
        append(Int32(2_835))
        append(Int32(2_835))
        append(UInt32(0))
        append(UInt32(0))
        var row = [UInt8](repeating: 0, count: rowBytes)
        for x in 0..<width {
            let pixel = color(x)
            row[x * 3] = pixel.blue
            row[x * 3 + 1] = pixel.green
            row[x * 3 + 2] = pixel.red
        }
        for _ in 0..<height { data.append(contentsOf: row) }
        return data
    }
}
