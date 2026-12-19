import SkiaGraphiteBridge
import TextBackend
import TextRenderingTestSupport
import Testing

@testable import NucleusUI

@MainActor
@Suite(.serialized)
struct TextRenderingBridgeTests {
    private func makeLayout(
        in system: TextSystem,
        text: String = "Borrowed",
        color: Color = Color(1, 1, 1, 1)
    ) throws -> TextLayoutResult {
        system.layout(
            AttributedText(
                text,
                style: TextStyle(
                    font: .systemFont(ofSize: 24),
                    color: color)
            ),
            containerWidth: 180,
            paragraphStyle: ParagraphStyle(
                lineBreakMode: .byClipping,
                maximumLineCount: 1)
        )
    }

    @Test
    func installationIsRequiredIdempotentAndRejectsConflict()
        throws
    {
        let first = TextSystem()
        let second = TextSystem()
        #expect(SkiaTextLayoutBackend.install(in: first))
        #expect(SkiaTextLayoutBackend.install(in: second))
        #expect(first.hasInstalledBackend)
        #expect(second.hasInstalledBackend)
        #expect(nucleus.skia.hasTextLayoutBorrow())
        #expect(
            nucleus.text.testing
                .missingProviderIsRejected())
        #expect(
            nucleus.text.testing
                .conflictingProviderIsRejected())
    }

    @Test
    func borrowOwnsParagraphUntilSynchronousBodyReturns()
        throws
    {
        let system = TextSystem()
        try #require(
            SkiaTextLayoutBackend.install(in: system))
        var layout: TextLayoutResult? =
            try makeLayout(in: system)
        let handle = try #require(
            layout?.storage?.handle.rawValue)

        let barrier =
            unsafe nucleus.text.testing.TextLayoutBorrowBarrier(
                handle)
        let bodyEntered = unsafe barrier.waitUntilBodyEntered()
        #expect(bodyEntered)

        layout = nil
        #expect(
            !nucleus.text.testing.borrowInvokesBody(
                handle))

        unsafe barrier.allowBodyToReturn()
        let bodyReturned = unsafe barrier.waitUntilBodyCompleted()
        let borrowSucceeded = unsafe barrier.borrowSucceeded()
        let bodyCompleted = unsafe barrier.bodyCompleted()
        #expect(bodyReturned)
        #expect(borrowSucceeded)
        #expect(bodyCompleted)
    }

    @Test
    func unknownAndReleasedHandlesNeverInvokeBorrowBody()
        throws
    {
        let system = TextSystem()
        try #require(
            SkiaTextLayoutBackend.install(in: system))
        #expect(
            !nucleus.text.testing.borrowInvokesBody(0))
        #expect(
            !nucleus.text.testing.borrowInvokesBody(
                UInt64.max))

        var layout: TextLayoutResult? =
            try makeLayout(in: system)
        let handle = try #require(
            layout?.storage?.handle.rawValue)
        #expect(
            nucleus.text.testing.borrowInvokesBody(
                handle))
        layout = nil
        #expect(
            !nucleus.text.testing.borrowInvokesBody(
                handle))
    }

    @Test func foregroundMatchesAnIndependentlyColoredParagraph() throws {
        let system = TextSystem()
        try #require(SkiaTextLayoutBackend.install(in: system))
        let text = "Å שלום مرحبا"
        let original = try makeLayout(in: system, text: text)
        let colored = try makeLayout(in: system, text: text, color: Color(1, 0, 0, 1))
        func pixels(_ layout: TextLayoutResult, override: Bool) throws -> [UInt8] {
            let handle = try #require(layout.storage?.handle.rawValue)
            let surface = unsafe nucleus.skia.makeRasterSurface(180, 64)
            let canvas = unsafe surface.getCanvas()
            unsafe canvas.clear(nucleus.skia.Color(r: 0, g: 0, b: 0, a: 0))
            unsafe canvas.drawTextLayout(
                handle, nucleus.skia.RectF(x: 0, y: 0, width: 180, height: 64),
                nucleus.skia.Color(r: 1, g: 0, b: 0, a: 0.5), override)
            var bytes = [UInt8](repeating: 0, count: 180 * 64 * 4)
            var span = bytes.mutableSpan
            let read = unsafe surface.readPixelsRGBA(&span, 180 * 4)
            try #require(read)
            return bytes
        }
        let result = try pixels(original, override: true)
        let reference = try pixels(colored, override: false)
        let white = try pixels(original, override: false)
        #expect(result == reference)
        #expect(result != white)
    }

    @Test
    func realParagraphPaintsInsideOwningBorrow()
        throws
    {
        let system = TextSystem()
        try #require(
            SkiaTextLayoutBackend.install(in: system))
        let layout = try makeLayout(
            in: system,
            text: "Nucleus")
        let handle = try #require(
            layout.storage?.handle.rawValue)
        let surface =
            unsafe nucleus.skia.makeRasterSurface(200, 64)
        let surfaceIsValid = unsafe surface.isValid()
        try #require(surfaceIsValid)
        let canvas = unsafe surface.getCanvas()
        var clear = nucleus.skia.Color()
        clear.a = 1
        unsafe canvas.clear(clear)
        var destination = nucleus.skia.RectF()
        destination.width = 180
        destination.height = 64
        unsafe canvas.drawTextLayout(
            handle,
            destination,
            nucleus.skia.Color(r: 1, g: 1, b: 1, a: 1), false)

        var pixels = [UInt8](
            repeating: 0,
            count: 200 * 64 * 4)
        var pixelSpan = pixels.mutableSpan
        let read = unsafe surface.readPixelsRGBA(&pixelSpan, 200 * 4)
        #expect(read)
        #expect(
            pixels.enumerated().contains {
                $0.offset % 4 != 3 && $0.element > 0
            })
    }
}
