import NucleusUI
import NucleusUITestSupport
import Testing

import enum NucleusGraphics.PaintCommandKind

@MainActor
@Suite(.uiContext) struct ViewStyleTests {
    private func kinds(_ style: ViewStyle, width: Double = 40, height: Double = 20)
        -> [PaintCommandKind]
    {
        let context = GraphicsContext(textSystem: testTextSystem())
        style.draw(in: context, bounds: Rect(x: 0, y: 0, width: width, height: height))
        return context.recording.commands.map(\.kind)
    }

    @Test func aNumberIsOneRadiusForEveryCorner() {
        let radius: CornerRadius = 6
        #expect(radius == CornerRadius(topLeft: 6, topRight: 6, bottomRight: 6, bottomLeft: 6))
        #expect(radius.isUniform)
        #expect(CornerRadius(-3) == .zero)
        #expect(CornerRadius(.infinity) == .zero)
    }

    @Test func overlappingRadiiScaleDownTogether() {
        // The top edge is 40 wide and its corners ask for 60: every radius
        // scales by 40/60, as CSS specifies.
        let fitted = CornerRadius(topLeft: 30, topRight: 30, bottomRight: 6, bottomLeft: 0)
            .fitted(to: Size(width: 40, height: 100))
        #expect(abs(fitted.topLeft - 20) < 1e-9)
        #expect(abs(fitted.topRight - 20) < 1e-9)
        #expect(abs(fitted.bottomRight - 4) < 1e-9)
        #expect(fitted.bottomLeft == 0)
        let roomy = CornerRadius(4).fitted(to: Size(width: 40, height: 100))
        #expect(roomy == CornerRadius(4))
    }

    @Test func aBorderTakesEachSidesWidthAndColor() {
        let border = Border(
            top: BorderEdge(width: 1, color: Color(1, 0, 0, 1)),
            right: BorderEdge(width: -2, color: Color(0, 1, 0, 1)),
            bottom: BorderEdge(width: .nan, color: Color(0, 0, 1, 1)),
            left: BorderEdge(width: 4, color: Color(0, 0, 0, 1)))
        #expect(border.top.width == 1)
        #expect(border.right.width == 0)
        #expect(border.bottom.width == 0)
        #expect(border.left.width == 4)
        #expect(!border.isUniform)
        #expect(Border(width: 2, color: Color(1, 1, 1, 1)).isUniform)
    }

    @Test func layerMasksTheBackgroundAndTheBorderFollowsItsRadius() {
        let style = ViewStyle(
            backgroundColor: Color(1, 1, 1, 1),
            cornerRadius: 4,
            border: Border(width: 1, color: Color(0, 0, 0, 1)))
        #expect(kinds(style) == [.rect, .roundedRect])
    }

    @Test func independentCornerMasksShareTheSameBackgroundGeometry() {
        let style = ViewStyle(
            backgroundColor: Color(1, 1, 1, 1),
            cornerRadius: CornerRadius(topLeft: 8, topRight: 0, bottomRight: 8, bottomLeft: 0))
        #expect(kinds(style) == [.rect])
    }

    @Test func perSideWidthsOfOneColorFillOneRing() {
        let color = Color(0, 0, 0, 1)
        let style = ViewStyle(
            border: Border(
                top: BorderEdge(width: 1, color: color),
                right: BorderEdge(width: 2, color: color),
                bottom: BorderEdge(width: 3, color: color),
                left: BorderEdge(width: 0, color: color)))
        #expect(kinds(style) == [.path])
    }

    @Test func eachColoredSideFillsTheRingClippedToItsSide() {
        let style = ViewStyle(
            border: Border(
                top: BorderEdge(width: 1, color: Color(1, 0, 0, 1)),
                right: BorderEdge(width: 1, color: Color(0, 1, 0, 1)),
                bottom: BorderEdge(width: 0, color: Color(0, 0, 1, 1)),
                left: BorderEdge(width: 1, color: Color(0, 0, 0, 1))))
        let drawn = kinds(style)
        // The zero-width bottom draws nothing; each other side clips and fills.
        #expect(drawn.filter { $0 == .clipPath }.count == 3)
        #expect(drawn.filter { $0 == .path }.count == 3)
        #expect(drawn.filter { $0 == .save }.count == drawn.filter { $0 == .restore }.count)
    }
}
