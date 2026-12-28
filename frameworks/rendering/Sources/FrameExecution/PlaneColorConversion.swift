package import NucleusGraphics

/// A client buffer's conversion to an output's signal in the three stages a
/// display plane's color pipeline can take: decode the buffer's transfer
/// function, one matrix from its linear values to the display's, and encode
/// each channel for the display, the gamma ramp included.
///
/// It is the final pass's conversion of that buffer composed alone, and
/// exists only where the matrix maps the buffer's colors into the display's
/// range, or within `clippedExcess` of it where the display clips: no
/// component comes out further above the display's headroom, where the
/// shader scales the whole color by its largest component, and none further
/// below zero, which the shader clips and a plane need not. Below the
/// headroom the shader also rolls off its last quarter, making room for
/// brighter content; content known to fit needs none.
package struct PlaneColorConversion: Sendable, Hashable {
    /// The buffer's decoding to linear light.
    package let decoding: Decoding
    /// Row-major, from the buffer's linear values to the display's.
    package let matrix: [Double]
    /// The linear value the buffer's largest encoded value decodes to.
    package let decodedPeak: Double
    /// The linear value the display's largest signal value stands for.
    package let signalPeak: Double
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
        /// SMPTE ST 2084, linear one at `referenceWhite` cd/m².
        case perceptualQuantizer(referenceWhite: Float)
        /// The display's own encoding undone.
        case signal
    }

    /// How the display's values encode, where a plane's curve can do it alone.
    package enum NamedEncoding: Sendable, Hashable {
        case sRGB
    }

    /// The conversion of a buffer of `color` to the output `pipeline`
    /// converts for, or nil when a plane cannot take it: the buffer is an ICC
    /// profile or HLG, whose channels do not decode alone, or its content may
    /// come out brighter than the display shows, or out of its gamut; or the
    /// output has a LUT profile. `isFloat` says the buffer holds
    /// floating-point values, which only what its client declared bounds.
    package init?(
        from color: SurfaceColor, isFloat: Bool = false, to pipeline: OutputColorPipeline
    ) {
        guard case .parametric(let primaries, let transfer) = color.space else { return nil }
        let decoding: Decoding
        let decodedPeak: Double
        switch transfer {
        case .curve(let curve):
            decoding = curve == .sRGB ? .sRGB : .curve(curve)
            decodedPeak = Double(curve.decode(1))
        case .perceptualQuantizer(let white):
            decoding = .perceptualQuantizer(referenceWhite: white)
            decodedPeak = 10_000 / Double(white)
        case .hybridLogGamma: return nil
        }
        let declared = color.peak.map(Double.init)
        guard let peak = isFloat ? declared : min(decodedPeak, declared ?? decodedPeak) else {
            return nil
        }
        let finalPass = FinalPassParameters(pipeline)
        if case .cube = finalPass.encoding { return nil }
        let toWorkingSpace =
            ColorMath.toXYZ(.sRGB).inverse
            * ColorMath.bradford(from: primaries.white, to: Chromaticity.d65)
            * ColorMath.toXYZ(primaries)
        let displayRows = (0..<3).map { row -> SIMD3<Double> in
            let offset = row * 3
            return SIMD3(
                Double(finalPass.matrix[offset]), Double(finalPass.matrix[offset + 1]),
                Double(finalPass.matrix[offset + 2]))
        }
        let display = Matrix3(rows: displayRows)
        // The lowest value a row gives is the sum of its negative entries, and
        // the highest that of its positive ones.
        let rows = (display * toWorkingSpace).rows
        var brightest = 0.0
        var below = 0.0
        for row in rows {
            let positive = SIMD3(max(row.x, 0), max(row.y, 0), max(row.z, 0))
            brightest = max(brightest, positive.sum() * peak)
            below = max(below, (positive - row).sum() * peak)
        }
        guard brightest <= Double(finalPass.headroom) + Self.clippedExcess,
            below <= Self.clippedExcess
        else { return nil }
        let staysInside = brightest <= 1 + 1e-4 && below <= 1e-4
        // An entry within rounding of zero is zero.
        let matrix = rows.map { row in
            staysInside ? SIMD3(max(row.x, 0), max(row.y, 0), max(row.z, 0)) : row
        }
        self.staysInUnitCube = staysInside
        self.decoding = decoding
        self.decodedPeak = decodedPeak
        signalPeak = finalPass.signalPeak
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
        decodedPeak = finalPass.signalPeak
        signalPeak = finalPass.signalPeak
        matrix = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        staysInUnitCube = true
        toWorkingSpace = .identity
    }

    /// The display's encoding when a plane's named curve does it exactly:
    /// the sRGB curve with no gamma ramp.
    package var namedEncoding: NamedEncoding? {
        finalPass.encoding == .sRGB && finalPass.ramp == nil ? .sRGB : nil
    }

    /// What one of the buffer's values is in linear light, where they are
    /// linear already.
    package var linearScale: Double? {
        guard case .curve(let curve) = decoding,
            curve == ParametricCurve.linear.scaled(by: curve.a)
        else { return nil }
        return Double(curve.a)
    }

    /// The linear value of one encoded component.
    package func decode(_ value: Double, channel: Int) -> Double {
        switch decoding {
        case .sRGB: Double(ColorMath.decodeSRGB(Float(value)))
        case .curve(let curve): Double(curve.decode(Float(value)))
        case .perceptualQuantizer(let white):
            Double(ColorMath.decodePQ(Float(value))) * 10_000 / Double(white)
        case .signal:
            (1...40).reduce(into: 0.0) { linear, halvings in
                let next = linear + signalPeak / Double(1 << halvings)
                if encode(next, channel: channel) <= value { linear = next }
            }
        }
    }

    private func decode(_ color: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(
            decode(color.x, channel: 0), decode(color.y, channel: 1),
            decode(color.z, channel: 2))
    }

    /// The signal value of one display-linear component.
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
