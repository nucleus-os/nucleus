internal import DmaBufLayout

struct DmabufPlaneLayout: Equatable, Sendable {
    let offset: UInt32
    let stride: UInt32
}

/// A validated plane and the byte its layout ends at, which the plane's buffer
/// must reach.
struct DmabufValidatedPlane: Equatable, Sendable {
    let layout: DmabufPlaneLayout
    let requiredEnd: UInt64
}

enum DmabufLayoutError: Error, Equatable {
    case incompletePlanes
    case unsupportedFormat
    case invalidDimensions
    case unsupportedFlags
    case invalidPlaneCount
    case zeroStride
    case undersizedStride
    case layoutOverflow
    case planeOutOfBounds
    case mixedModifiers
    case implicitModifier
}

/// Pure creation-time validation for the formats Bitmeadow advertises, each
/// plane at its own row size and height. Keeping this separate from FD
/// ownership makes all rejection paths deterministic and behavior-testable
/// without manufacturing kernel objects.
enum DmabufLayoutValidator {
    static func validate(
        width: Int32,
        height: Int32,
        format: UInt32,
        flags: UInt32,
        indexedPlanes: [Int: DmabufPlaneLayout]
    ) throws(DmabufLayoutError) -> [DmabufValidatedPlane] {
        let formats = DrmFourcc.planes(format)
        guard !formats.isEmpty else { throw .unsupportedFormat }
        guard width > 0, height > 0 else { throw .invalidDimensions }
        guard flags == 0 else { throw .unsupportedFlags }
        let count = indexedPlanes.count
        guard count > 0,
            (0..<count).allSatisfy({ indexedPlanes[$0] != nil })
        else { throw .incompletePlanes }
        // No advertised modifier adds planes of its own.
        guard count == formats.count else { throw .invalidPlaneCount }

        var validated: [DmabufValidatedPlane] = []
        for (index, planeFormat) in formats.enumerated() {
            let plane = indexedPlanes[index]!
            guard plane.stride != 0 else { throw .zeroStride }
            guard UInt64(plane.stride) >= planeFormat.rowBytes(width: UInt32(width)) else {
                throw .undersizedStride
            }
            let end = try checkedEnd(
                offset: UInt64(plane.offset),
                stride: UInt64(plane.stride),
                height: planeFormat.rows(height: UInt32(height)))
            validated.append(DmabufValidatedPlane(layout: plane, requiredEnd: end))
        }
        return validated
    }

    /// Checks a plane's layout against the size of the buffer behind it.
    /// `bufferSize` is nil when the descriptor cannot report a size, and the
    /// import then decides.
    static func validateExtent(
        _ plane: DmabufValidatedPlane,
        bufferSize: UInt64?
    ) throws(DmabufLayoutError) {
        guard let bufferSize else { return }
        guard UInt64(plane.layout.offset) < bufferSize,
            plane.requiredEnd <= bufferSize
        else { throw .planeOutOfBounds }
    }

    static func checkedEnd(
        offset: UInt64,
        stride: UInt64,
        height: UInt64
    ) throws(DmabufLayoutError) -> UInt64 {
        let requiredBytes = stride.multipliedReportingOverflow(by: height)
        guard !requiredBytes.overflow else { throw .layoutOverflow }
        let end = offset.addingReportingOverflow(requiredBytes.partialValue)
        guard !end.overflow else { throw .layoutOverflow }
        return end.partialValue
    }

    static func validateModifier(
        current: UInt64?,
        incoming: UInt64
    ) throws(DmabufLayoutError) {
        guard current == nil || current == incoming else {
            throw .mixedModifiers
        }
    }

    /// `DRM_FORMAT_MOD_INVALID`: the client names no layout and leaves it to
    /// the driver.
    static let implicitModifier: UInt64 = 0x00ff_ffff_ffff_ffff

    /// The buffer's explicit modifier. Every import names its layout, so a
    /// buffer whose planes carry `DRM_FORMAT_MOD_INVALID` is refused.
    static func explicitModifier(_ modifier: UInt64?) throws(DmabufLayoutError) -> UInt64 {
        guard let modifier, modifier != implicitModifier else { throw .implicitModifier }
        return modifier
    }
}
