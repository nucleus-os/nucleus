import FrameExecution
internal import NucleusRendering
import FramePlanning
import RenderModel
import SkiaGraphiteBridge
import Testing

@testable import Renderer

@Suite struct CursorTextureTests {
    /// What the texture uploaded, as the premultiplied RGBA each upload held.
    private final class Uploads {
        var pixels: [[UInt8]] = []
    }

    /// All of an output the size of the surfaces drawn into.
    private static let output = RegionRect(x: 0, y: 0, width: 8, height: 8)

    /// A texture whose uploads are recorded and answered with an opaque red
    /// image of the uploaded size, which needs no GPU.
    private func texture(
        recording uploads: Uploads,
        storage: ImageStorage = ImageStorage(limits: .init(deviceBytes: 0))
    ) -> CursorTexture {
        unsafe CursorTexture(storage: storage) { raster in
            var pixels = [UInt8](repeating: 0, count: Int(raster.width() * raster.height()) * 4)
            var span = pixels.mutableSpan
            guard raster.readPixelsRGBA(&span, raster.width() * 4) else {
                return unsafe .unsupported
            }
            uploads.pixels.append(pixels)
            let surface = unsafe nucleus.skia.makeRasterSurface(raster.width(), raster.height())
            var red = nucleus.skia.Color()
            red.r = 1
            red.a = 1
            unsafe surface.getCanvas().clear(red)
            return unsafe .made(surface.snapshotImage())
        }
    }

    private func cursor(
        _ pixels: [UInt8], width: Int32, height: Int32, x: Int32 = 0, y: Int32 = 0
    ) -> OutputCursor {
        OutputCursor(pixels: pixels, width: width, height: height, x: x, y: y, generation: 1)
    }

    /// The alpha of each pixel `surface` holds, a row after a row.
    private func alpha(of surface: nucleus.skia.Surface) -> [UInt8] {
        let width = unsafe surface.width()
        let height = unsafe surface.height()
        var pixels = [UInt8](repeating: 0, count: Int(width * height) * 4)
        var span = pixels.mutableSpan
        guard unsafe surface.readPixelsRGBA(&span, width * 4) else { return [] }
        return stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
    }

    @Test func aPointerImageIsConvertedAndUploadedOnceHoweverOftenItIsDrawn() {
        let uploads = Uploads()
        var texture = texture(recording: uploads)
        let surface = unsafe nucleus.skia.makeRasterSurface(8, 8)
        let image: [UInt8] = [10, 20, 30, 255, 1, 2, 3, 4]
        for x in Int32(0)..<4 {
            let drawn = unsafe texture.draw(
                cursor(image, width: 2, height: 1, x: x), onto: surface, showing: Self.output)
            #expect(drawn)
        }
        // Premultiplied BGRA reaches the upload as premultiplied RGBA.
        #expect(uploads.pixels == [[30, 20, 10, 255, 3, 2, 1, 4]])

        // The same pixels in other storage are the same image.
        let copy = Array(image[...])
        let again = unsafe texture.draw(
            cursor(copy, width: 2, height: 1), onto: surface, showing: Self.output)
        #expect(again)
        #expect(uploads.pixels.count == 1)
    }

    @Test func anotherImageOrAnotherShapeIsUploadedAnew() {
        let uploads = Uploads()
        var texture = texture(recording: uploads)
        let surface = unsafe nucleus.skia.makeRasterSurface(8, 8)
        let wide: [UInt8] = [0, 0, 255, 255, 0, 255, 0, 255]
        let draws: [OutputCursor] = [
            cursor(wide, width: 2, height: 1),
            cursor([255, 0, 0, 255, 0, 255, 0, 255], width: 2, height: 1),
            // The same bytes, read as a column.
            cursor([255, 0, 0, 255, 0, 255, 0, 255], width: 1, height: 2),
        ]
        for draw in draws {
            let drawn = unsafe texture.draw(draw, onto: surface, showing: Self.output)
            #expect(drawn)
        }
        #expect(
            uploads.pixels == [
                [255, 0, 0, 255, 0, 255, 0, 255],
                [0, 0, 255, 255, 0, 255, 0, 255],
                [0, 0, 255, 255, 0, 255, 0, 255],
            ])
    }

    /// Room for one image is enough to go from one to the next, once the
    /// device is done with the first.
    @Test func thePointerTakesTheRoomOfOneImage() {
        let storage = ImageStorage(limits: .init(budget: 8, ceiling: 8))
        let uploads = Uploads()
        var texture = texture(recording: uploads, storage: storage)
        let surface = unsafe nucleus.skia.makeRasterSurface(8, 8)
        func draw(_ byte: UInt8) -> Bool {
            unsafe texture.draw(
                cursor([UInt8](repeating: byte, count: 8), width: 2, height: 1), onto: surface,
                showing: Self.output)
        }
        let first = draw(1)
        storage.settle(submitted: 1)
        let tooEarly = draw(2)
        storage.settle(submitted: 2)
        storage.finished(through: 2)
        let second = draw(2)
        #expect(first && !tooEarly && second)
        #expect(storage.heldBytes == 8 && uploads.pixels.count == 2)
        texture.discard()
        #expect(storage.heldBytes == 0)
    }

    /// An upload in a recording that never ran filled no texture.
    @Test func aDiscardedTextureIsUploadedAgain() {
        let uploads = Uploads()
        var texture = texture(recording: uploads)
        let surface = unsafe nucleus.skia.makeRasterSurface(8, 8)
        let image = cursor([9, 9, 9, 255], width: 1, height: 1)
        for _ in 0..<2 {
            let drawn = unsafe texture.draw(image, onto: surface, showing: Self.output)
            #expect(drawn)
            texture.discard()
        }
        #expect(uploads.pixels.count == 2)
    }

    @Test func pixelsThatDoNotHoldTheirSizeAreRefusedWithoutAnUpload() {
        let uploads = Uploads()
        var texture = texture(recording: uploads)
        let surface = unsafe nucleus.skia.makeRasterSurface(8, 8)
        for refused in [
            cursor([1, 2, 3, 255], width: 2, height: 1),
            cursor([], width: 0, height: 0),
            cursor([1, 2, 3, 255], width: -1, height: 1),
        ] {
            let drawn = unsafe texture.draw(refused, onto: surface, showing: Self.output)
            #expect(!drawn)
        }
        #expect(uploads.pixels.isEmpty)
        let untouched = unsafe alpha(of: surface)
        #expect(untouched == [UInt8](repeating: 0, count: 64))
    }

    @Test func thePointerLandsAtItsPlaceInTheWholeOutputAndInAScaledRegion() {
        let uploads = Uploads()
        var texture = texture(recording: uploads)
        let pointer = cursor(
            [UInt8](repeating: 255, count: 16), width: 2, height: 2, x: 3, y: 4)

        let whole = unsafe nucleus.skia.makeRasterSurface(8, 8)
        let drawnWhole = unsafe texture.draw(pointer, onto: whole, showing: Self.output)
        #expect(drawnWhole)
        var expected = [UInt8](repeating: 0, count: 64)
        for y in 4..<6 { for x in 3..<5 { expected[y * 8 + x] = 255 } }
        let wholeAlpha = unsafe alpha(of: whole)
        #expect(wholeAlpha == expected)

        // A 4 by 4 region from (2, 2), shown twice its size.
        let scaled = unsafe nucleus.skia.makeRasterSurface(8, 8)
        let drawnScaled = unsafe texture.draw(
            pointer, onto: scaled, showing: RegionRect(x: 2, y: 2, width: 4, height: 4))
        #expect(drawnScaled)
        expected = [UInt8](repeating: 0, count: 64)
        for y in 4..<8 { for x in 2..<6 { expected[y * 8 + x] = 255 } }
        let scaledAlpha = unsafe alpha(of: scaled)
        #expect(scaledAlpha == expected)
        #expect(uploads.pixels.count == 1)
    }
}
