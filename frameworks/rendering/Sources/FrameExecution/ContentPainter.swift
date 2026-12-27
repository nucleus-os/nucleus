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

    /// Draw what `drawing` asks for of `production`.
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
            self.init(width: width, height: height, parts: [Part(image: image, tile: nil)])
        }

        /// What there is to draw from.
        package var layout: FrameDraws.Shown {
            .init(width: width, height: height, tiles: parts.compactMap(\.tile))
        }
    }

    /// The images of every painting and shadow that `composition` samples,
    /// where `painter` draws those that are missing. The recording being made
    /// reads them all. A painting of `paints` that is drawn in place needs
    /// none, and lets go of what it had.
    ///
    /// What cannot be made is left out, and the frame shows nothing there. Nil
    /// when no memory is left for something: the composition cannot be drawn
    /// now.
    package func images(
        for composition: FrameComposition, of plan: FramePlan,
        paints: [PaintContentHandle: PaintContentStore.Content], target: RenderTarget,
        by painter: some ContentPainter<Image>
    ) -> [FrameComposition.Content: Shown]? {
        let output = target.outputId
        for case .draw(let pieces) in composition.passes {
            var last: Int?
            for piece in pieces where piece.inPlace && piece.operation != last {
                last = piece.operation
                guard case .textureQuad(let quad) = plan.ops[piece.operation] else { continue }
                drawsInPlace(layerID: quad.layerId, outputID: output)
            }
        }
        var images: [FrameComposition.Content: Shown] = [:]
        for producer in composition.producers {
            let shown: Outcome<Shown>
            switch producer {
            case .shadow(let material):
                shown = Self.timed(hit: Trace.shadowHit, miss: Trace.shadowMiss) { drew in
                    let key = ShadowKey(material)
                    return shadow(key, layerID: material.layerId, outputID: output) {
                        drew = true
                        return painter.image(of: key)
                    }.map { Shown($0, width: key.width, height: key.height) }
                }
            case .paint(let request):
                let handle = PaintContentHandle(raw: request.reference.handle.raw)
                guard let content = paints[handle] else { continue }
                shown = Self.timed(hit: Trace.paintHit, miss: Trace.paintMiss) { drew in
                    let production = request.production(
                        content: content, scale: target.fractionalScale)
                    return paint(
                        production,
                        pictures: painter.dependencies(
                            on: request.images, headroom: target.headroom),
                        range: painter.range(of: content), shown: request.shown, outputID: output
                    ) { drawing in
                        drew = true
                        return painter.image(of: production, as: drawing)
                    }.map {
                        Shown(width: production.width, height: production.height, parts: $0)
                    }
                }
            }
            switch shown {
            case .drawn(let shown):
                if !shown.parts.isEmpty { images[producer.content] = shown }
            case .failed: break
            case .refused: return nil
            }
        }
        return images
    }

    /// Run `body` and, while tracing, plot how long it took under `miss` when
    /// it drew something, and under `hit` otherwise.
    private static func timed<Result>(
        hit: String, miss: String, _ body: (inout Bool) -> Result
    ) -> Result {
        var drew = false
        guard Trace.enabled else { return body(&drew) }
        let start = ContinuousClock.now
        let result = body(&drew)
        Trace.plot(drew ? miss : hit, elapsedNanoseconds(start, .now))
        return result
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

extension Trace {
    fileprivate static let paintHit = "swift.producer.paint.hit_ns"
    fileprivate static let paintMiss = "swift.producer.paint.miss_ns"
    fileprivate static let shadowHit = "swift.producer.shadow.hit_ns"
    fileprivate static let shadowMiss = "swift.producer.shadow.miss_ns"
}
