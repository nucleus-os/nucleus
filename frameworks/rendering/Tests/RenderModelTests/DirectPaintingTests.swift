import NucleusGraphics
import Testing

@testable import RenderModel

@Suite struct DirectPaintingTests {
    private static func rect(
        _ x: Float, _ y: Float, _ w: Float, _ h: Float, kind: PaintCommandKind = .rect
    ) -> PaintCommand {
        PaintCommand(kind: kind, x: x, y: y, w: w, h: h)
    }

    private static func painting(_ commands: [PaintCommand]) -> DirectPainting? {
        DirectPainting(commands, width: 40, height: 20)
    }

    @Test func aFewPlainCommandsAreDrawnInPlace() throws {
        let apart = try #require(
            Self.painting([
                Self.rect(0, 0, 10, 20), Self.rect(20, 0, 20, 20, kind: .roundedRect),
            ]))
        #expect(apart.staysInside)
        #expect(apart.fadesByCommand)

        // A label over its background shows it through when each is faded.
        var label = Self.rect(4, 4, 30, 12, kind: .textLayout)
        label.textLayoutHandle = 1
        let labelled = try #require(Self.painting([Self.rect(0, 0, 40, 20), label]))
        #expect(!labelled.fadesByCommand)
        #expect(!labelled.staysInside)
        #expect(labelled.hasText)
        #expect(!apart.hasText)
    }

    @Test func whatARendererDrawsApartKeepsATexture() {
        var picture = Self.rect(0, 0, 10, 20, kind: .image)
        picture.imageHandle = 7
        var label = Self.rect(20, 0, 20, 12, kind: .textLayout)
        label.textLayoutHandle = 1
        func isInPlace(_ commands: [PaintCommand], _ apart: DrawnApart) -> Bool {
            PaintContentStore.Content(commands: commands, width: 40, height: 20)
                .keepingTexture(for: apart).direct != nil
        }
        #expect(isInPlace([picture, label], DrawnApart()))
        #expect(!isInPlace([picture, label], DrawnApart(text: true)))
        #expect(isInPlace([picture], DrawnApart(text: true, pictures: [8])))
        #expect(!isInPlace([picture], DrawnApart(text: true, pictures: [7, 8])))
        #expect(isInPlace([label], DrawnApart(pictures: [7])))
    }

    @Test func rareShapesKeepATexture() {
        func stroke(
            _ kind: PaintCommandKind, radius: Float = 0, _ join: PaintStrokeJoin = .miter,
            width: Float = 2
        ) -> PaintCommand {
            var command = Self.rect(4, 4, 20, 10, kind: kind)
            command.radius = radius
            command.stroke = true
            command.strokeWidth = width
            command.strokeJoin = join
            return command
        }
        #expect(Self.painting([stroke(.rect)]) != nil)
        #expect(Self.painting([stroke(.rect, .round)]) != nil)
        #expect(Self.painting([stroke(.roundedRect, radius: 3, .bevel)]) != nil)
        #expect(Self.painting([stroke(.rect, .bevel)]) == nil)
        #expect(Self.painting([stroke(.roundedRect, .bevel)]) == nil)
        #expect(Self.painting([stroke(.rect, width: 0)]) == nil)
        for kind in [PaintCommandKind.rect, .roundedRect, .image] {
            var jagged = Self.rect(0, 0, 4, 4, kind: kind)
            #expect(Self.painting([jagged]) != nil)
            jagged.antialias = false
            #expect(Self.painting([jagged]) == nil)
        }
    }

    @Test func neighborsThatShareAnEdgeAreComposedToFade() throws {
        let touching = try #require(
            Self.painting([Self.rect(0, 0, 10, 20), Self.rect(10, 0, 10, 20)]))
        #expect(!touching.fadesByCommand)
    }

    @Test func whatLeavesTheBoundsIsClipped() throws {
        #expect(try #require(Self.painting([Self.rect(-1, 0, 10, 10)])).staysInside == false)
        var stroked = Self.rect(0, 0, 40, 20)
        stroked.flags.insert(.stroke)
        stroked.strokeWidth = 2
        #expect(try #require(Self.painting([stroked])).staysInside == false)
        var moved = Self.rect(0, 0, 10, 10)
        moved.transform = PaintTransform(a: 1, b: 0, c: 0, d: 1, tx: 35, ty: 0)
        #expect(try #require(Self.painting([moved])).staysInside == false)
    }

    @Test func balancedStateChangesNothing() {
        let save = PaintCommand(kind: .save)
        let restore = PaintCommand(kind: .restore)
        let plain = Self.rect(0, 0, 4, 4)
        #expect(Self.painting([save, plain, restore])?.fadesByCommand == true)
        #expect(Self.painting([save, plain]) == nil)
        #expect(Self.painting([restore, plain, save]) == nil)
    }

    @Test func costlyOrDependentCommandsKeepATexture() {
        let plain = Self.rect(0, 0, 4, 4)
        #expect(
            Self.painting(Array(repeating: plain, count: DirectPainting.maximumCommands)) != nil)
        #expect(
            Self.painting(Array(repeating: plain, count: DirectPainting.maximumCommands + 1))
                == nil)
        var blended = plain
        blended.blend = .multiply
        var blurred = plain
        blurred.blurSigma = 2
        var translucent = Self.rect(0, 0, 30, 10, kind: .textLayout)
        translucent.color = Color(r: 1, g: 1, b: 1, a: 0.5)
        var page = Self.rect(0, 0, 1000, 1000, kind: .textLayout)
        page.textLayoutHandle = 1
        for command in [
            blended, blurred, translucent, page, Self.rect(0, 0, 4, 4, kind: .path),
            Self.rect(0, 0, 4, 4, kind: .clipPath), Self.rect(.nan, 0, 4, 4),
        ] {
            #expect(Self.painting([command]) == nil)
        }
        translucent.color = Color(r: 1, g: 1, b: 1, a: 1)
        #expect(Self.painting([translucent]) != nil)
    }
}
