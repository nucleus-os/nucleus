import BitmeadowGraphics

/// What a shader takes `FinalPassParameters` as, the same for every device: a
/// number for the encoding, and images for the tables.
extension FinalPassParameters {
    /// An image of red, green, blue and alpha in half floats, rows from the top.
    package struct Table: Equatable, Sendable {
        package let width: Int
        package let height: Int
        /// The bits of each component.
        package let halves: [UInt16]
        /// The entries along each axis of what it looks up.
        package let size: Int

        fileprivate init(width: Int, height: Int, size: Int, rgba: [Float]) {
            self.width = width
            self.height = height
            self.size = size
            halves = rgba.map { Float16($0).bitPattern }
        }

        /// A row of interleaved red, green and blue.
        fileprivate init(row values: [Float]) {
            var rgba: [Float] = []
            rgba.reserveCapacity(values.count / 3 * 4)
            for index in stride(from: 0, to: values.count, by: 3) {
                rgba += [values[index], values[index + 1], values[index + 2], 1]
            }
            self.init(width: values.count / 3, height: 1, size: values.count / 3, rgba: rgba)
        }

        /// One pixel, for where a shader takes a table that nothing looks up.
        package static let unused = Table(width: 1, height: 1, size: 0, rgba: [0, 0, 0, 1])

        /// `BlueNoise`'s thresholds, in every color.
        package static let noise = Table(
            width: BlueNoise.size, height: BlueNoise.size, size: BlueNoise.size,
            rgba: BlueNoise.thresholds.flatMap { [$0, $0, $0, 1] })

        /// What its image takes.
        package var bytes: UInt64 { UInt64(halves.count) * 2 }
    }

    /// The tables one set of parameters looks values up in. `Table.unused`
    /// stands in for one it does not have.
    package struct Tables: Sendable {
        /// The tone curves in a row.
        package let curve: Table
        /// The cube, with red along each row, a row for each green, and blue
        /// in successive blocks.
        package let cube: Table
        /// The gamma ramp in a row.
        package let ramp: Table

        /// What the images of those it has take.
        package var bytes: UInt64 {
            [curve, cube, ramp].reduce(0) { $1.size > 0 ? $0 + $1.bytes : $0 }
        }
    }

    /// The shader variant can be prepared before its display values are known.
    /// Raw values are the selectors in the final-pass shaders.
    package enum Transfer: UInt32, Sendable {
        case sRGB = 0
        case gamma = 1
        case perceptualQuantizer = 2
        case hybridLogGamma = 3
        case toneCurves = 4
        case cube = 5
    }

    /// The encoding's variant, and the one value it takes: the power of a gamma
    /// curve, or the signal's share of its peak that linear one stands for.
    package var program: (encoding: Transfer, value: Float) {
        switch encoding {
        case .sRGB: (.sRGB, 1)
        case .gamma(let exponent): (.gamma, exponent)
        case .perceptualQuantizer(let white): (.perceptualQuantizer, white / 10_000)
        case .hybridLogGamma(let white): (.hybridLogGamma, white / 1_000)
        case .toneCurves: (.toneCurves, 1)
        case .cube: (.cube, 1)
        }
    }

    /// Lays the tables out anew, so keep what it returns.
    package func makeTables() -> Tables {
        var curve = Table.unused
        var cube = Table.unused
        switch encoding {
        case .toneCurves(let curves): curve = Table(row: curves)
        case .cube(let lut): cube = Self.table(of: lut)
        case .sRGB, .gamma, .perceptualQuantizer, .hybridLogGamma: break
        }
        return Tables(curve: curve, cube: cube, ramp: ramp.map(Table.init(row:)) ?? .unused)
    }

    private static func table(of lut: OutputColorLUT) -> Table {
        let size = lut.size
        var rgba = [Float](repeating: 1, count: size * size * size * 4)
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    let value = lut.value(r: r, g: g, b: b)
                    let pixel = ((g * size + b) * size + r) * 4
                    rgba[pixel] = value.x
                    rgba[pixel + 1] = value.y
                    rgba[pixel + 2] = value.z
                }
            }
        }
        return Table(width: size * size, height: size, size: size, rgba: rgba)
    }
}
