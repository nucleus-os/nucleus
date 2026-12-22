internal import Layers

internal import struct NucleusGraphics.Color
internal import enum NucleusGraphics.PaintBlendMode
internal import struct NucleusGraphics.PaintCommand
internal import struct NucleusGraphics.PaintCommandFlags
internal import enum NucleusGraphics.PaintCommandKind
internal import enum NucleusGraphics.PaintShading

extension ViewLayerPublisher {
    struct PaintCacheKey: Hashable {
        var widthBits: UInt32
        var heightBits: UInt32
        var digest: Int
    }

    struct PaintCacheEntry {
        var recording: PaintRecording
        var registered: RegisteredPaint
        var acceptedReferenceCount: Int
    }

    struct PaintReferenceChange {
        var key: PaintCacheKey
        var recording: PaintRecording
        var delta: Int
    }

    func publishPaint(
        snapshot: ViewLayerSnapshot,
        state: inout VisualLayerCache,
        transaction: inout LayerTransaction,
        cacheDelta: inout PublicationCacheDelta,
        didMutate: inout Bool,
        metrics: inout ViewPublicationMetrics
    ) throws(LayerError) {
        let width = Float(snapshot.frame.width)
        let height = Float(snapshot.frame.height)
        let recording = snapshot.recording

        if recording.isEmpty {
            if !state.paintRecording.isEmpty {
                stagePaintReferenceRemoval(
                    for: state,
                    cacheDelta: &cacheDelta)
                transaction.mutations.append(
                    .properties(
                        layer: state.layer.id,
                        LayerPropertyUpdate(content: LayerContent.none)
                    ))
                state.paintWidth = nil
                state.paintHeight = nil
                state.paintRecording = PaintRecording()
                state.paintCacheKey = nil
                didMutate = true
            }
            return
        }

        guard
            state.paintWidth != width || state.paintHeight != height
                || state.paintRecording != recording
        else {
            return
        }

        let cacheKey = paintCacheKey(
            recording: recording,
            width: width,
            height: height)
        metrics.recordingsHashed &+= 1
        metrics.paintPayloadBytesHashed &+= UInt64(recording.payload.count)
        let registered: RegisteredPaint
        if let cached = cacheDelta.paintInsertions[cacheKey]?.first(where: {
            $0.recording == recording
        })
            ?? paintCache[cacheKey]?.first(where: {
                $0.recording == recording
            })
        {
            registered = cached.registered
            metrics.contentCacheHits &+= 1
        } else {
            guard let textSystem = semanticContext?.services.textSystem else {
                throw LayerError.backendFailure(
                    detail: "paint publication has no semantic text system")
            }
            registered = try PaintRegistration.register(
                recording,
                width: width,
                height: height,
                in: context,
                textSystem: textSystem
            )
            cacheDelta.paintInsertions[cacheKey, default: []].append(
                PaintCacheEntry(
                    recording: recording,
                    registered: registered,
                    acceptedReferenceCount: 0))
            metrics.contentRegistrations &+= 1
            metrics.registrationsCreated &+= 1
        }
        stagePaintReferenceRemoval(
            for: state,
            cacheDelta: &cacheDelta)
        cacheDelta.paintReferenceChanges.append(
            PaintReferenceChange(
                key: cacheKey,
                recording: recording,
                delta: 1))
        var update = registered.update
        let canLocalize =
            state.paintWidth == width
            && state.paintHeight == height
            && !state.paintRecording.isEmpty
        if canLocalize, let damage = snapshot.paintDamage {
            update.contentDamage = [damage]
            metrics.localizedPaintUpdates &+= 1
            metrics.damageRegions &+= 1
        } else {
            update.contentDamage = nil
            metrics.fullPaintUpdates &+= 1
        }
        transaction.mutations.append(
            .properties(
                layer: state.layer.id,
                update
            ))
        state.paintWidth = width
        state.paintHeight = height
        state.paintRecording = recording
        state.paintCacheKey = cacheKey
        didMutate = true
        metrics.paintBytes &+=
            UInt64(recording.payload.count)
            &+ UInt64(recording.commands.count)
            &* UInt64(MemoryLayout<PaintCommand>.stride)
    }

    /// Publish a client surface as the layer's content. A new frame of the same
    /// surface republishes the content with full damage, which is what makes
    /// the renderer sample it; the layer's drawing, if it had one, is released.
    func publishExternal(
        snapshot: ViewLayerSnapshot,
        state: inout VisualLayerCache,
        transaction: inout LayerTransaction,
        cacheDelta: inout PublicationCacheDelta,
        didMutate: inout Bool
    ) {
        guard snapshot.external != state.external else { return }
        var update: LayerPropertyUpdate
        if let external = snapshot.external {
            // Surface lifetime belongs to the host's external-image service,
            // not to the layer, so the content holds no lifetime reference.
            update = LayerPropertyUpdate(
                content: .external(ClientSurfaceContent(handle: external.surfaceID)))
            // A new frame of the surface the layer already shows damages the
            // whole layer: the content itself names nothing new.
            if state.external?.surfaceID == external.surfaceID {
                update.contentDamage = [
                    Rect(
                        x: 0, y: 0, width: snapshot.frame.width, height: snapshot.frame.height)
                ]
            }
        } else {
            update = LayerPropertyUpdate(content: LayerContent.none)
        }
        stagePaintReferenceRemoval(for: state, cacheDelta: &cacheDelta)
        transaction.mutations.append(.properties(layer: state.layer.id, update))
        state.paintWidth = nil
        state.paintHeight = nil
        state.paintRecording = PaintRecording()
        state.paintCacheKey = nil
        state.external = snapshot.external
        didMutate = true
    }

    func stagePaintReferenceRemoval(
        for state: VisualLayerCache,
        cacheDelta: inout PublicationCacheDelta
    ) {
        guard
            let key = state.paintCacheKey,
            !state.paintRecording.isEmpty
        else { return }
        cacheDelta.paintReferenceChanges.append(
            PaintReferenceChange(
                key: key,
                recording: state.paintRecording,
                delta: -1))
    }

    func applyPaintCacheDelta(
        _ cacheDelta: PublicationCacheDelta
    ) {
        var touchedKeys = Set(cacheDelta.paintInsertions.keys)
        for (key, entries) in cacheDelta.paintInsertions {
            paintCache[key, default: []].append(contentsOf: entries)
            retainedPaintRegistrationCountStorage += entries.count
        }
        for change in cacheDelta.paintReferenceChanges {
            touchedKeys.insert(change.key)
            guard
                let index = paintCache[change.key]?.firstIndex(where: {
                    $0.recording == change.recording
                })
            else {
                preconditionFailure("accepted paint reference has no cache entry")
            }
            paintCache[change.key]?[index].acceptedReferenceCount += change.delta
        }
        for key in touchedKeys {
            let countBeforeReclamation = paintCache[key]?.count ?? 0
            paintCache[key]?.removeAll {
                precondition(
                    $0.acceptedReferenceCount >= 0,
                    "paint cache reference count became negative")
                return $0.acceptedReferenceCount == 0
            }
            retainedPaintRegistrationCountStorage -=
                countBeforeReclamation - (paintCache[key]?.count ?? 0)
            if paintCache[key]?.isEmpty == true {
                paintCache[key] = nil
            }
        }
        precondition(
            retainedPaintRegistrationCountStorage >= 0,
            "retained paint registration count became negative")
    }

    func paintCacheKey(
        recording: PaintRecording,
        width: Float,
        height: Float
    ) -> PaintCacheKey {
        var hasher = Hasher()
        hasher.combine(recording.commands.count)
        hasher.combine(recording.payload.count)
        for command in recording.commands {
            hasher.combine(command.kind)
            hasher.combine(command.flags.rawValue)
            hasher.combine(command.shading)
            hasher.combine(command.blend.rawValue)
            hasher.combine(command.x.bitPattern)
            hasher.combine(command.y.bitPattern)
            hasher.combine(command.w.bitPattern)
            hasher.combine(command.h.bitPattern)
            hasher.combine(command.radius.bitPattern)
            hasher.combine(command.strokeWidth.bitPattern)
            hasher.combine(command.fontSize.bitPattern)
            hasher.combine(command.alpha.bitPattern)
            hasher.combine(command.blurSigma.bitPattern)
            hasher.combine(command.saturation.bitPattern)
            hasher.combine(command.color.r.bitPattern)
            hasher.combine(command.color.g.bitPattern)
            hasher.combine(command.color.b.bitPattern)
            hasher.combine(command.color.a.bitPattern)
            hasher.combine(command.imageHandle)
            hasher.combine(command.textLayoutHandle)
            hasher.combine(command.effectHandle)
            hasher.combine(command.payloadOffset)
            hasher.combine(command.payloadLength)
            hasher.combine(command.transformA.bitPattern)
            hasher.combine(command.transformB.bitPattern)
            hasher.combine(command.transformC.bitPattern)
            hasher.combine(command.transformD.bitPattern)
            hasher.combine(command.transformTX.bitPattern)
            hasher.combine(command.transformTY.bitPattern)
        }
        for byte in recording.payload {
            hasher.combine(byte)
        }
        for source in recording.shaderSources { hasher.combine(source) }
        for layout in recording.textLayouts {
            hasher.combine(layout.text)
            hasher.combine(layout.lines.count)
        }
        return PaintCacheKey(
            widthBits: width.bitPattern,
            heightBits: height.bitPattern,
            digest: hasher.finalize())
    }
}
