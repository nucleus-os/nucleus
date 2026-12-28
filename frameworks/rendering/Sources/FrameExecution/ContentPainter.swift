package import FramePlanning
package import NucleusGraphics
package import RenderModel
internal import TimeConversion
internal import Tracy

/// Draws paintings and shadows into images of their own, on one device.
/// `PaintedImages` decides which it draws, and how much of each.
package protocol ContentPainter<Image> {
    associatedtype Image

    /// What `pictures`, which a painting draws, are now. A gain map makes the
    /// painting's pixels depend on the output's `headroom` as well.
    func dependencies(on pictures: [UInt64], headroom: Float) -> PaintImageDependencies

    /// The colors that `content` and its pictures hold.
    func range(of content: PaintContentStore.Content) -> ContentRange

    /// Draw what `drawing` asks for of `production`, into an image of its own or
    /// where it says on a page. Returns whichever image that is.
    func image(
        of production: PaintProduction, as drawing: PaintedImages<Image>.Drawing
    ) -> MadeImage<Image>

    func image(of shadow: ShadowKey) -> MadeImage<Image>
}

extension PaintedImages {
    /// The images all of some content is shown from.
    package struct Shown {
        /// The pixels of all of it.
        package let width: Int32
        package let height: Int32
        /// One image, or those of a large painting's tiles that are needed.
        package let parts: [Part]

        init(width: Int32, height: Int32, parts: [Part]) {
            self.width = width
            self.height = height
            self.parts = parts
        }

        /// Content that `image`, of its own size, holds all of.
        package init(_ image: Image, width: Int32, height: Int32) {
            self.init(width: width, height: height, parts: [Part(image: image)])
        }

        /// What there is to draw from.
        package var layout: FrameDraws.Shown {
            .init(
                width: width, height: height,
                tiles: parts.first?.tile == nil ? [] : parts.compactMap(\.tile),
                place: parts.first?.place)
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

    /// Add to `images` those of every painting and shadow that `composition`
    /// samples, where `painter` draws those that are missing. The recording
    /// being made reads them all. A painting of `paints` that is drawn in place
    /// needs none, and lets go of what it had. What cannot be made is left out.
    package func resolve(
        _ composition: FrameComposition, of plan: FramePlan,
        paints: [PaintContentHandle: PaintContentStore.Content], target: RenderTarget,
        by painter: some ContentPainter<Image>,
        into images: inout [FrameComposition.Content: Shown]
    ) -> Resolution {
        let output = target.outputId
        for case .draw(let pieces) in composition.passes {
            var last: Int?
            for piece in pieces where piece.inPlace && piece.operation != last {
                last = piece.operation
                guard case .textureQuad(let quad) = plan.ops[piece.operation] else { continue }
                drawsInPlace(layerID: quad.layerId, outputID: output)
            }
        }
        var times = ProducerTimes()
        var drawingNs: UInt64 = 0
        defer {
            times.plot()
            if drawingNs > 0 { Trace.plot("swift.producer.paint.draw_ns", drawingNs) }
        }
        images.reserveCapacity(images.count + composition.producers.count)
        var isComplete = true
        for producer in composition.producers {
            let shown: Outcome<Shown>
            switch producer {
            case .shadow(let material):
                shown = times.shadows.time { drew in
                    let key = ShadowKey(material)
                    return shadow(key, layerID: material.layerId, outputID: output) {
                        drew = true
                        return painter.image(of: key)
                    }.map { Shown($0, width: key.width, height: key.height) }
                }
            case .paint(let request):
                let handle = PaintContentHandle(raw: request.reference.handle.raw)
                shown = times.paintings.time { drew in
                    if let same = unchanged(
                        request, scale: target.fractionalScale, outputID: output)
                    {
                        return .drawn(same)
                    }
                    guard let content = paints[handle] else { return .failed }
                    let production = request.production(
                        content: content, scale: target.fractionalScale)
                    return paint(
                        production,
                        pictures: painter.dependencies(
                            on: request.images, headroom: target.headroom),
                        range: painter.range(of: content), shown: request.shown, outputID: output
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
            }
            switch shown {
            case .drawn(let shown) where !shown.parts.isEmpty: images[producer.content] = shown
            case .drawn, .failed: isComplete = false
            case .refused: return .refused
            }
        }
        return isComplete ? .complete : .partial
    }
}

/// How long finding and drawing the content of one composition took, while a
/// trace is recorded. Reporting each of a thousand labels would take longer
/// than finding it.
private struct ProducerTimes {
    struct Time {
        /// Of what was there, and of what had to be drawn.
        private(set) var hit: UInt64 = 0
        private(set) var miss: UInt64 = 0

        mutating func time<Result>(_ body: (inout Bool) -> Result) -> Result {
            var drew = false
            guard Trace.enabled else { return body(&drew) }
            let start = ContinuousClock.now
            let result = body(&drew)
            let elapsed = elapsedNanoseconds(start, .now)
            if drew { miss += elapsed } else { hit += elapsed }
            return result
        }

        func plot(hit hitName: String, miss missName: String) {
            if hit > 0 { Trace.plot(hitName, hit) }
            if miss > 0 { Trace.plot(missName, miss) }
        }
    }

    var paintings = Time()
    var shadows = Time()

    func plot() {
        paintings.plot(hit: "swift.producer.paint.hit_ns", miss: "swift.producer.paint.miss_ns")
        shadows.plot(hit: "swift.producer.shadow.hit_ns", miss: "swift.producer.shadow.miss_ns")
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
