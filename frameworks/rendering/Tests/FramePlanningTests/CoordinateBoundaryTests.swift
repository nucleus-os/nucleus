import NucleusPresentation
import NucleusWindowing
import RenderModel
import Testing

@testable import FramePlanning

@Suite
struct CoordinateBoundaryTests {
    @Test func logicalProjectionRejectsNonFiniteGeometryAndSaturatesFiniteOverflow() {
        let transform = GlobalToOutputTransform(
            outputLogicalOriginX: 0,
            outputLogicalOriginY: 0,
            scale: 2)

        #expect(
            transform.rect(
                GlobalLogicalRect(
                    x: .nan,
                    y: 0,
                    width: 10,
                    height: 10)) == OutputPixelRect())
        #expect(
            GlobalToOutputTransform(
                outputLogicalOriginX: 0,
                outputLogicalOriginY: 0,
                scale: .infinity
            ).rect(
                GlobalLogicalRect(
                    x: 1,
                    y: 2,
                    width: 3,
                    height: 4)) == OutputPixelRect())

        let saturated = transform.rect(
            GlobalLogicalRect(
                x: .greatestFiniteMagnitude,
                y: -.greatestFiniteMagnitude,
                width: .greatestFiniteMagnitude,
                height: -1))
        #expect(
            saturated
                == OutputPixelRect(
                    x: .max,
                    y: .min,
                    width: .max,
                    height: 0))
    }

    @Test func physicalRectEndpointsUseWideArithmetic() {
        let rect = OutputPixelRect(
            x: .max,
            y: .min,
            width: .max,
            height: .max)
        #expect(rect.maxX == Int64(Int32.max) + Int64(UInt32.max))
        #expect(rect.maxY == Int64(Int32.min) + Int64(UInt32.max))
    }

    @Test func regionsRemainTotalAtIntegerExtremes() {
        let corner = RegionRect(x: .max - 1, y: .max - 1, width: 10, height: 10)
        let inner = RegionRect(x: .max, y: .max, width: 1, height: 1)
        #expect(corner.intersection(inner) == inner)
        let far = RegionRect(x: .min, y: .min, width: 1, height: 1)
        #expect(far.union(inner).x == .min)
        #expect(far.union(inner).width == .max)
        #expect(far.intersection(inner) == nil)
    }
}
