// The kernel's per-plane color pipeline: a plane's `COLOR_PIPELINE` choices,
// each a chain of colorops, and the solver that programs one with a client
// buffer's conversion to its output, so the buffer scans out converted
// instead of composed.
//
// The planes use the upstream interface alone: colorop objects and their
// `TYPE`, `BYPASS`, `NEXT`, `CURVE_1D_TYPE`, `DATA`, `SIZE`, and `MULTIPLIER`
// properties, after `DRM_CLIENT_CAP_PLANE_COLOR_PIPELINE`. Where a plane
// cannot encode, NVIDIA's CRTC can (`NvidiaOutputCurve`).

import CompositorDrmC
internal import FrameExecution
import Glibc

/// One colorop of a pipeline, with the property ids a commit programs it by.
struct DrmColorop: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        /// A named 1D curve: the names it offers and their values, and the
        /// one it is set to.
        case curve(typeProperty: UInt32, types: [DrmEnumValue], current: String?)
        /// A 3×4 matrix in S31.32 sign-magnitude, row-major, the fourth
        /// column an offset.
        case matrix(dataProperty: UInt32)
        /// A 1D LUT of `size` entries over `0...1`, interpolated linearly.
        case lut(dataProperty: UInt32, size: Int)
        /// A scale, in S31.32 sign-magnitude.
        case multiplier(property: UInt32)
        /// A kind the solver does not program, such as a 3D LUT.
        case other
    }

    var id: UInt32
    var kind: Kind
    /// The `BYPASS` property; 0 for a colorop that is always active.
    var bypassProperty: UInt32

    var isBypassable: Bool { bypassProperty != 0 }

    /// The named curve an always-active curve colorop applies.
    var fixedCurve: DrmCurve? {
        guard !isBypassable, case .curve(_, _, let current?) = kind else { return nil }
        return DrmCurve(name: current)
    }
}

/// One `COLOR_PIPELINE` choice: the enum value that selects it, and its chain.
struct DrmColorPipeline: Sendable, Equatable {
    var value: UInt64
    var name: String
    var colorops: [DrmColorop]

    /// NVIDIA's planes convert floating-point buffers through chains of their
    /// own, without a table, and every other buffer through the rest.
    var isForFloat: Bool { name.hasPrefix("NVIDIA FP") }
}

/// A plane's color pipelines: its `COLOR_PIPELINE` property and the value
/// that bypasses them all.
struct DrmPlaneColorPipelines: Sendable, Equatable {
    var property: UInt32
    var bypassValue: UInt64
    var pipelines: [DrmColorPipeline]
    /// The CRTC takes a transfer function of its own after the planes.
    var hasOutputCurve = false
}

/// A curve the kernel names in `CURVE_1D_TYPE`.
enum DrmCurve: Sendable, Equatable {
    case sRGBEOTF
    case sRGBInverseEOTF
    /// SMPTE ST 2084, linear one at 80 cd/m², so 10000 cd/m² is 125.
    case pq125EOTF
    case pq125InverseEOTF
    case gamma22
    case gamma22Inverse

    init?(name: String) {
        switch name {
        case "sRGB EOTF": self = .sRGBEOTF
        case "sRGB Inverse EOTF": self = .sRGBInverseEOTF
        case "PQ 125 EOTF": self = .pq125EOTF
        case "PQ 125 Inverse EOTF": self = .pq125InverseEOTF
        case "Gamma 2.2": self = .gamma22
        case "Gamma 2.2 Inverse": self = .gamma22Inverse
        default: return nil
        }
    }

    var name: String {
        switch self {
        case .sRGBEOTF: "sRGB EOTF"
        case .sRGBInverseEOTF: "sRGB Inverse EOTF"
        case .pq125EOTF: "PQ 125 EOTF"
        case .pq125InverseEOTF: "PQ 125 Inverse EOTF"
        case .gamma22: "Gamma 2.2"
        case .gamma22Inverse: "Gamma 2.2 Inverse"
        }
    }

    var inverse: DrmCurve {
        switch self {
        case .sRGBEOTF: .sRGBInverseEOTF
        case .sRGBInverseEOTF: .sRGBEOTF
        case .pq125EOTF: .pq125InverseEOTF
        case .pq125InverseEOTF: .pq125EOTF
        case .gamma22: .gamma22Inverse
        case .gamma22Inverse: .gamma22
        }
    }

    func callAsFunction(_ x: Double) -> Double {
        let value = max(x, 0)
        switch self {
        case .sRGBEOTF:
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        case .sRGBInverseEOTF:
            return value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
        case .pq125EOTF:
            return Self.decodePQ(min(value, 1)) * 125
        case .pq125InverseEOTF:
            return Self.encodePQ(min(value / 125, 1))
        case .gamma22:
            return pow(value, 2.2)
        case .gamma22Inverse:
            return pow(value, 1 / 2.2)
        }
    }

    private static let m1 = 0.1593017578125
    private static let m2 = 78.84375
    private static let c1 = 0.8359375
    private static let c2 = 18.8515625
    private static let c3 = 18.6875

    private static func encodePQ(_ linear: Double) -> Double {
        let raised = pow(linear, m1)
        return pow((c1 + c2 * raised) / (1 + c3 * raised), m2)
    }

    private static func decodePQ(_ encoded: Double) -> Double {
        let root = pow(encoded, 1 / m2)
        return pow(max(root - c1, 0) / (c2 - c3 * root), 1 / m1)
    }
}

/// What one commit sets on a plane's colorops: the pipeline it selects and
/// each colorop's bypass and value.
struct DrmPlaneColorSolution: Sendable, Hashable {
    struct Setting: Sendable, Hashable {
        var colorop: UInt32
        var bypassProperty: UInt32
        /// nil bypasses the colorop.
        var program: Program?
    }

    enum Program: Sendable, Hashable {
        case curve(property: UInt32, value: UInt64)
        /// Row-major 3×4.
        case matrix(property: UInt32, values: [Double])
        /// Interleaved RGB, `0...1`.
        case lut(property: UInt32, entries: [Double])
        case multiplier(property: UInt32, value: Double)
    }

    /// Nil bypasses the plane's pipelines.
    var pipeline: UInt64?
    var settings: [Setting]
    /// What the plane decodes a YCbCr buffer by before the pipeline; nil
    /// where the buffer is not, or the pipeline decodes it.
    var decoding: DrmDecodingProperties.Setting? = nil
    /// What the CRTC encodes the plane's linear light with; nil where the
    /// plane encodes it.
    var outputCurve: NvidiaOutputCurve? = nil
    /// The conversion of a cursor over the plane, which blends in linear
    /// light before the output curve; nil where the cursor's own values reach
    /// the screen.
    var cursor: PlaneColorConversion? = nil
    /// The plane shows the display's own signal, converting nothing but to
    /// pass through the output curve.
    var showsSignal = false
}

enum DrmColorPipelineDiscovery {
    /// A plane's pipelines from its properties and each colorop's; nil when
    /// the plane has no `COLOR_PIPELINE`. Pure: `colorop` returns an
    /// object's properties.
    static func discover(
        plane: [DrmPropertyEntry], colorop: (UInt32) -> [DrmPropertyEntry]
    ) -> DrmPlaneColorPipelines? {
        guard let property = plane.first(where: { $0.name == "COLOR_PIPELINE" }) else {
            return nil
        }
        var bypassValue: UInt64 = 0
        var pipelines: [DrmColorPipeline] = []
        for choice in property.enums {
            if choice.name == "Bypass" {
                bypassValue = choice.value
                continue
            }
            var colorops: [DrmColorop] = []
            var next = UInt32(truncatingIfNeeded: choice.value)
            while next != 0, colorops.count < 64 {
                let entries = colorop(next)
                guard !entries.isEmpty else { break }
                var op = Self.colorop(id: next, entries)
                // NVIDIA 620 exposes its single-channel tone mapper as a
                // 1D LUT between the fixed PQ curves. Only G is used
                // (nvidia-drm-color-pipeline.h, tmo_lut). Keep it in the
                // chain for explicit bypass, never for RGB encoding.
                if choice.name == "NVIDIA Full" || choice.name == "NVIDIA FP Full",
                    case .lut = op.kind,
                    colorops.last(where: { $0.fixedCurve != nil })?.fixedCurve == .pq125InverseEOTF
                {
                    op.kind = .other
                }
                colorops.append(op)
                next = UInt32(
                    truncatingIfNeeded: entries.first { $0.name == "NEXT" }?.value ?? 0)
            }
            pipelines.append(
                DrmColorPipeline(value: choice.value, name: choice.name, colorops: colorops))
        }
        return DrmPlaneColorPipelines(
            property: property.id, bypassValue: bypassValue, pipelines: pipelines)
    }

    static func discover(fd: Int32, planeId: UInt32) -> DrmPlaneColorPipelines? {
        discover(
            plane: DrmProperties.enumerate(fd: fd, objectId: planeId, kind: .plane),
            colorop: { DrmProperties.enumerate(fd: fd, objectId: $0, kind: .colorop) })
    }

    private static func colorop(id: UInt32, _ entries: [DrmPropertyEntry]) -> DrmColorop {
        func entry(_ name: String) -> DrmPropertyEntry? { entries.first { $0.name == name } }
        let bypass = entry("BYPASS")?.id ?? 0
        let type = entry("TYPE").flatMap { type in
            type.enums.first { $0.value == type.value }?.name
        }
        let kind: DrmColorop.Kind
        switch type {
        case "1D Curve":
            if let curve = entry("CURVE_1D_TYPE") {
                kind = .curve(
                    typeProperty: curve.id, types: curve.enums,
                    current: curve.enums.first { $0.value == curve.value }?.name)
            } else {
                kind = .other
            }
        case "3x4 Matrix":
            kind = entry("DATA").map { .matrix(dataProperty: $0.id) } ?? .other
        case "1D LUT":
            if let data = entry("DATA"), let size = entry("SIZE"), size.value >= 2 {
                kind = .lut(dataProperty: data.id, size: Int(size.value))
            } else {
                kind = .other
            }
        case "Multiplier":
            kind = entry("MULTIPLIER").map { .multiplier(property: $0.id) } ?? .other
        default:
            kind = .other
        }
        return DrmColorop(id: id, kind: kind, bypassProperty: bypass)
    }
}

/// Maps a `PlaneColorConversion` onto a plane's pipelines: the decode onto
/// the per-channel colorops before a matrix colorop, the matrix onto that
/// colorop, and the encode onto the per-channel colorops after it, or onto
/// the CRTC's output curve.
enum DrmColorSolver {
    /// One per-channel stage: the function, and the named curve that is it
    /// exactly, if any.
    private struct Stage {
        var function: (Double, Int) -> Double
        var curve: DrmCurve?
    }

    static func solve(
        _ conversion: PlaneColorConversion, isFloat: Bool = false,
        on planes: DrmPlaneColorPipelines
    ) -> DrmPlaneColorSolution? {
        let decode = Stage(
            function: { value, channel in conversion.decode(value, channel: channel) },
            curve: conversion.decoding == .sRGB ? .sRGBEOTF : nil)
        let encode = Stage(
            function: { value, channel in conversion.encode(value, channel: channel) },
            curve: conversion.namedEncoding == .sRGB ? .sRGBInverseEOTF : nil)
        // Such a CRTC always encodes. NVIDIA's planes could encode for HDR,
        // but a tint has stayed after a program that did.
        if planes.hasOutputCurve {
            return split(conversion, decode, isFloat: isFloat, on: planes)
        }
        // A plane need not clip.
        guard conversion.staysInUnitCube else { return nil }
        for pipeline in planes.pipelines {
            let colorops = pipeline.colorops
            for (index, colorop) in colorops.enumerated() {
                guard case .matrix(let data) = colorop.kind,
                    let before = segment(colorops[..<index], decode),
                    let after = segment(colorops[(index + 1)...], encode)
                else { continue }
                return DrmPlaneColorSolution(
                    pipeline: pipeline.value,
                    settings: before + [matrix(conversion, colorop, data)] + after)
            }
        }
        return nil
    }

    /// The plane decodes and converts, and the CRTC clips and encodes. The
    /// output curve depends on the output alone, so every buffer and
    /// composition converted for it commits the same one.
    private static func split(
        _ conversion: PlaneColorConversion, _ decode: Stage, isFloat: Bool,
        on planes: DrmPlaneColorPipelines
    ) -> DrmPlaneColorSolution? {
        // Linear one is the reference white throughout, so the cursor, whose
        // eight bits end there, keeps them all. A table holds no more than
        // one, and a multiplier after it brings what is brighter back.
        let range = exp2(max(log2(conversion.decodedPeak).rounded(.up), 0))
        for pipeline in planes.pipelines where pipeline.isForFloat == isFloat {
            let colorops = pipeline.colorops
            // Fixed curves around the matrix would need a table to undo them.
            guard colorops.allSatisfy(\.isBypassable) else { continue }
            for (index, colorop) in colorops.enumerated() {
                guard case .matrix(let data) = colorop.kind else { continue }
                let before: [DrmPlaneColorSolution.Setting]
                let scale: Double
                if isFloat {
                    guard index == 0, let linear = conversion.linearScale else { continue }
                    (before, scale) = ([], linear)
                } else {
                    guard let decoded = segment(colorops[..<index], decode, range: range) else {
                        continue
                    }
                    (before, scale) = (decoded, 1)
                }
                let after = colorops[(index + 1)...].map {
                    DrmPlaneColorSolution.Setting(
                        colorop: $0.id, bypassProperty: $0.bypassProperty, program: nil)
                }
                return DrmPlaneColorSolution(
                    pipeline: pipeline.value,
                    settings: before + [matrix(conversion, colorop, data, scale: scale)] + after,
                    outputCurve: NvidiaOutputCurve(peak: conversion.signalPeak) {
                        conversion.encode($0, channel: $1)
                    })
            }
        }
        return nil
    }

    /// The plane program that shows a buffer holding `pipeline`'s signal
    /// through its output curve, with the cursor's conversion; nil where the
    /// output has no use for a curve, because sRGB does not convert through
    /// it.
    static func signal(
        of pipeline: OutputColorPipeline, on planes: DrmPlaneColorPipelines
    ) -> DrmPlaneColorSolution? {
        guard let conversion = PlaneColorConversion(signalOf: pipeline),
            let cursor = PlaneColorConversion(from: .sRGB, to: pipeline),
            var solution = solve(conversion, on: planes), solution.outputCurve != nil
        else { return nil }
        solution.cursor = cursor
        solution.showsSignal = true
        return solution
    }

    private static func matrix(
        _ conversion: PlaneColorConversion, _ colorop: DrmColorop, _ data: UInt32,
        scale: Double = 1
    ) -> DrmPlaneColorSolution.Setting {
        var values: [Double] = []
        for row in 0..<3 {
            values += conversion.matrix[row * 3..<row * 3 + 3].map { $0 * scale }
            values.append(0)
        }
        return .init(
            colorop: colorop.id, bypassProperty: colorop.bypassProperty,
            program: .matrix(property: data, values: values))
    }

    /// The settings that make `colorops`, applied in order, compute
    /// `stage`, whose results reach `range`; nil when they cannot.
    private static func segment(
        _ colorops: ArraySlice<DrmColorop>, _ stage: Stage, range: Double = 1
    ) -> [DrmPlaneColorSolution.Setting]? {
        // Every colorop the segment holds is either bypassed or a fixed curve.
        guard colorops.allSatisfy({ $0.isBypassable || $0.fixedCurve != nil }) else { return nil }
        let bypassed = colorops.map {
            DrmPlaneColorSolution.Setting(
                colorop: $0.id, bypassProperty: $0.bypassProperty, program: nil)
        }
        let fixed = colorops.contains { !$0.isBypassable }
        // A curve colorop that is the stage, with nothing fixed around it.
        if !fixed, range == 1, let curve = stage.curve {
            for (offset, colorop) in colorops.enumerated() {
                guard case .curve(let property, let types, _) = colorop.kind,
                    let value = types.first(where: { $0.name == curve.name })?.value
                else { continue }
                var settings = bypassed
                settings[offset].program = .curve(property: property, value: value)
                return settings
            }
        }
        // The segment's one LUT, computed through the fixed curves around it.
        guard
            let offset = colorops.firstIndex(where: {
                if case .lut = $0.kind { return true }
                return false
            }).map({ $0 - colorops.startIndex }),
            case .lut(let property, let size) = colorops[colorops.startIndex + offset].kind
        else { return nil }
        let before = colorops.prefix(offset).compactMap(\.fixedCurve)
        let after = colorops.dropFirst(offset + 1).compactMap(\.fixedCurve)
        var entries: [Double] = []
        entries.reserveCapacity(size * 3)
        for index in 0..<size {
            let position = Double(index) / Double(size - 1)
            // What reaches the LUT at `position`, undone back to the
            // segment's input.
            let input = before.reversed().reduce(position) { $1.inverse($0) }
            for channel in 0..<3 {
                let target = stage.function(input, channel) / range
                let value = after.reversed().reduce(target) { $1.inverse($0) }
                entries.append(min(max(value, 0), 1))
            }
        }
        var settings = bypassed
        settings[offset].program = .lut(property: property, entries: entries)
        guard range > 1 else { return settings }
        for (index, colorop) in colorops.enumerated().dropFirst(offset + 1) {
            guard case .multiplier(let property) = colorop.kind else { continue }
            settings[index].program = .multiplier(property: property, value: range)
            return settings
        }
        return nil
    }
}

/// A programmed pipeline evaluated as the kernel defines its colorops, with
/// its matrices and LUTs at the precision their blobs carry.
enum DrmColorPipelineReference {
    static func evaluate(
        _ solution: DrmPlaneColorSolution, on planes: DrmPlaneColorPipelines,
        _ color: SIMD3<Double>
    ) -> SIMD3<Double>? {
        guard let pipeline = planes.pipelines.first(where: { $0.value == solution.pipeline })
        else { return nil }
        var value = color
        for colorop in pipeline.colorops {
            let setting = solution.settings.first { $0.colorop == colorop.id }
            if colorop.isBypassable, setting?.program == nil { continue }
            switch (colorop.kind, setting?.program) {
            case (.curve(_, let types, _), .curve(_, let selected)?):
                guard let name = types.first(where: { $0.value == selected })?.name,
                    let curve = DrmCurve(name: name)
                else { return nil }
                value = SIMD3(curve(value.x), curve(value.y), curve(value.z))
            case (.curve, nil):
                guard let curve = colorop.fixedCurve else { return nil }
                value = SIMD3(curve(value.x), curve(value.y), curve(value.z))
            case (.matrix, .matrix(_, let values)?):
                let m = values.map { DrmColorBlob.fixedPoint(DrmColorBlob.s3132($0)) }
                value = SIMD3(
                    m[0] * value.x + m[1] * value.y + m[2] * value.z + m[3],
                    m[4] * value.x + m[5] * value.y + m[6] * value.z + m[7],
                    m[8] * value.x + m[9] * value.y + m[10] * value.z + m[11])
            case (.lut(_, let size), .lut(_, let entries)?):
                let table = entries.map { Double(DrmColorBlob.u032($0)) / Double(UInt32.max) }
                func sample(_ x: Double, _ channel: Int) -> Double {
                    let position = min(max(x, 0), 1) * Double(size - 1)
                    let lower = min(Int(position), size - 2)
                    let fraction = position - Double(lower)
                    return table[lower * 3 + channel] * (1 - fraction)
                        + table[(lower + 1) * 3 + channel] * fraction
                }
                value = SIMD3(sample(value.x, 0), sample(value.y, 1), sample(value.z, 2))
            case (.multiplier, .multiplier(_, let factor)?):
                value *= DrmColorBlob.fixedPoint(DrmColorBlob.s3132(factor))
            default:
                return nil
            }
        }
        if let curve = solution.outputCurve {
            return SIMD3(
                curve.link(value.x, channel: 0), curve.link(value.y, channel: 1),
                curve.link(value.z, channel: 2)) / 1023
        }
        return value
    }
}

/// The blobs and fixed-point values colorops take.
enum DrmColorBlob {
    /// S31.32 sign-magnitude.
    static func s3132(_ value: Double) -> UInt64 {
        let magnitude = UInt64(min((abs(value) * 4_294_967_296).rounded(), Double(Int64.max)))
        return value < 0 ? magnitude | (1 << 63) : magnitude
    }

    static func fixedPoint(_ value: UInt64) -> Double {
        let magnitude = Double(value & ~(1 << 63)) / 4_294_967_296
        return value & (1 << 63) != 0 ? -magnitude : magnitude
    }

    /// U0.32, `0...1`.
    static func u032(_ value: Double) -> UInt32 {
        UInt32((min(max(value, 0), 1) * Double(UInt32.max)).rounded())
    }

    /// The bytes of `struct drm_color_ctm_3x4`.
    static func matrixBytes(_ values: [Double]) -> [UInt8] {
        values.flatMap { value in
            withUnsafeBytes(of: s3132(value).littleEndian) { unsafe Array($0) }
        }
    }

    /// The bytes of an array of `struct drm_color_lut32`.
    static func lutBytes(_ entries: [Double]) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(entries.count / 3 * 16)
        for index in stride(from: 0, to: entries.count, by: 3) {
            for word in [
                u032(entries[index]), u032(entries[index + 1]), u032(entries[index + 2]), 0,
            ] {
                withUnsafeBytes(of: word.littleEndian) { unsafe bytes += $0 }
            }
        }
        return bytes
    }
}

/// The blobs one output's current plane-color solution commits with, made
/// once per solution. The kernel keeps a blob a committed state uses alive
/// after its creator destroys it, so replacing a solution destroys the last
/// one's at once.
final class DrmPlaneColorBlobs {
    private let fd: Int32
    private(set) var solution: DrmPlaneColorSolution?
    private var blobs: [UInt32: UInt32] = [:]
    /// The output curve's table, which outlives the solutions that share it.
    private var outputCurve: (curve: NvidiaOutputCurve, blob: UInt32)?

    init(fd: Int32) { self.fd = fd }

    deinit { release() }

    /// Destroy every blob made; the next commit makes them again.
    func release() {
        releaseSolution()
        if let outputCurve { _ = drmModeDestroyPropertyBlob(fd, outputCurve.blob) }
        outputCurve = nil
    }

    private func releaseSolution() {
        for blob in blobs.values { _ = drmModeDestroyPropertyBlob(fd, blob) }
        blobs = [:]
        solution = nil
    }

    /// The blob of `curve`'s table; nil when the kernel refuses it.
    func blob(for curve: NvidiaOutputCurve) -> UInt32? {
        if let outputCurve, outputCurve.curve == curve { return outputCurve.blob }
        var blob: UInt32 = 0
        let result = curve.bytes.withUnsafeBytes {
            unsafe drmModeCreatePropertyBlob(fd, $0.baseAddress, $0.count, &blob)
        }
        guard result == 0 else { return nil }
        if let outputCurve { _ = drmModeDestroyPropertyBlob(fd, outputCurve.blob) }
        outputCurve = (curve, blob)
        return blob
    }

    /// The blob of each matrix and LUT colorop `solution` programs, keyed by
    /// colorop; nil when the kernel refuses one.
    func blobs(for solution: DrmPlaneColorSolution) -> [UInt32: UInt32]? {
        if self.solution == solution { return blobs }
        releaseSolution()
        var made: [UInt32: UInt32] = [:]
        for setting in solution.settings {
            let bytes: [UInt8]
            switch setting.program {
            case .matrix(_, let values)?: bytes = DrmColorBlob.matrixBytes(values)
            case .lut(_, let entries)?: bytes = DrmColorBlob.lutBytes(entries)
            default: continue
            }
            var blob: UInt32 = 0
            let result = bytes.withUnsafeBytes {
                unsafe drmModeCreatePropertyBlob(fd, $0.baseAddress, $0.count, &blob)
            }
            guard result == 0 else {
                for made in made.values { _ = drmModeDestroyPropertyBlob(fd, made) }
                return nil
            }
            made[setting.colorop] = blob
        }
        self.solution = solution
        blobs = made
        return made
    }
}

extension DrmPlaneColorPipelines {
    /// Program `plane` with `solution`, or bypass its pipelines when it is nil
    /// or selects none. What decodes the buffer before them is not theirs.
    /// Returns false when a blob could not be made.
    func add(
        _ solution: DrmPlaneColorSolution?, blobs: DrmPlaneColorBlobs, plane: UInt32,
        into builder: inout AtomicRequestBuilder
    ) -> Bool {
        guard let solution, let pipeline = solution.pipeline else {
            builder.add(
                objectId: plane, propertyId: property, value: bypassValue,
                label: "plane.COLOR_PIPELINE")
            return true
        }
        guard let made = blobs.blobs(for: solution) else { return false }
        builder.add(
            objectId: plane, propertyId: property, value: pipeline,
            label: "plane.COLOR_PIPELINE")
        for setting in solution.settings {
            if setting.bypassProperty != 0 {
                builder.add(
                    objectId: setting.colorop, propertyId: setting.bypassProperty,
                    value: setting.program == nil ? 1 : 0, label: "colorop.BYPASS")
            }
            switch setting.program {
            case .curve(let property, let value)?:
                builder.add(
                    objectId: setting.colorop, propertyId: property, value: value,
                    label: "colorop.CURVE_1D_TYPE")
            case .matrix(let property, _)?, .lut(let property, _)?:
                builder.add(
                    objectId: setting.colorop, propertyId: property,
                    value: UInt64(made[setting.colorop] ?? 0), label: "colorop.DATA")
            case .multiplier(let property, let value)?:
                builder.add(
                    objectId: setting.colorop, propertyId: property,
                    value: DrmColorBlob.s3132(value), label: "colorop.MULTIPLIER")
            case nil:
                break
            }
        }
        return true
    }
}
