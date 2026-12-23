package import NucleusGraphics

/// A client buffer's conversion to an output's signal in the three stages a
/// display plane's color pipeline can take: decode the buffer's transfer
/// function, one matrix from its linear values to the display's, and encode
/// each channel for the display, the gamma ramp included.
///
/// It is the final pass's conversion of that buffer composed alone, and
/// exists only where the matrix maps the buffer's colors into the display's
/// unit cube, or within `clippedExcess` of it where the display clips: no
/// component comes out further above one, where the shader scales the whole
/// color by its largest component, and none further below zero, which the
/// shader clips and a plane need not.
package struct PlaneColorConversion: Sendable, Hashable {
    /// The buffer's decoding to linear light.
    package let decoding: Decoding
    /// Row-major, from the buffer's linear values to the display's.
    package let matrix: [Double]
    /// Whether every buffer color stays in the display's unit cube. One that
    /// does not needs a pipeline that clips to it.
    package let staysInUnitCube: Bool

    /// How far outside the unit cube a clipped color may come, in linear
    /// light. Displays near sRGB pass it by less, for saturated colors alone.
    package static let clippedExcess = 0.01
    /// The display's encoding, as the final pass computes it.
    let finalPass: FinalPassParameters
    /// The client's linear values to linear sRGB: how the renderer brings the
    /// buffer into the working space.
    private let toWorkingSpace: Matrix3

    /// How a buffer's values decode to linear light.
    package enum Decoding: Sendable, Hashable {
        /// The IEC 61966-2-1 sRGB curve.
        case sRGB
        /// Another parametric curve.
        case curve(ParametricCurve)
        /// The display's own encoding undone.
        case signal
    }

    /// How the display's values encode, where a plane's curve can do it alone.
    package enum NamedEncoding: Sendable, Hashable {
        case sRGB
    }

    /// The conversion of a buffer in `space` to the output `pipeline`
    /// converts for, or nil when a plane cannot take it: the buffer is an ICC
    /// profile or not a parametric curve, decodes past one, or comes out of
    /// the display's unit cube; or the output has a LUT profile.
    package init?(from space: SurfaceColorSpace, to pipeline: OutputColorPipeline) {
        guard case .parametric(let primaries, .curve(let curve)) = space,
            curve.decode(1) <= 1 + 1e-6
        else { return nil }
        let finalPass = FinalPassParameters(pipeline)
        if case .cube = finalPass.encoding { return nil }
        let toWorkingSpace =
            ColorMath.toXYZ(.sRGB).inverse
            * ColorMath.bradford(from: primaries.white, to: Chromaticity.d65)
            * ColorMath.toXYZ(primaries)
        let display = Matrix3(
            rows: (0..<3).map { row in
                SIMD3(
                    Double(finalPass.matrix[row * 3]), Double(finalPass.matrix[row * 3 + 1]),
                    Double(finalPass.matrix[row * 3 + 2]))
            })
        // The lowest value a row gives is the sum of its negative entries, and
        // the highest that of its positive ones.
        let rows = (display * toWorkingSpace).rows
        func excess(_ row: SIMD3<Double>) -> Double {
            let positive = SIMD3(max(row.x, 0), max(row.y, 0), max(row.z, 0))
            return max(positive.sum() - 1, (positive - row).sum())
        }
        let largest = rows.map(excess).max() ?? 0
        guard largest <= Self.clippedExcess else { return nil }
        let staysInside = largest <= 1e-4
        // An entry within rounding of zero is zero.
        let matrix = rows.map { row in
            staysInside ? SIMD3(max(row.x, 0), max(row.y, 0), max(row.z, 0)) : row
        }
        self.staysInUnitCube = staysInside
        self.decoding = curve == .sRGB ? .sRGB : .curve(curve)
        self.matrix = matrix.flatMap { [$0.x, $0.y, $0.z] }
        self.finalPass = finalPass
        self.toWorkingSpace = toWorkingSpace
    }

    /// The conversion of a buffer that already holds the display's signal, as
    /// the final pass writes it: the display's encoding undone, no matrix, and
    /// the encoding every other conversion to `pipeline` ends with. Nil where
    /// a LUT profile leaves the signal no encoding of each channel, or a
    /// gamma ramp falls anywhere, so that nothing undoes it.
    package init?(signalOf pipeline: OutputColorPipeline) {
        let finalPass = FinalPassParameters(pipeline)
        if case .cube = finalPass.encoding { return nil }
        for channel in 0..<3 {
            let values = (0...1024).map {
                finalPass.encode(Float($0) / 1024, channel: channel)
            }
            guard zip(values, values.dropFirst()).allSatisfy({ $0 <= $1 }) else { return nil }
        }
        self.finalPass = finalPass
        decoding = .signal
        matrix = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        staysInUnitCube = true
        toWorkingSpace = .identity
    }

    /// The display's encoding when a plane's named curve does it exactly:
    /// the sRGB curve with no gamma ramp.
    package var namedEncoding: NamedEncoding? {
        finalPass.encoding == .sRGB && finalPass.ramp == nil ? .sRGB : nil
    }

    /// Whether linear one is the brightest the display shows.
    package var isStandardRange: Bool { finalPass.headroom <= 1 }

    /// The linear value of one encoded component.
    package func decode(_ value: Double, channel: Int) -> Double {
        switch decoding {
        case .sRGB: Double(ColorMath.decodeSRGB(Float(value)))
        case .curve(let curve): Double(curve.decode(Float(value)))
        case .signal:
            (0..<32).reduce(into: 0.0) { linear, step in
                let next = linear + exp2(-Double(step + 1))
                if encode(next, channel: channel) <= value { linear = next }
            }
        }
    }

    private func decode(_ color: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(
            decode(color.x, channel: 0), decode(color.y, channel: 1),
            decode(color.z, channel: 2))
    }

    /// The signal value of one display-linear component, in `0...1`.
    package func encode(_ value: Double, channel: Int) -> Double {
        Double(finalPass.encode(Float(max(value, 0)), channel: channel))
    }

    /// One buffer color in the display's linear light.
    package func displayLinear(_ color: SIMD3<Double>) -> SIMD3<Double> {
        let linear = decode(color)
        return SIMD3(
            matrix[0] * linear.x + matrix[1] * linear.y + matrix[2] * linear.z,
            matrix[3] * linear.x + matrix[4] * linear.y + matrix[5] * linear.z,
            matrix[6] * linear.x + matrix[7] * linear.y + matrix[8] * linear.z)
    }

    /// The conversion of one buffer color by its stages.
    package func evaluate(_ color: SIMD3<Double>) -> SIMD3<Double> {
        let converted = displayLinear(color)
        return SIMD3(
            encode(converted.x, channel: 0), encode(converted.y, channel: 1),
            encode(converted.z, channel: 2))
    }

    /// What composing the buffer alone writes, but for dithering: the
    /// renderer's conversion into the working space, then the final pass. The
    /// display's own signal needs neither.
    package func composed(_ color: SIMD3<Double>) -> SIMD3<Double> {
        if decoding == .signal { return color }
        let linear = decode(color)
        let working = toWorkingSpace.applied(to: linear)
        // The working space is extended sRGB, its curve mirrored through the
        // origin.
        func encode(_ value: Double) -> Float {
            let magnitude = ColorMath.encodeSRGB(Float(abs(value)))
            return value < 0 ? -magnitude : magnitude
        }
        let encoded = SIMD3<Float>(encode(working.x), encode(working.y), encode(working.z))
        let result = finalPass.evaluate(encoded)
        return SIMD3(Double(result.x), Double(result.y), Double(result.z))
    }
}
