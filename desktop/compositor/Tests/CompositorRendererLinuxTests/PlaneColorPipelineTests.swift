import Glibc
import NucleusGraphics
import Testing

@testable import CompositorRendererLinux
@testable import Renderer

/// A plane's color pipeline converts a client buffer as composing it would.
/// Exercise the reported NVIDIA and vkms chains separately from a
/// synthetic chain with two independent RGB tables. Compare solutions
/// at blob precision with the renderer's composition of the same buffer.
@Suite struct PlaneColorPipelineTests {
    /// Half a ten-bit code.
    private static let tolerance = 0.5 / 1023

    // MARK: Pipelines as the kernel reports them

    private enum Op {
        case curve([String], current: String, fixed: Bool = false)
        case matrix
        case lut(Int)
        case multiplier
    }

    /// A plane whose one pipeline is `ops`, numbered from `first`, with each
    /// object's properties as the kernel enumerates them.
    private static func plane(_ ops: [Op], name: String, first: UInt32 = 100)
        -> (plane: [DrmPropertyEntry], colorops: [UInt32: [DrmPropertyEntry]])
    {
        let types = [
            DrmEnumValue(name: "1D Curve", value: 0), DrmEnumValue(name: "1D LUT", value: 1),
            DrmEnumValue(name: "3x4 Matrix", value: 2), DrmEnumValue(name: "Multiplier", value: 3),
        ]
        var property: UInt32 = 1000
        func next() -> UInt32 {
            property += 1
            return property
        }
        var colorops: [UInt32: [DrmPropertyEntry]] = [:]
        for (index, op) in ops.enumerated() {
            let id = first + UInt32(index) * 5
            let following = index + 1 < ops.count ? UInt64(id + 5) : 0
            var entries = [DrmPropertyEntry(id: next(), value: following, name: "NEXT")]
            let type: UInt64
            var bypassable = true
            switch op {
            case .curve(let names, let current, let fixed):
                type = 0
                bypassable = !fixed
                let values = names.enumerated().map {
                    DrmEnumValue(name: $1, value: UInt64($0))
                }
                entries.append(
                    DrmPropertyEntry(
                        id: next(), value: UInt64(names.firstIndex(of: current)!),
                        name: "CURVE_1D_TYPE", enums: values))
            case .matrix:
                type = 2
                entries.append(DrmPropertyEntry(id: next(), value: 0, name: "DATA"))
            case .lut(let size):
                type = 1
                entries.append(DrmPropertyEntry(id: next(), value: 0, name: "DATA"))
                entries.append(DrmPropertyEntry(id: next(), value: UInt64(size), name: "SIZE"))
            case .multiplier:
                type = 3
                entries.append(DrmPropertyEntry(id: next(), value: 0, name: "MULTIPLIER"))
            }
            entries.append(DrmPropertyEntry(id: next(), value: type, name: "TYPE", enums: types))
            if bypassable {
                entries.append(DrmPropertyEntry(id: next(), value: 1, name: "BYPASS"))
            }
            colorops[id] = entries
        }
        let plane = [
            DrmPropertyEntry(id: 10, value: 0, name: "FB_ID"),
            DrmPropertyEntry(
                id: 11, value: 0, name: "COLOR_PIPELINE",
                enums: [
                    DrmEnumValue(name: "Bypass", value: 0),
                    DrmEnumValue(name: name, value: UInt64(first)),
                ]),
        ]
        return (plane, colorops)
    }

    private static func discover(_ ops: [Op], name: String = "Pipeline") -> DrmPlaneColorPipelines {
        let (plane, colorops) = plane(ops, name: name)
        return DrmColorPipelineDiscovery.discover(plane: plane) { colorops[$0] ?? [] }!
    }

    /// NVIDIA's "NVIDIA Full" chain on the RTX 4070 Ti's primary plane.
    private static let full: [Op] = [
        .matrix, .curve(["PQ 125 EOTF"], current: "PQ 125 EOTF"), .lut(1024), .multiplier,
        .matrix, .curve(["PQ 125 Inverse EOTF"], current: "PQ 125 Inverse EOTF", fixed: true),
        .matrix, .lut(1024), .matrix, .curve(["PQ 125 EOTF"], current: "PQ 125 EOTF", fixed: true),
        .matrix,
    ]
    private static let nvidia = discover(full, name: "NVIDIA Full")
    private static let rgbTables = discover(full)

    /// vkms's chain on each plane of its default device.
    private static let vkms = discover([
        .curve(["sRGB EOTF", "sRGB Inverse EOTF"], current: "sRGB EOTF"), .matrix, .matrix,
        .curve(["sRGB EOTF", "sRGB Inverse EOTF"], current: "sRGB EOTF"),
    ])

    // MARK: Outputs

    private static func output(
        _ primaries: DisplayPrimaries, nightLight: Double? = nil, ramp: OutputGammaRamp? = nil
    ) -> OutputColorPipeline {
        OutputColorPipeline(
            color: OutputColorState(
                source: .edid, primaries: primaries, transfer: .sRGB,
                luminance: .sRGBReference, lut: nil),
            nightLightKelvin: nightLight, gammaRamp: ramp, targetBits: 10)
    }

    private static let hdr10 = OutputColorPipeline(
        color: OutputColorState(
            hdrFacts: DisplayColorFacts(
                primaries: .displayP3, supportsPQ: true, supportsBT2020: true,
                desiredMaxLuminance: 600, desiredMaxFrameAverageLuminance: 400,
                desiredMinLuminance: 0.05, colorspaces: ["Default", "BT2020_RGB"],
                acceptsHDRMetadata: true),
            sdrWhite: 203)!,
        targetBits: 10)

    /// A ramp that lifts black and lowers white.
    private static let ramp: OutputGammaRamp = {
        let size = OutputGammaRamp.size
        let values = (0..<size).map { UInt16(4096 + $0 * (65535 - 8192) / (size - 1)) }
        return OutputGammaRamp(red: values, green: values, blue: values)
    }()

    private static let displayP3Client = SurfaceColorSpace.parametric(
        primaries: .displayP3, transfer: .curve(.sRGB))

    // MARK: Checks

    /// The largest difference between the solved pipeline and composing,
    /// over a grid of buffer colors.
    private static func largestError(
        _ conversion: PlaneColorConversion, _ solution: DrmPlaneColorSolution,
        _ planes: DrmPlaneColorPipelines
    ) -> Double {
        let steps = 17
        var largest = 0.0
        for r in 0...steps {
            for g in 0...steps {
                for b in 0...steps {
                    let color = SIMD3(Double(r), Double(g), Double(b)) / Double(steps)
                    let plane = DrmColorPipelineReference.evaluate(solution, on: planes, color)!
                    let composed = conversion.composed(color)
                    let difference = max(
                        abs(plane.x - composed.x), abs(plane.y - composed.y),
                        abs(plane.z - composed.z))
                    largest = max(largest, difference)
                }
            }
        }
        return largest
    }

    private static func expectAgreement(
        _ space: SurfaceColorSpace, _ output: OutputColorPipeline,
        on planes: DrmPlaneColorPipelines,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let conversion = try #require(
            PlaneColorConversion(from: space, to: output), sourceLocation: sourceLocation)
        let solution = try #require(
            DrmColorSolver.solve(conversion, on: planes), sourceLocation: sourceLocation)
        let error = largestError(conversion, solution, planes)
        #expect(
            error <= tolerance, "the pipeline differs from composing by \(error)",
            sourceLocation: sourceLocation)
    }

    @Test func bothChainsAreDiscoveredInOrder() {
        #expect(Self.nvidia.pipelines.count == 1 && Self.nvidia.pipelines[0].colorops.count == 11)
        #expect(Self.nvidia.pipelines[0].colorops[5].fixedCurve == .pq125InverseEOTF)
        #expect(Self.nvidia.pipelines[0].colorops[9].fixedCurve == .pq125EOTF)
        #expect(Self.vkms.pipelines[0].colorops.count == 4)
        #expect(Self.vkms.pipelines[0].colorops.allSatisfy { $0.isBypassable })
    }

    @Test func theToneMapperCannotEncodeThreeChannels() throws {
        let output = OutputColorPipeline(
            color: OutputColorState(
                source: .edid, primaries: .sRGB, transfer: .gamma(2.2),
                luminance: .sRGBReference, lut: nil),
            targetBits: 10)
        let conversion = try #require(PlaneColorConversion(from: .sRGB, to: output))
        #expect(DrmColorSolver.solve(conversion, on: Self.nvidia) == nil)
        try Self.expectAgreement(.sRGB, output, on: Self.rgbTables)
    }

    /// NVIDIA's "NVIDIA Full" and "NVIDIA Lite" chains beside a CRTC that
    /// takes an output curve.
    private static let split: DrmPlaneColorPipelines = {
        var planes = discover(
            [
                .matrix, .curve(["PQ 125 EOTF"], current: "PQ 125 EOTF"), .lut(1024), .multiplier,
                .matrix,
            ], name: "NVIDIA Lite")
        planes.pipelines.insert(nvidia.pipelines[0], at: 0)
        planes.hasOutputCurve = true
        return planes
    }()

    /// A Dell S2725QC's EDID: near sRGB, with a green its blue passes below.
    private static let nearSRGB = DisplayPrimaries(
        red: .init(x: 0.6748, y: 0.3223), green: .init(x: 0.3008, y: 0.6143),
        blue: .init(x: 0.1387, y: 0.0576), white: .init(x: 0.3135, y: 0.3291))

    /// What the link carries stays within a step of what composing gives:
    /// half a step of rounding, and the table's own error. Every gray counts,
    /// since an even table fails near black alone.
    @Test(arguments: [OutputTransferFunction.gamma(2.2), .gamma(2.4), .sRGB])
    func theOutputCurveEncodesWhatThePlaneConverts(_ transfer: OutputTransferFunction) throws {
        let displays: [(DisplayPrimaries, Double?)] = [
            (.sRGB, nil), (.displayP3, nil), (Self.nearSRGB, 3400),
            (Self.nearSRGB, nil),
        ]
        for (primaries, nightLight) in displays {
            let output = OutputColorPipeline(
                color: OutputColorState(
                    source: .edid, primaries: primaries, transfer: transfer,
                    luminance: .sRGBReference, lut: nil),
                nightLightKelvin: nightLight, targetBits: 10)
            let conversion = try #require(PlaneColorConversion(from: .sRGB, to: output))
            let solution = try #require(DrmColorSolver.solve(conversion, on: Self.split))
            #expect(solution.pipeline == Self.split.pipelines[1].value)
            var colors = (0...1023).map { SIMD3(repeating: Double($0) / 1023) }
            for r in 0...17 {
                for g in 0...17 {
                    for b in 0...17 {
                        colors.append(SIMD3(Double(r), Double(g), Double(b)) / 17)
                    }
                }
            }
            // The shader scales a color past the display's range, which the
            // CRTC clips.
            var inside = 0.0
            var clipped = 0.0
            for color in colors {
                let shown = try #require(
                    DrmColorPipelineReference.evaluate(solution, on: Self.split, color))
                let steps = (shown - conversion.composed(color)) * 1023
                let error = max(abs(steps.x), abs(steps.y), abs(steps.z))
                if Self.brightest(color, conversion) > 1.0001 {
                    clipped = max(clipped, error)
                } else {
                    inside = max(inside, error)
                }
            }
            #expect(inside <= 1, "\(primaries) differs by \(inside) steps")
            #expect(clipped <= 5, "\(primaries) differs by \(clipped) steps where it clips")
        }
    }

    /// The largest linear component `color` converts to.
    private static func brightest(
        _ color: SIMD3<Double>, _ conversion: PlaneColorConversion
    ) -> Double {
        let linear = conversion.displayLinear(color)
        return max(linear.x, linear.y, linear.z)
    }

    /// Ten-bit colors an RTX 4090 converted for the S2725QC, and the ones its
    /// link carried: each checksum matched that color sent unconverted.
    @Test func theOutputCurveIsWhatTheControllerComputes() throws {
        let output = OutputColorPipeline(
            color: OutputColorState(
                source: .edid, primaries: Self.nearSRGB, transfer: .gamma(2.2),
                luminance: .sRGBReference, lut: nil),
            targetBits: 10)
        let conversion = try #require(PlaneColorConversion(from: .sRGB, to: output))
        let solution = try #require(DrmColorSolver.solve(conversion, on: Self.split))
        let measured: [(sent: SIMD3<Double>, carried: SIMD3<Double>)] = [
            (SIMD3(0, 0, 0), SIMD3(0, 0, 0)),
            (SIMD3(1, 1, 1), SIMD3(14, 14, 14)),
            (SIMD3(2, 2, 2), SIMD3(19, 19, 19)),
            (SIMD3(3, 3, 3), SIMD3(23, 23, 23)),
            (SIMD3(5, 5, 5), SIMD3(28, 28, 28)),
            (SIMD3(8, 8, 8), SIMD3(35, 35, 35)),
            (SIMD3(12, 12, 12), SIMD3(42, 42, 42)),
            (SIMD3(20, 20, 20), SIMD3(53, 53, 53)),
            (SIMD3(33, 33, 33), SIMD3(67, 67, 67)),
            (SIMD3(1023, 1023, 1023), SIMD3(1023, 1023, 1023)),
            (SIMD3(1022, 1022, 1022), SIMD3(1022, 1022, 1022)),
            (SIMD3(1023, 1023, 1023), SIMD3(1023, 1023, 1023)),
            (SIMD3(600, 0, 0), SIMD3(577, 118, 88)),
            (SIMD3(0, 600, 0), SIMD3(97, 589, 103)),
            (SIMD3(0, 0, 600), SIMD3(144, 0, 585)),
            (SIMD3(1023, 0, 0), SIMD3(993, 202, 151)),
            (SIMD3(0, 0, 1023), SIMD3(247, 0, 1006)),
            (SIMD3(800, 500, 300), SIMD3(776, 509, 325)),
            (SIMD3(120, 60, 30), SIMD3(139, 92, 67)),
            (SIMD3(300, 800, 900), SIMD3(374, 785, 889)),
            (SIMD3(12, 3, 8), SIMD3(42, 23, 35)),
            (SIMD3(742, 13, 420), SIMD3(720, 146, 422)),
        ]
        for (sent, carried) in measured {
            let shown = try #require(
                DrmColorPipelineReference.evaluate(solution, on: Self.split, sent / 1023))
            let steps = shown * 1023 - carried
            #expect(
                max(abs(steps.x), abs(steps.y), abs(steps.z)) < 1.01,
                "\(sent) computes \(shown * 1023), measured \(carried)")
        }
    }

    /// The curve stays while what the plane shows changes.
    @Test func everyBufferSharesItsOutputsCurve() throws {
        let output = Self.output(.displayP3)
        let curves = try [SurfaceColorSpace.sRGB, Self.displayP3Client].map { space in
            let conversion = try #require(PlaneColorConversion(from: space, to: output))
            return try #require(DrmColorSolver.solve(conversion, on: Self.split)?.outputCurve)
        }
        #expect(curves[0] == curves[1])
    }

    /// A buffer in the display's own space, and a composition the final pass
    /// converted, come out as they went in, whatever the encoding: a power
    /// law, a profile's curves, or either under a gamma ramp.
    @Test func theDisplaysSignalPassesThroughTheCurve() throws {
        func output(
            _ transfer: OutputTransferFunction, nightLight: Double? = nil,
            ramp: OutputGammaRamp? = nil
        ) -> OutputColorPipeline {
            OutputColorPipeline(
                color: OutputColorState(
                    source: .edid, primaries: Self.nearSRGB, transfer: transfer,
                    luminance: .sRGBReference, lut: nil),
                nightLightKelvin: nightLight, gammaRamp: ramp, targetBits: 10)
        }
        let curves = OutputTransferFunction.toneCurves(
            red: Self.curve(2.1), green: Self.curve(2.2), blue: Self.curve(2.4))
        for output in [
            output(.gamma(2.2)), output(.gamma(2.2), nightLight: 3400), output(.sRGB),
            output(curves), output(.gamma(2.2), ramp: Self.ramp),
        ] {
            let signal = try #require(DrmColorSolver.signal(of: output, on: Self.split))
            #expect(signal.showsSignal)
            // The curve is the one every conversion for the output commits.
            let client = try #require(PlaneColorConversion(from: .sRGB, to: output))
            #expect(
                signal.outputCurve == DrmColorSolver.solve(client, on: Self.split)?.outputCurve)
            #expect(signal.cursor == client)
            for levels in [255, 1023] {
                var largest = 0.0
                for step in 0...levels {
                    // Values the display's signal takes.
                    let linear = client.decode(Double(step) / Double(levels), channel: 0)
                    let value = SIMD3(
                        client.encode(linear, channel: 0), client.encode(linear, channel: 1),
                        client.encode(linear, channel: 2))
                    let shown = try #require(
                        DrmColorPipelineReference.evaluate(signal, on: Self.split, value))
                    let steps = (shown - value) * 1023
                    largest = max(largest, abs(steps.x), abs(steps.y), abs(steps.z))
                }
                #expect(largest <= 1.05, "\(output.color.transfer) differs by \(largest) steps")
            }
        }
        let gamma = output(.gamma(2.2))
        #expect(DrmColorSolver.signal(of: gamma, on: Self.rgbTables) == nil)
        #expect(DrmColorSolver.signal(of: Self.hdr10, on: Self.split) == nil)
        // Nothing undoes a ramp that falls.
        let values = Array(Self.ramp.red.reversed())
        let falling = OutputGammaRamp(red: values, green: values, blue: values)
        #expect(
            DrmColorSolver.signal(of: output(.gamma(2.2), ramp: falling), on: Self.split) == nil)
    }

    /// A profile's tone curve, from linear light to the signal.
    private static func curve(_ gamma: Double) -> [Float] {
        (0..<4096).map { Float(pow(Double($0) / 4095, 1 / gamma)) }
    }

    /// Only a CRTC that clips takes colors past the display's range, and an
    /// HDR display's range needs a curve of its own.
    @Test func theOutputCurveIsForClippedStandardRange() throws {
        let clipped = try #require(
            PlaneColorConversion(from: .sRGB, to: Self.output(Self.nearSRGB)))
        #expect(!clipped.staysInUnitCube)
        #expect(DrmColorSolver.solve(clipped, on: Self.rgbTables) == nil)
        let hdr = try #require(PlaneColorConversion(from: .sRGB, to: Self.hdr10))
        // Not even a plane that could encode it alone does.
        var able = Self.rgbTables
        #expect(DrmColorSolver.solve(hdr, on: able) != nil)
        able.hasOutputCurve = true
        #expect(DrmColorSolver.solve(hdr, on: able) == nil)
    }

    @Test func nightLightOnAnSRGBDisplayRunsOnRGBChains() throws {
        let output = Self.output(.sRGB, nightLight: 3400)
        try Self.expectAgreement(.sRGB, output, on: Self.vkms)
        try Self.expectAgreement(.sRGB, output, on: Self.rgbTables)
        // vkms takes it through its named curves alone.
        let conversion = try #require(PlaneColorConversion(from: .sRGB, to: output))
        let solution = try #require(DrmColorSolver.solve(conversion, on: Self.vkms))
        #expect(
            !solution.settings.contains {
                if case .lut = $0.program { return true }
                return false
            })
    }

    @Test func sRGBOnAWideGamutDisplayRunsOnRGBChains() throws {
        try Self.expectAgreement(.sRGB, Self.output(.displayP3), on: Self.vkms)
        try Self.expectAgreement(.sRGB, Self.output(.displayP3), on: Self.rgbTables)
        try Self.expectAgreement(.sRGB, Self.output(.bt2020, nightLight: 4500), on: Self.rgbTables)
    }

    /// HDR10's PQ encoding and a gamma ramp need an RGB LUT.
    @Test func encodingsBeyondTheNamedCurvesNeedALUT() throws {
        try Self.expectAgreement(.sRGB, Self.hdr10, on: Self.rgbTables)
        try Self.expectAgreement(.sRGB, Self.output(.sRGB, ramp: Self.ramp), on: Self.rgbTables)
        let hdr = try #require(PlaneColorConversion(from: .sRGB, to: Self.hdr10))
        #expect(DrmColorSolver.solve(hdr, on: Self.vkms) == nil)
    }

    /// A buffer wider than its display would clip, which only the shader
    /// does: a plane need not clamp. Display P3's red lies just outside
    /// BT.2020. An ICC profile stays composed too.
    @Test func whatOnlyTheShaderDoesStaysComposed() throws {
        #expect(PlaneColorConversion(from: Self.displayP3Client, to: Self.output(.sRGB)) == nil)
        let red = try #require(
            PlaneColorConversion(from: Self.displayP3Client, to: Self.output(.bt2020)))
        #expect(DrmColorSolver.solve(red, on: Self.rgbTables) == nil)
        #expect(PlaneColorConversion(from: .icc([0, 1, 2]), to: Self.output(.displayP3)) == nil)
    }

    /// Matrices and LUTs reach the kernel as S31.32 and U0.32.
    @Test func blobsCarryTheKernelsFixedPoint() {
        #expect(DrmColorBlob.s3132(1) == UInt64(1) << 32)
        #expect(DrmColorBlob.s3132(-0.5) == (UInt64(1) << 63) | (UInt64(1) << 31))
        #expect(DrmColorBlob.fixedPoint(DrmColorBlob.s3132(-0.25)) == -0.25)
        #expect(DrmColorBlob.matrixBytes(Array(repeating: 0, count: 12)).count == 96)
        #expect(
            DrmColorBlob.lutBytes([0, 0.5, 1]) == [0, 0, 0, 0] + [0, 0, 0, 128] + [
                255, 255, 255, 255,
            ] + [0, 0, 0, 0])
    }
}
