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
    @Test func whatOnlyTheShaderDoesStaysComposed() {
        #expect(PlaneColorConversion(from: Self.displayP3Client, to: Self.output(.sRGB)) == nil)
        #expect(PlaneColorConversion(from: Self.displayP3Client, to: Self.output(.bt2020)) == nil)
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
