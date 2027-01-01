import Foundation
package import BitmeadowGraphics

/// A client's square image of 64 patches, whose columns differ in alpha and
/// whose rows in color. Every value is one that its alpha allows.
package struct ColorPatches {
    /// How many patches a row has, and how wide each is.
    package static let count = 8
    package static let size = 4
    package static let side = count * size
    private static let alphas = [255, 200, 128, 64, 255, 230, 90, 0]
    private static let colors: [[Int]] = [
        [255, 255, 255], [128, 128, 128], [230, 40, 20], [30, 200, 60], [20, 60, 240],
        [250, 210, 30], [12, 8, 4], [180, 90, 200],
    ]

    package let alpha: SurfaceAlpha
    /// As the client stores them, blue first.
    package let pixels: [UInt8]

    package init(_ alpha: SurfaceAlpha) {
        self.alpha = alpha
        var pixels: [UInt8] = []
        for y in 0..<Self.side {
            for x in 0..<Self.side {
                let share = Self.alphas[x / Self.size]
                for channel in Self.colors[y / Self.size].reversed() {
                    pixels.append(UInt8(alpha == .straight ? channel : channel * share / 255))
                }
                pixels.append(UInt8(share))
            }
        }
        self.pixels = pixels
    }

    /// The color of a patch in the working space, whose client declares `space`.
    package func shown(column: Int, row: Int, as space: SurfaceColorSpace) -> SIMD4<Double> {
        let at = (row * Self.side + column) * Self.size * 4
        let stored = SIMD4(
            Double(pixels[at + 2]), Double(pixels[at + 1]), Double(pixels[at]),
            Double(pixels[at + 3]))
        return ColorReference.shown(stored / 255, as: SurfaceColor(space: space, alpha: alpha))
    }
}

/// What a client's colors are in the working space, worked out from the
/// standards that define them, apart from any renderer.
package enum ColorReference {
    /// A client's stored pixel, red first and from zero to one, as the working
    /// space holds it: encoded sRGB times alpha. What sRGB cannot say lies below
    /// zero or above one. The white points are those the matrices are for, and a
    /// profile has to be prepared.
    package static func shown(_ stored: SIMD4<Double>, as color: SurfaceColor) -> SIMD4<Double> {
        let alpha = stored.w
        guard alpha > 0 else { return SIMD4() }
        let channels = SIMD3(stored.x, stored.y, stored.z)
        let toSRGB: [SIMD3<Double>]
        let transfer: SurfaceTransfer
        switch color.space {
        case .parametric(let primaries, let itsTransfer):
            transfer = itsTransfer
            switch primaries {
            case .sRGB: toSRGB = [SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)]
            case .displayP3: toSRGB = displayP3
            case .bt2020: toSRGB = bt2020
            default: preconditionFailure("no reference for \(primaries)")
            }
        case .calibrated(let itsTransfer, let toXYZ):
            transfer = itsTransfer
            let xyz = toXYZ.map(Double.init)
            toSRGB = xyzD50.map { row in
                SIMD3(
                    row.x * xyz[0] + row.y * xyz[3] + row.z * xyz[6],
                    row.x * xyz[1] + row.y * xyz[4] + row.z * xyz[7],
                    row.x * xyz[2] + row.y * xyz[5] + row.z * xyz[8])
            }
        case .icc: preconditionFailure("a profile has to be prepared")
        }
        let light =
            switch color.alpha {
            case .premultiplied: light(of: channels / alpha, transfer)
            case .premultipliedLight: self.light(of: channels, transfer) / alpha
            case .straight: self.light(of: channels, transfer)
            }
        let encoded = toSRGB.map { encodedSRGB(($0 * light).sum()) * alpha }
        return SIMD4(encoded[0], encoded[1], encoded[2], alpha)
    }

    /// Linear light, of which one is the working space's white.
    private static func light(
        of encoded: SIMD3<Double>, _ transfer: SurfaceTransfer
    ) -> SIMD3<Double> {
        func map(_ body: (Double) -> Double) -> SIMD3<Double> {
            SIMD3(body(encoded.x), body(encoded.y), body(encoded.z))
        }
        switch transfer {
        case .curve(let curve):
            let (a, b, c) = (Double(curve.a), Double(curve.b), Double(curve.c))
            return map {
                $0 >= Double(curve.d)
                    ? pow(a * $0 + b, Double(curve.g)) + Double(curve.e) : c * $0 + Double(curve.f)
            }
        case .perceptualQuantizer(let white):
            // SMPTE ST 2084.
            return map {
                let root = pow($0, 1 / 78.84375)
                let share = max(root - 0.8359375, 0) / (18.8515625 - 18.6875 * root)
                return 10000 * pow(share, 1 / 0.1593017578125) / Double(white)
            }
        case .hybridLogGamma(let white, let peak, let systemGamma):
            // ITU-R BT.2100: the scene's light, and its display's from that.
            let scene = map {
                $0 <= 0.5
                    ? $0 * $0 / 3 : (exp(($0 - 0.55991073) / 0.17883277) + 0.28466892) / 12
            }
            let luminance = (scene * SIMD3(0.2627, 0.6780, 0.0593)).sum()
            guard luminance > 0 else { return SIMD3() }
            return scene * pow(luminance, Double(systemGamma) - 1) * Double(peak) / Double(white)
        }
    }

    /// IEC 61966-2-1, mirrored below zero.
    private static func encodedSRGB(_ light: Double) -> Double {
        let size = abs(light)
        let encoded = size <= 0.0031308 ? size * 12.92 : 1.055 * pow(size, 1 / 2.4) - 0.055
        return light < 0 ? -encoded : encoded
    }

    // The rows of the matrices to linear sRGB.
    private static let displayP3 = [
        SIMD3(1.2249401, -0.2249402, 0.0), SIMD3(-0.0420569, 1.0420571, 0.0),
        SIMD3(-0.0196376, -0.0786361, 1.0982735),
    ]
    private static let bt2020 = [
        SIMD3(1.6604910, -0.5876411, -0.0728499), SIMD3(-0.1245505, 1.1328999, -0.0083494),
        SIMD3(-0.0181508, -0.1005789, 1.1187297),
    ]
    private static let xyzD50 = [
        SIMD3(3.1338561, -1.6168667, -0.4906146), SIMD3(-0.9787684, 1.9161415, 0.0334540),
        SIMD3(0.0719453, -0.2289914, 1.4052427),
    ]
}
