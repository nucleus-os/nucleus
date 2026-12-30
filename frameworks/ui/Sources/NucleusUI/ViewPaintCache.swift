internal import Layers

internal import struct NucleusGraphics.Color
internal import enum NucleusGraphics.PaintBlendMode
internal import struct NucleusGraphics.PaintCommand
internal import struct NucleusGraphics.PaintCommandFlags
internal import enum NucleusGraphics.PaintCommandKind
internal import enum NucleusGraphics.PaintShading

extension ViewLayerPublisher {
    struct PaintCacheKey: Hashable {
        let width: Float
        let height: Float
        let recording: PaintRecording
        let digest: Int

        func hash(into hasher: inout Hasher) {
            hasher.combine(width.bitPattern)
            hasher.combine(height.bitPattern)
            hasher.combine(digest)
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.digest == rhs.digest && lhs.width.bitPattern == rhs.width.bitPattern
                && lhs.height.bitPattern == rhs.height.bitPattern
                && lhs.recording == rhs.recording
        }

        var labelGeneration: TextSystem.LayoutGeneration? {
            guard recording.commands.count == 1, let command = recording.commands.first,
                command.kind == .textLayout, command.overridesForeground,
                recording.payload.isEmpty, recording.shaderSources.isEmpty,
                recording.textLayouts.count == 1, let layout = recording.textLayouts.first,
                layout.numberOfLines == 1, layout.text.utf8.count <= 64,
                (layout.font.descriptor.familyName?.utf8.count ?? 0) <= 64
            else { return nil }
            return layout.storage?.generation
        }
    }

    /// Locally interned. Every appearance and every pending change uses
    /// this identity once the recording has been compared at lookup.
    final class PaintCacheEntry {
        let key: PaintCacheKey
        let content: PaintContent
        var users = 0
        var recent = false

        init(_ key: PaintCacheKey, _ content: PaintContent) {
            self.key = key
            self.content = content
        }
    }

    struct PaintReferenceChange {
        let entry: PaintCacheEntry
        var delta = 0
        var edited = false

        mutating func add(_ count: Int, edited: Bool) {
            delta += count
            self.edited = self.edited || edited
        }
    }

    /// A label changing value can come back to this value. Removing a
    /// view alone does not populate the history. Eviction only drops the
    /// history's claim, never that of a currently displayed layer.
    struct LabelPaints {
        let capacity: Int
        private var entries: [PaintCacheEntry] = []
        private var oldest = 0
        private var generation: TextSystem.LayoutGeneration?

        init(capacity: Int = 4096) {
            precondition(capacity > 0)
            self.capacity = capacity
        }

        mutating func expire(for current: TextSystem.LayoutGeneration?) -> [PaintCacheEntry] {
            guard current != generation else { return [] }
            generation = current
            let old = entries
            for entry in old { entry.recent = false }
            entries = []
            oldest = 0
            return old
        }

        mutating func remember(_ entry: PaintCacheEntry) -> PaintCacheEntry? {
            guard !entry.recent, let generation, entry.key.labelGeneration == generation
            else { return nil }
            entry.recent = true
            guard entries.count == capacity else {
                entries.append(entry)
                return nil
            }
            let old = entries[oldest]
            entries[oldest] = entry
            oldest = (oldest + 1) % capacity
            old.recent = false
            return old
        }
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
            if state.paint != nil {
                stagePaintReferenceRemoval(
                    for: state,
                    cacheDelta: &cacheDelta)
                transaction.mutations.append(
                    .properties(
                        layer: state.layer.id,
                        LayerPropertyUpdate(content: LayerContent.none)
                    ))
                state.paint = nil
                didMutate = true
            }
            return
        }

        let sameSize = state.paint?.key.width == width && state.paint?.key.height == height
        if sameSize, state.paint?.key.recording == recording { return }

        let entry = try bind(
            recording, width: width, height: height, replacing: state.paint,
            editedLabel: sameSize && snapshot.view is Label,
            cacheDelta: &cacheDelta, metrics: &metrics)
        var update = LayerPropertyUpdate(content: .paint(entry.content))
        if sameSize, let damage = snapshot.paintDamage {
            update.contentDamage = [damage]
            metrics.localizedPaintUpdates &+= 1
            metrics.damageRegions &+= 1
        } else {
            metrics.fullPaintUpdates &+= 1
        }
        transaction.mutations.append(.properties(layer: state.layer.id, update))
        state.paint = entry
        didMutate = true
    }

    func bind(
        _ recording: PaintRecording, width: Float, height: Float,
        replacing previous: PaintCacheEntry?,
        editedLabel: Bool, cacheDelta: inout PublicationCacheDelta,
        metrics: inout ViewPublicationMetrics
    ) throws(LayerError) -> PaintCacheEntry {
        let cacheKey = PaintCacheKey(
            width: width, height: height, recording: recording,
            digest: recording.retainedDigest ?? recording.paintDigest())
        if recording.retainedDigest == nil {
            metrics.recordingsHashed &+= 1
            metrics.paintPayloadBytesHashed &+= UInt64(recording.payload.count)
        }
        let entry: PaintCacheEntry
        if let cached = paintCache[cacheKey] ?? cacheDelta.paintInsertions[cacheKey] {
            entry = cached
            metrics.contentCacheHits &+= 1
        } else {
            guard let textSystem = semanticContext?.services.textSystem else {
                throw LayerError.backendFailure(
                    detail: "paint publication has no semantic text system")
            }
            let started = ViewPublicationMetrics.measureTime ? ContinuousClock.now : nil
            let registered = try PaintRegistration.register(
                recording,
                width: width,
                height: height,
                in: context,
                textSystem: textSystem
            )
            if let started {
                metrics.registrationNs &+= UInt64(started.duration(to: .now) / .nanoseconds(1))
            }
            guard let content = registered.content else {
                preconditionFailure("An empty recording cannot enter the paint cache")
            }
            entry = PaintCacheEntry(cacheKey, content)
            cacheDelta.paintInsertions[cacheKey] = entry
            metrics.contentRegistrations &+= 1
            metrics.registrationsCreated &+= 1
        }
        if let previous { cacheDelta.change(previous, by: -1, edited: editedLabel) }
        cacheDelta.change(entry, by: 1)
        metrics.paintBytes &+=
            UInt64(recording.payload.count)
            &+ UInt64(recording.commands.count)
            &* UInt64(MemoryLayout<PaintCommand>.stride)
        return entry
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
        state.paint = nil
        state.external = snapshot.external
        didMutate = true
    }

    func stagePaintReferenceRemoval(
        for state: VisualLayerCache,
        cacheDelta: inout PublicationCacheDelta
    ) {
        if let entry = state.paint { cacheDelta.change(entry, by: -1) }
    }

    func applyPaintCacheDelta(
        _ cacheDelta: PublicationCacheDelta
    ) {
        for (key, entry) in cacheDelta.paintInsertions { paintCache[key] = entry }
        // Settle every new user before recycling any old entry. An entry
        // evicted by one edit can be acquired by another in this transaction.
        for change in cacheDelta.paintReferenceChanges.values {
            change.entry.users += change.delta
            precondition(change.entry.users >= 0, "paint reference count became negative")
        }
        var evicted = recentLabels.expire(
            for: semanticContext?.services.textSystem.layoutGeneration)
        for change in cacheDelta.paintReferenceChanges.values where change.entry.users == 0 {
            let entry = change.entry
            if change.edited, let old = recentLabels.remember(entry), old.users == 0 {
                evicted.append(old)
            }
            if !entry.recent { paintCache[entry.key] = nil }
        }
        for old in evicted where !old.recent && old.users == 0 { paintCache[old.key] = nil }
    }

}

extension PaintRecording {
    func paintDigest() -> Int {
        var hasher = Hasher()
        hasher.combine(commands.count)
        hasher.combine(payload.count)
        for command in commands {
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
        for byte in payload {
            hasher.combine(byte)
        }
        for source in shaderSources { hasher.combine(source) }
        for layout in textLayouts {
            hasher.combine(layout.text)
            hasher.combine(layout.lines.count)
        }
        return hasher.finalize()
    }
}
