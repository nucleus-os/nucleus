package import FramePlanning
package import NucleusGraphics
package import RenderModel
internal import TimeConversion
internal import Tracy

/// Draws paintings into images of their own, on one device. `PaintedImages`
/// decides which it draws, and how much of each.
package protocol ContentPainter<Image> {
    associatedtype Image

    /// What `pictures`, which a painting draws, are now. A gain map makes the
    /// painting's pixels depend on the output's `headroom` as well.
    func dependencies(on pictures: [UInt64], headroom: Float) -> PaintImageDependencies

    /// The colors that `content` and its pictures hold.
    func range(of content: PaintContentStore.Content) -> ContentRange

    /// What draws `production`, whose colors are in `range`, where it is small
    /// enough for a page.
    func writer(of production: PaintProduction, range: ContentRange) -> PageWriter

    /// Only when the painter can fill individual slots of the atlas.
    func glyphs(of production: PaintProduction) -> (any AtlasRun)?

    /// Draw what `drawing` asks for of `production`, into an image of its own or
    /// where it says on a page. Returns whichever image that is.
    func image(
        of production: PaintProduction, as drawing: PaintedImages<Image>.Drawing
    ) -> MadeImage<Image>
}

extension ContentPainter {
    package func glyphs(of production: PaintProduction) -> (any AtlasRun)? { nil }

    package func writer(of production: PaintProduction, range: ContentRange) -> PageWriter {
        .recording
    }
}

extension PaintedImages {
    /// The images all of some content is shown from.
    package struct Shown {
        /// The pixels of all of it.
        package let width: Int32
        package let height: Int32
        /// One image, or those of a large painting's tiles that are needed.
        package let parts: [Part]
        var glyphRun: FrameDraws.GlyphRun?
        var anchorsText = false
        /// How to read a client's colors; nil where they are the working space's.
        private let decoding: ColorDecoding?

        init(width: Int32, height: Int32, parts: [Part], decoding: ColorDecoding? = nil) {
            self.width = width
            self.height = height
            self.parts = parts
            self.decoding = decoding
        }

        /// Content that `image`, of its own size, holds all of.
        package init(
            _ image: Image, width: Int32, height: Int32, decoding: ColorDecoding? = nil
        ) {
            self.init(
                width: width, height: height, parts: [Part(image: image)], decoding: decoding)
        }

        /// What there is to draw from.
        package var layout: FrameDraws.Shown {
            var shown = FrameDraws.Shown(
                width: width, height: height,
                tiles: parts.first?.tile == nil ? [] : parts.compactMap(\.tile),
                place: parts.first?.place, decoding: decoding)
            shown.glyphRun = glyphRun
            shown.anchorsText = anchorsText
            return shown
        }
    }

    /// Whether what a composition samples is there.
    package enum Resolution {
        case complete
        /// The frame shows nothing where some of it lies.
        case partial
        /// No memory is left for some of it: the composition cannot be drawn
        /// now.
        case refused
    }

    /// Add to `images` those of every painting that `composition` samples,
    /// where `painter` draws those that are missing. The recording being made
    /// reads them all. A painting of `paints` that is drawn in place needs none,
    /// and lets go of what it had. What cannot be made is left out.
    package func resolve(
        _ composition: FrameComposition,
        paints: FramePaints, target: RenderTarget,
        by painter: some ContentPainter<Image>,
        into images: inout [FrameComposition.Content: Shown]
    ) -> Resolution {
        let output = target.outputId
        for layer in composition.layersInPlace {
            drawsInPlace(layerID: layer, outputID: output)
        }
        var time = PaintTime()
        var drawingNs: UInt64 = 0
        defer {
            time.plot()
            if drawingNs > 0 { Trace.plot("swift.producer.paint.draw_ns", drawingNs) }
        }
        images.reserveCapacity(images.count + composition.paintings.count)
        var isComplete = true
        for request in composition.paintings {
            func show(_ glyphs: FrameDraws.GlyphRun, of run: GlyphAtlas<Image>.Run) -> Outcome<
                Shown
            > {
                drawsInPlace(layerID: request.layerID, outputID: output)
                var result = Shown(width: run.width, height: run.height, parts: [])
                result.glyphRun = glyphs
                return .drawn(result)
            }
            let handle = PaintContentHandle(raw: request.reference.handle.raw)
            let shown: Outcome<Shown> = time.measure { drew in
                if let same = unchanged(request, scale: target.fractionalScale, outputID: output) {
                    return .drawn(same)
                }
                let run = GlyphAtlas<Image>.Run(request, scale: target.fractionalScale)
                if let run, let glyphs = atlas.cached(run, work: &work) {
                    return show(glyphs, of: run)
                }
                guard let content = paints[handle] else { return .failed }
                let production = request.production(
                    content: content, scale: target.fractionalScale)
                let range = painter.range(of: content)
                if let run, range == .standard,
                    let glyphs = atlas.place(run, of: production, by: painter, work: &work)
                {
                    return show(glyphs, of: run)
                }
                return paint(
                    production,
                    pictures: painter.dependencies(on: request.images, headroom: target.headroom),
                    range: range,
                    writer: request.requiresRecording
                        ? .recording : painter.writer(of: production, range: range),
                    requiresRecording: request.requiresRecording,
                    shown: request.shown, outputID: output
                ) { drawing in
                    drew = true
                    let start = Trace.enabled ? ContinuousClock.now : nil
                    defer {
                        if let start { drawingNs += elapsedNanoseconds(start, .now) }
                    }
                    return painter.image(of: production, as: drawing)
                }.map {
                    Shown(width: production.width, height: production.height, parts: $0)
                }
            }
            switch shown {
            case .drawn(let shown) where !shown.parts.isEmpty || shown.glyphRun != nil:
                var image = shown
                image.anchorsText = request.anchorsText
                images[request.content] = image
            case .drawn, .failed: isComplete = false
            case .refused: return .refused
            }
        }
        return isComplete ? .complete : .partial
    }
}

/// How long finding and drawing the paintings of one composition took, while a
/// trace is recorded. Reporting each of a thousand labels would take longer
/// than finding it.
private struct PaintTime {
    private let enabled = Trace.enabled
    /// Of what was there, and of what had to be drawn.
    private var hit: UInt64 = 0
    private var miss: UInt64 = 0

    mutating func measure<Result>(_ body: (inout Bool) -> Result) -> Result {
        var drew = false
        guard enabled else { return body(&drew) }
        let start = ContinuousClock.now
        let result = body(&drew)
        let elapsed = elapsedNanoseconds(start, .now)
        if drew { miss += elapsed } else { hit += elapsed }
        return result
    }

    func plot() {
        if hit > 0 { Trace.plot("swift.producer.paint.hit_ns", hit) }
        if miss > 0 { Trace.plot("swift.producer.paint.miss_ns", miss) }
    }
}

extension PaintedImages.Outcome {
    fileprivate func map<Other>(
        _ transform: (Value) -> Other
    ) -> PaintedImages.Outcome<Other> {
        switch self {
        case .drawn(let value): .drawn(transform(value))
        case .failed: .failed
        case .refused: .refused
        }
    }
}
