// Swift scanout format/modifier model + intersection.
//
// `FormatModifiers`/`FormatSet` record every format and modifier a KMS plane
// lists in `IN_FORMATS`. `collectPlaneFormats` reads them through the
// noncopyable result owners; `selectScanoutFormat` intersects the primary
// plane's layouts with the renderer's render-target layouts into the explicit
// modifier list an output allocates from. No buffer is allocated with the
// driver's implicit choice.

import BinaryParsing
import NucleusCompositorDrmC

// MARK: - fourcc constants

/// `DRM_FORMAT_MOD_INVALID` — the implicit-modifier sentinel.
let drmFormatModInvalid: UInt64 = 0x00ff_ffff_ffff_ffff
/// `DRM_FORMAT_MOD_LINEAR` — row-major memory, the only layout the CPU writes.
let drmFormatModLinear: UInt64 = 0

private func fourcc(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) -> UInt32 {
    UInt32(a) | (UInt32(b) << 8) | (UInt32(c) << 16) | (UInt32(d) << 24)
}

let drmFormatXRGB8888 = fourcc(0x58, 0x52, 0x32, 0x34)  // 'X','R','2','4'
let drmFormatXBGR8888 = fourcc(0x58, 0x42, 0x32, 0x34)  // 'X','B','2','4'
let drmFormatARGB8888 = fourcc(0x41, 0x52, 0x32, 0x34)  // 'A','R','2','4' (cursor plane)
let drmFormatABGR2101010 = fourcc(0x41, 0x42, 0x33, 0x30)  // 'A','B','3','0'

/// The bits per color component of a format an output's buffers take.
func drmBitsPerComponent(_ format: UInt32) -> Int {
    switch format {
    case drmFormatABGR2101010, fourcc(0x58, 0x42, 0x33, 0x30), fourcc(0x41, 0x52, 0x33, 0x30),
        fourcc(0x58, 0x52, 0x33, 0x30):
        10
    case fourcc(0x41, 0x42, 0x34, 0x48), fourcc(0x58, 0x42, 0x34, 0x48):
        16
    default:
        8
    }
}

/// A fourcc's four characters, as DRM tools print it.
func drmFourccName(_ format: UInt32) -> String {
    String(
        decoding: (0..<4).map { UInt8(truncatingIfNeeded: format >> ($0 * 8)) }, as: UTF8.self)
}

// MARK: - Format capability records

/// The modifiers a plane lists for one fourcc, in listing order, and whether
/// it also takes the format without a modifier.
struct FormatModifiers: Sendable, Equatable {
    var implicit = false
    var modifiers: [UInt64] = []

    mutating func add(_ modifier: UInt64) {
        if modifier == drmFormatModInvalid {
            implicit = true
        } else if !modifiers.contains(modifier) {
            modifiers.append(modifier)
        }
    }

    func contains(_ modifier: UInt64) -> Bool {
        modifier == drmFormatModInvalid ? implicit : modifiers.contains(modifier)
    }
}

/// Every format and modifier one plane, or one device, takes.
struct FormatSet: Sendable, Equatable {
    private(set) var formats: [UInt32: FormatModifiers] = [:]

    init() {}

    /// A set holding each `(format, modifier)` pair.
    init(_ pairs: [(UInt32, UInt64)]) {
        for (format, modifier) in pairs { add(format, modifier) }
    }

    func get(_ format: UInt32) -> FormatModifiers? { formats[format] }

    mutating func add(_ format: UInt32, _ modifier: UInt64) {
        formats[format, default: FormatModifiers()].add(modifier)
    }

    func supportsFormatModifier(_ format: UInt32, _ modifier: UInt64) -> Bool {
        formats[format]?.contains(modifier) ?? false
    }
}

extension FormatSet: CustomStringConvertible {
    var description: String {
        let entries = formats.keys.sorted().map { format in
            let layouts = formats[format]!
            var names = layouts.modifiers.map { "0x" + String($0, radix: 16) }
            if layouts.implicit { names.append("implicit") }
            return "\(drmFourccName(format)) [\(names.joined(separator: " "))]"
        }
        return entries.isEmpty ? "none" : entries.joined(separator: ", ")
    }
}

// MARK: - Scanout choice

/// The format and explicit modifiers an output's scanout slots allocate from:
/// layouts its primary plane scans out and the renderer draws into.
struct ScanoutFormat: Sendable, Equatable {
    var format: UInt32
    /// The layouts the scanout buffer allocates from.
    var modifiers: [UInt64]
    /// For a plane on another device, the layouts of the GPU's own image the
    /// renderer draws into before copying the frame into the scanout buffer;
    /// empty when it draws into the scanout buffer.
    var copySourceModifiers: [UInt64] = []
}

/// No preferred format has a modifier both the primary plane and the renderer
/// take. Lists every set, so the log names what each side offered.
struct ScanoutFormatUnavailable: Error, Equatable, CustomStringConvertible {
    let plane: FormatSet
    let renderTarget: FormatSet
    var copyDestination: FormatSet? = nil

    var description: String {
        "no scanout layout is shared: primary plane takes \(plane); "
            + "renderer draws into \(renderTarget)"
            + (copyDestination.map { " and copies into \($0)" } ?? "")
    }
}

/// The scanout formats in preference order for a link carrying
/// `linkBitsPerComponent`: ten bits per channel first when the link carries
/// them, so the final pass's dither works on a finer step; eight otherwise,
/// since a deeper buffer than the link would only be truncated. HDR10 takes
/// ten bits only: PQ spreads the display's whole range over the code values,
/// and eight bits band visibly.
func scanoutFormatPreference(linkBitsPerComponent: Int, hdr: Bool = false) -> [UInt32] {
    if hdr { return [drmFormatABGR2101010] }
    return linkBitsPerComponent >= 10
        ? [drmFormatABGR2101010, drmFormatXRGB8888]
        : [drmFormatXRGB8888, drmFormatABGR2101010]
}

/// Choose the first preferred format whose explicit modifiers the primary
/// plane and the renderer share, keeping the plane's listing order.
///
/// A plane on another device than the GPU, given with the layouts the GPU
/// copies into as `copyDestination`, scans out linear: no other layout means
/// the same thing to both devices. The GPU draws into its own image, in any
/// layout it renders, and copies each frame into the linear buffer: one copy
/// across the bus, rather than every draw.
func selectScanoutFormat(
    plane: FormatSet,
    renderTarget: FormatSet,
    copyDestination: FormatSet? = nil,
    linkBitsPerComponent: Int = 8,
    hdr: Bool = false
) throws(ScanoutFormatUnavailable) -> ScanoutFormat {
    for format in scanoutFormatPreference(linkBitsPerComponent: linkBitsPerComponent, hdr: hdr) {
        guard let planeModifiers = plane.get(format),
            let renderModifiers = renderTarget.get(format),
            !renderModifiers.modifiers.isEmpty
        else { continue }
        guard let copyDestination else {
            let shared = planeModifiers.modifiers.filter { renderModifiers.contains($0) }
            if !shared.isEmpty {
                return ScanoutFormat(format: format, modifiers: shared)
            }
            continue
        }
        if planeModifiers.contains(drmFormatModLinear),
            copyDestination.get(format)?.contains(drmFormatModLinear) == true
        {
            return ScanoutFormat(
                format: format, modifiers: [drmFormatModLinear],
                copySourceModifiers: renderModifiers.modifiers)
        }
    }
    throw ScanoutFormatUnavailable(
        plane: plane, renderTarget: renderTarget, copyDestination: copyDestination)
}

/// Whether a cursor plane scans out the linear ARGB8888 buffer the CPU writes.
func cursorPlaneTakesLinearARGB8888(_ formats: FormatSet) -> Bool {
    formats.get(drmFormatARGB8888)?.modifiers.contains(drmFormatModLinear) ?? false
}

// MARK: - IN_FORMATS blob parsing + plane collection

/// One (format, modifier) pair decoded from an IN_FORMATS blob.
struct FormatModifierPair: Sendable, Equatable {
    var format: UInt32
    var modifier: UInt64
}

/// Parse a KMS `IN_FORMATS` property blob into its (format, modifier) pairs.
/// Pure — the blob layout (`drm_format_modifier_blob` header + format array +
/// modifier-bitmask table) decoded from raw bytes, mirroring `collectPlaneFormats`.
func parseInFormatsBlob(_ bytes: [UInt8]) -> [FormatModifierPair] {
    (try? bytes.withParserSpan { input in
        // Header: version(u32) flags(u32) count_formats(u32) formats_offset(u32)
        //         count_modifiers(u32) modifiers_offset(u32) = 24 bytes.
        _ = try UInt32(parsingLittleEndian: &input)
        _ = try UInt32(parsingLittleEndian: &input)
        let countFormats = try UInt32(parsingLittleEndian: &input)
        let formatsOffset = try UInt32(parsingLittleEndian: &input)
        let countModifiers = try UInt32(parsingLittleEndian: &input)
        let modifiersOffset = try UInt32(parsingLittleEndian: &input)

        var formatsInput = try input.seeking(toAbsoluteOffset: formatsOffset)
        formatsInput = try formatsInput.extract(objectStride: 4, objectCount: countFormats)
        var formats: [UInt32] = []
        formats.reserveCapacity(Int(countFormats))
        for _ in 0..<countFormats {
            formats.append(try UInt32(parsingLittleEndian: &formatsInput))
        }

        var modifiersInput = try input.seeking(toAbsoluteOffset: modifiersOffset)
        modifiersInput = try modifiersInput.extract(objectStride: 24, objectCount: countModifiers)
        var pairs: [FormatModifierPair] = []
        for _ in 0..<countModifiers {
            // drm_format_modifier: formats(u64) offset(u32) pad(u32) modifier(u64).
            let formatsMask = try UInt64(parsingLittleEndian: &modifiersInput)
            let bitOffset = try UInt32(parsingLittleEndian: &modifiersInput)
            _ = try UInt32(parsingLittleEndian: &modifiersInput)
            let modifier = try UInt64(parsingLittleEndian: &modifiersInput)
            for bit in 0..<64 where (formatsMask & (UInt64(1) << bit)) != 0 {
                let (formatIndex, overflow) = bitOffset.addingReportingOverflow(UInt32(bit))
                guard !overflow, formatIndex < countFormats else { continue }
                pairs.append(
                    FormatModifierPair(format: formats[Int(formatIndex)], modifier: modifier))
            }
        }
        return pairs
    }) ?? []
}

/// Collect a plane's advertised formats and IN_FORMATS modifiers into a `FormatSet`.
func collectPlaneFormats(fd: Int32, planeId: UInt32) -> FormatSet {
    var formats = FormatSet()

    guard let plane = DrmPlane(fd: fd, planeId: planeId) else { return formats }
    for format in plane.formats {
        formats.add(format, drmFormatModInvalid)
    }

    let blobId =
        DrmProperties.findValue(fd: fd, objectId: planeId, kind: .plane, name: "IN_FORMATS") ?? 0
    guard blobId != 0,
        let blob = DrmPropertyBlob(fd: fd, blobId: UInt32(truncatingIfNeeded: blobId))
    else {
        return formats
    }
    for pair in parseInFormatsBlob(blob.bytes) {
        formats.add(pair.format, pair.modifier)
    }
    return formats
}
