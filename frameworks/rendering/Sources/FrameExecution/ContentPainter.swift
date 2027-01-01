package import BitmeadowGraphics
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
        var anchor: PlacedAnchor?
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
            shown.anchor = anchor
            return shown
        }
    }

    /// Draw construction needs only layout. Keep backend images out of that
    /// lookup, especially for glyph runs that sample a shared atlas page.
    package struct Sources {
        package init() {}

        package internal(set) var layouts: [FrameComposition.Content: FrameDraws.Shown] = [:]
        package internal(set) var paintings = FrameDraws.Paintings()
        fileprivate(set) var parts: [FrameComposition.Content: [Part]] = [:]

        package mutating func set(_ image: Shown, for content: FrameComposition.Content) {
            layouts[content] = image.layout
            parts[content] = image.parts
        }

        package func image(_ content: FrameComposition.Content, tile: Int) -> Image? {
            guard let samples = parts[content], samples.indices.contains(tile) else { return nil }
            return samples[tile].image
        }

        package mutating func removeAll(keepingCapacity: Bool) {
            layouts.removeAll(keepingCapacity: keepingCapacity)
            paintings.foreground.removeAll(keepingCapacity: keepingCapacity)
            paintings.retained.removeAll(keepingCapacity: keepingCapacity)
            parts.removeAll(keepingCapacity: keepingCapacity)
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
        into images: inout Sources, retained: Bool = false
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
        var resolved: [FrameDraws.Shown?] = []
        if retained {
            swap(&resolved, &images.paintings.retained)
        } else {
            swap(&resolved, &images.paintings.foreground)
        }
        defer {
            if retained {
                swap(&resolved, &images.paintings.retained)
            } else {
                swap(&resolved, &images.paintings.foreground)
            }
        }
        resolved.removeAll(keepingCapacity: true)
        resolved.reserveCapacity(composition.paintings.count)
        var isComplete = true
        for request in composition.paintings {
            func show(_ glyphs: FrameDraws.GlyphRun, of run: GlyphRunKey) {
                drawsInPlace(layerID: request.layerID, outputID: output)
                var result = FrameDraws.Shown(width: run.width, height: run.height)
                result.glyphRun = glyphs
                result.anchor = request.anchor
                resolved.append(result)
            }
            let status: Resolution = time.measure { drew in
                if let same = unchanged(request, scale: target.fractionalScale, outputID: output) {
                    var image = same
                    image.anchor = request.anchor
                    resolved.append(image.layout)
                    images.parts[request.content] = image.parts
                    return .complete
                }
                let run = GlyphRunKey(request, scale: target.fractionalScale)
                if let run, let glyphs = atlas.cached(run, work: &work) {
                    show(glyphs, of: run)
                    return .complete
                }
                let handle = PaintContentHandle(raw: request.reference.handle.raw)
                guard let content = paints[handle] else { return .partial }
                let production = request.production(
                    content: content, scale: target.fractionalScale)
                let range = painter.range(of: content)
                if let run, range == .standard,
                    let glyphs = atlas.place(run, of: production, by: painter, work: &work)
                {
                    show(glyphs, of: run)
                    return .complete
                }
                let outcome = paint(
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
                }
                switch outcome {
                case .drawn(let parts) where !parts.isEmpty:
                    var image = Shown(
                        width: production.width, height: production.height, parts: parts)
                    image.anchor = request.anchor
                    resolved.append(image.layout)
                    images.parts[request.content] = image.parts
                    return .complete
                case .drawn, .failed: return .partial
                case .refused: return .refused
                }
            }
            switch status {
            case .complete: break
            case .partial:
                resolved.append(nil)
                isComplete = false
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
