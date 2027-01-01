internal import DmaBufLayout
import Foundation
import Renderer
import Testing

@testable import CompositorWaylandRuntime

@Suite struct DmabufLayoutValidatorTests {
    private static let valid = [0: DmabufPlaneLayout(offset: 0, stride: 64)]

    @Test func validPackedLayoutIsAccepted() throws {
        let planes = try DmabufLayoutValidator.validate(
            width: 16, height: 8, format: DrmFourcc.xrgb8888, flags: 0, indexedPlanes: Self.valid)
        #expect(
            planes == [
                DmabufValidatedPlane(
                    layout: DmabufPlaneLayout(offset: 0, stride: 64), requiredEnd: 512)
            ])
    }

    @Test func everyAdvertisedFormatRequiresItsOwnRowSize() throws {
        for format in DrmFourcc.dmaBufFormats {
            // The bytes of each plane's rows, and how many there are.
            let rows: [(stride: UInt32, count: UInt64)] =
                switch format {
                case DrmFourcc.abgr16161616f: [(128, 2)]
                case DrmFourcc.nv12: [(16, 2), (16, 1)]
                case DrmFourcc.p010: [(32, 2), (32, 1)]
                default: [(64, 2)]
                }
            var layout: [Int: DmabufPlaneLayout] = [:]
            for (index, plane) in rows.enumerated() {
                layout[index] = DmabufPlaneLayout(offset: 0, stride: plane.stride)
            }
            #expect(
                try DmabufLayoutValidator.validate(
                    width: 16, height: 2, format: format, flags: 0, indexedPlanes: layout
                ).map(\.requiredEnd) == rows.map { UInt64($0.stride) * $0.count })
            for (index, plane) in rows.enumerated() {
                var short = layout
                short[index] = DmabufPlaneLayout(offset: 0, stride: plane.stride - 1)
                #expect(throws: DmabufLayoutError.undersizedStride) {
                    try DmabufLayoutValidator.validate(
                        width: 16, height: 2, format: format, flags: 0, indexedPlanes: short)
                }
            }
        }
        // A half-float buffer at an 8-bit stride would let the renderer sample
        // past its memory.
        #expect(throws: DmabufLayoutError.undersizedStride) {
            try DmabufLayoutValidator.validate(
                width: 16, height: 2, format: DrmFourcc.abgr16161616f, flags: 0,
                indexedPlanes: [0: DmabufPlaneLayout(offset: 0, stride: 64)])
        }
    }

    @Test func aFormatOutsideTheTableIsRejected() {
        #expect(throws: DmabufLayoutError.unsupportedFormat) {
            try DmabufLayoutValidator.validate(
                width: 16, height: 8, format: 0x3132_564e /* NV21 */, flags: 0,
                indexedPlanes: Self.valid)
        }
    }

    /// The last pixel of an odd width or height has a chroma sample of its
    /// own, so the chroma plane rounds up.
    @Test func anOddSizeRoundsTheChromaPlaneUp() throws {
        let planes = try DmabufLayoutValidator.validate(
            width: 15, height: 3, format: DrmFourcc.nv12, flags: 0,
            indexedPlanes: [
                0: DmabufPlaneLayout(offset: 0, stride: 16),
                1: DmabufPlaneLayout(offset: 48, stride: 16),
            ])
        #expect(planes.map(\.requiredEnd) == [48, 80])
        #expect(throws: DmabufLayoutError.planeOutOfBounds) {
            try DmabufLayoutValidator.validateExtent(planes[1], bufferSize: 79)
        }
        #expect(throws: DmabufLayoutError.undersizedStride) {
            try DmabufLayoutValidator.validate(
                width: 15, height: 3, format: DrmFourcc.nv12, flags: 0,
                indexedPlanes: [
                    0: DmabufPlaneLayout(offset: 0, stride: 16),
                    1: DmabufPlaneLayout(offset: 48, stride: 15),
                ])
        }
    }

    @Test func aBufferMustNameAnExplicitModifier() throws {
        #expect(try DmabufLayoutValidator.explicitModifier(0) == 0)
        #expect(try DmabufLayoutValidator.explicitModifier(0x0300_0000_0000_0010) != 0)
        #expect(throws: DmabufLayoutError.implicitModifier) {
            try DmabufLayoutValidator.explicitModifier(DmabufLayoutValidator.implicitModifier)
        }
        #expect(throws: DmabufLayoutError.implicitModifier) {
            try DmabufLayoutValidator.explicitModifier(nil)
        }
    }

    @Test func aPlaneMustFitTheBufferBehindIt() throws {
        let plane = DmabufValidatedPlane(
            layout: DmabufPlaneLayout(offset: 64, stride: 64), requiredEnd: 576)
        try DmabufLayoutValidator.validateExtent(plane, bufferSize: 576)
        try DmabufLayoutValidator.validateExtent(plane, bufferSize: nil)
        #expect(throws: DmabufLayoutError.planeOutOfBounds) {
            try DmabufLayoutValidator.validateExtent(plane, bufferSize: 575)
        }
        #expect(throws: DmabufLayoutError.planeOutOfBounds) {
            try DmabufLayoutValidator.validateExtent(
                DmabufValidatedPlane(
                    layout: DmabufPlaneLayout(offset: 64, stride: 0), requiredEnd: 64),
                bufferSize: 64)
        }
    }

    @Test func gapsAndExcessPlanesAreRejected() {
        #expect(throws: DmabufLayoutError.incompletePlanes) {
            try DmabufLayoutValidator.validate(
                width: 4, height: 4, format: DrmFourcc.xrgb8888, flags: 0,
                indexedPlanes: [1: DmabufPlaneLayout(offset: 0, stride: 16)])
        }
        #expect(throws: DmabufLayoutError.invalidPlaneCount) {
            try DmabufLayoutValidator.validate(
                width: 4, height: 4, format: DrmFourcc.xrgb8888, flags: 0,
                indexedPlanes: [
                    0: DmabufPlaneLayout(offset: 0, stride: 16),
                    1: DmabufPlaneLayout(offset: 0, stride: 16),
                ])
        }
        #expect(throws: DmabufLayoutError.invalidPlaneCount) {
            try DmabufLayoutValidator.validate(
                width: 4, height: 4, format: DrmFourcc.nv12, flags: 0, indexedPlanes: Self.valid)
        }
        #expect(throws: DmabufLayoutError.incompletePlanes) {
            try DmabufLayoutValidator.validate(
                width: 4, height: 4, format: DrmFourcc.p010, flags: 0,
                indexedPlanes: [
                    0: DmabufPlaneLayout(offset: 0, stride: 16),
                    2: DmabufPlaneLayout(offset: 0, stride: 16),
                ])
        }
        #expect(throws: DmabufLayoutError.zeroStride) {
            try DmabufLayoutValidator.validate(
                width: 4, height: 4, format: DrmFourcc.nv12, flags: 0,
                indexedPlanes: [
                    0: DmabufPlaneLayout(offset: 0, stride: 16),
                    1: DmabufPlaneLayout(offset: 0, stride: 0),
                ])
        }
    }

    @Test func dimensionsFlagsAndStrideAreValidated() {
        #expect(throws: DmabufLayoutError.invalidDimensions) {
            try DmabufLayoutValidator.validate(
                width: 0, height: 4, format: DrmFourcc.xrgb8888, flags: 0, indexedPlanes: Self.valid
            )
        }
        #expect(throws: DmabufLayoutError.unsupportedFlags) {
            try DmabufLayoutValidator.validate(
                width: 4, height: 4, format: DrmFourcc.xrgb8888, flags: 1, indexedPlanes: Self.valid
            )
        }
        #expect(throws: DmabufLayoutError.zeroStride) {
            try DmabufLayoutValidator.validate(
                width: 4, height: 4, format: DrmFourcc.xrgb8888, flags: 0,
                indexedPlanes: [0: DmabufPlaneLayout(offset: 0, stride: 0)])
        }
        #expect(throws: DmabufLayoutError.undersizedStride) {
            try DmabufLayoutValidator.validate(
                width: 17, height: 4, format: DrmFourcc.xrgb8888, flags: 0,
                indexedPlanes: Self.valid)
        }
    }

    @Test func offsetPlusPlaneBytesCannotOverflow() {
        #expect(throws: DmabufLayoutError.layoutOverflow) {
            try DmabufLayoutValidator.checkedEnd(
                offset: 1, stride: UInt64.max, height: 2)
        }
        #expect(throws: DmabufLayoutError.layoutOverflow) {
            try DmabufLayoutValidator.checkedEnd(
                offset: UInt64.max, stride: 1, height: 1)
        }
    }

    @Test func allPlanesMustUseOneModifier() throws {
        try DmabufLayoutValidator.validateModifier(current: nil, incoming: 3)
        try DmabufLayoutValidator.validateModifier(current: 3, incoming: 3)
        #expect(throws: DmabufLayoutError.mixedModifiers) {
            try DmabufLayoutValidator.validateModifier(
                current: 3, incoming: 4)
        }
    }

    @Test func checkedLayoutArithmeticMatchesBoundedIntegerProperties() {
        var random = DmabufRandom(seed: dmabufPropertySeed())
        for _ in 0..<4_096 {
            let offset = random.next()
            let stride = random.next()
            let height = random.next()
            let product = stride.multipliedReportingOverflow(by: height)
            let expected =
                product.overflow
                ? nil
                : offset.addingReportingOverflow(product.partialValue)
            let shouldOverflow = product.overflow || expected?.overflow == true
            do {
                let end = try DmabufLayoutValidator.checkedEnd(
                    offset: offset,
                    stride: stride,
                    height: height)
                #expect(!shouldOverflow)
                #expect(end == expected?.partialValue)
            } catch {
                #expect(error == .layoutOverflow)
                #expect(shouldOverflow)
            }
        }
    }
}

private func dmabufPropertySeed() -> UInt64 {
    guard let value = ProcessInfo.processInfo.environment["BITMEADOW_TEST_SEED"]
    else { return 0x444d_4142_5546_4c59 }
    let digits = value.hasPrefix("0x") ? String(value.dropFirst(2)) : value
    return UInt64(digits, radix: 16) ?? 0x444d_4142_5546_4c59
}

private struct DmabufRandom {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state ^= state >> 12
        state ^= state << 25
        state ^= state >> 27
        return state &* 2_685_821_657_736_338_717
    }
}
