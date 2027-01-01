#if os(macOS)
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import BitmeadowTypography
import Renderer
import RenderModel
import SkiaGraphiteBridge
import Testing
import TextBackend

/// Compare native candidates at the data boundary. Timings are observations,
/// never thresholds. Only the shipping path supplies the renderer.
@MainActor
struct AppleDataTests {
    private func sample(_ work: () throws -> Int) rethrows -> Int {
        let clock = ContinuousClock()
        var times: [Int] = []
        var total = 0
        for i in 0...5 {
            let start = clock.now
            total += try work()
            let elapsed = start.duration(to: clock.now).components
            if i != 0 {
                times.append(
                    Int(elapsed.seconds * 1_000_000 + elapsed.attoseconds / 1_000_000_000_000))
            }
        }
        #expect(total > 0)
        return times.sorted()[2]
    }

    @Test func imageSampling() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        // Core Graphics owns this bitmap and copies it into the encoded fixture.
        let context = try #require(
            unsafe CGContext(
                data: nil, width: 3072, height: 2048, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.8, green: 0.15, blue: 0.2, alpha: 0.5)
        context.fill(CGRect(x: 0, y: 0, width: 3072, height: 2048))
        context.setFillColor(red: 0.1, green: 0.8, blue: 0.4, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1536, height: 1024))
        let image = try #require(context.makeImage())
        for (format, orientation) in [("public.png", 1), ("public.jpeg", 6)] {
            let data = NSMutableData()
            let destination = try #require(
                CGImageDestinationCreateWithData(data, format as CFString, 1, nil))
            CGImageDestinationAddImage(
                destination, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
            try #require(CGImageDestinationFinalize(destination))
            let encoded = data as Data
            let input = ImageSource(
                content: .encoded(bytes: Array(encoded)), maxWidth: 192, maxHeight: 192)
            func thumbnail(transform: Bool = true) throws -> CGImage {
                let options =
                    [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: transform,
                        kCGImageSourceShouldCacheImmediately: true,
                        kCGImageSourceThumbnailMaxPixelSize: 192,
                    ] as CFDictionary
                let source = try #require(CGImageSourceCreateWithData(encoded as CFData, nil))
                return try #require(CGImageSourceCreateThumbnailAtIndex(source, 0, options))
            }
            let metadata = try ImageDecodeQueue.probeMetadata(input).get()
            let skia = try ImageDecodeQueue.decode(input).get()
            let raw = try thumbnail(transform: false)
            let native = try thumbnail()
            #expect(raw.width == 192 && raw.height == 128)
            #expect(native.width == (orientation == 6 ? 128 : 192))
            #expect(native.height == (orientation == 6 ? 192 : 128))
            // Metadata and decoded pixels must agree on the axes used by layout.
            #expect(metadata.width * skia.height == metadata.height * skia.width)
            print(
                "Apple orientation=\(orientation) metadata=\(metadata.width)x\(metadata.height)",
                "untransformed=\(raw.width)x\(raw.height)")
            #expect(skia.isValid && skia.width <= 192 && skia.height <= 192)
            #expect(native.width <= 192 && native.height <= 192)
            let sharedTime = try sample { Int(try ImageDecodeQueue.decode(input).get().width) }
            let nativeTime = try sample { try thumbnail().width }
            print(
                "Apple image \(format) shared=\(skia.width)x\(skia.height) native=\(native.width)x\(native.height) space=\(String(describing:native.colorSpace?.name)) alpha=\(native.alphaInfo.rawValue) us=\(sharedTime)/\(nativeTime)"
            )
        }
    }

    @Test func multilingualLabels() throws {
        let system = TextSystem()
        try #require(SkiaTextLayoutBackend.install(in: system))
        let nativeFont = try #require(CTFontCreateUIFontForLanguage(.system, 17, nil))
        let font = Font(pointSize: 17)
        let labels = ["Office ffi é", "العربية 123 Latin", "हिन्दी लिपि", "日本語と漢字", "👩🏾‍💻 🇯🇵 á"]
        func shared(_ s: String, width: Double? = nil) -> TextLayoutResult {
            system.layout(
                AttributedText(s, style: TextStyle(font: font)), containerWidth: width,
                paragraphStyle: ParagraphStyle())
        }
        func native(_ s: String) -> CTTypesetter {
            CTTypesetterCreateWithAttributedString(
                NSAttributedString(
                    string: s,
                    attributes: [NSAttributedString.Key(kCTFontAttributeName as String): nativeFont]
                ))
        }
        var wrapDifferences = 0
        var caretDifferences = 0
        var selectionDifferences = 0
        for label in labels {
            let text = label + " " + label
            let layout = shared(text, width: 115)
            let typesetter = native(text)
            var breaks: [Int] = []
            var offset = 0
            while offset < text.utf16.count {
                let length = CTTypesetterSuggestLineBreak(typesetter, offset, 115)
                try #require(length > 0)
                offset += length
                breaks.append(offset)
            }
            if breaks != layout.lines.map(\.endIncludingNewline) { wrapDifferences += 1 }
            let storage = try #require(shared(label).storage)
            let line = CTTypesetterCreateLine(
                typesetter, CFRange(location: 0, length: label.utf16.count))
            let end = label.prefix(1).utf16.count
            let x = CTLineGetOffsetForStringIndex(line, end, nil)
            let start = CTLineGetOffsetForStringIndex(line, 0, nil)
            if let caret = storage.caretGeometry(atUTF16Offset: end, affinity: .downstream),
                abs(caret.rect.x - x) < 0.5
            {
            } else {
                caretDifferences += 1
            }
            let selection = storage.selectionRects(forUTF16Range: 0..<end) ?? []
            if selection.count != 1 || abs(selection[0].rect.width - abs(x - start)) >= 0.5 {
                selectionDifferences += 1
            }
        }
        for changing in [false, true] {
            var generation = 0
            let texts = (0..<300).map { labels[$0 % labels.count] + (changing ? " \($0)" : "") }
            let sharedTime = sample {
                generation += 1
                return texts.reduce(0) {
                    $0 + shared(changing ? $1 + String(generation) : $1).lines.count
                }
            }
            generation = 0
            let nativeTime = sample {
                generation += 1
                return texts.reduce(0) {
                    let text = changing ? $1 + String(generation) : $1
                    let line = CTTypesetterCreateLine(
                        native(text), CFRange(location: 0, length: text.utf16.count))
                    return $0 + CTLineGetGlyphCount(line)
                }
            }
            print(
                "Apple labels changing=\(changing) us=\(sharedTime)/\(nativeTime) wrap=\(wrapDifferences) caret=\(caretDifferences) selection=\(selectionDifferences)"
            )
        }
    }
}
#endif
