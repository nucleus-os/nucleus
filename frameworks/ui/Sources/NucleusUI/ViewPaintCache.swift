internal import Layers

internal import struct NucleusGraphics.Color
internal import enum NucleusGraphics.PaintBlendMode
internal import struct NucleusGraphics.PaintCommand
internal import struct NucleusGraphics.PaintCommandFlags
internal import enum NucleusGraphics.PaintCommandKind
internal import enum NucleusGraphics.PaintShading

extension ViewLayerPublisher {
    /// The pending table, accepted table and entry use the same immutable key.
    final class PaintCacheKey: Hashable {
        let width: Float
        let height: Float
        let recording: PaintRecording
        let digest: Int
        let ink: UInt64

        init(width: Float, height: Float, recording: PaintRecording, digest: Int, ink: UInt64) {
            self.width = width
            self.height = height
            self.recording = recording
            self.digest = digest
            self.ink = ink
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(width.bitPattern)
            hasher.combine(height.bitPattern)
            hasher.combine(digest)
        }

        static func == (lhs: PaintCacheKey, rhs: PaintCacheKey) -> Bool {
            if lhs === rhs { return true }
            guard lhs.digest == rhs.digest, lhs.ink == rhs.ink,
                lhs.width.bitPattern == rhs.width.bitPattern,
                lhs.height.bitPattern == rhs.height.bitPattern
            else { return false }
            if lhs.ink == 0 { return lhs.recording == rhs.recording }
            // Only the label owns the source ranges and the widths at
            // which it needs to reflow. The registration owns the anchor.
            return lhs.recording.anchoring?.anchor == rhs.recording.anchoring?.anchor
                && lhs.recording.commands == rhs.recording.commands
                && lhs.recording.textLayouts[0].storage?.generation
                    == rhs.recording.textLayouts[0].storage?.generation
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
        /// During acceptance only. Nil until this entry participates, then
        /// true if any of its departing users edited a label.
        var pendingEdit: Bool?

        init(_ key: PaintCacheKey, _ content: PaintContent) {
            self.key = key
            self.content = content
        }
    }

    struct PaintReferenceChange {
        enum Kind {
            case acquire, release, editLabel
        }
        let entry: PaintCacheEntry
        let kind: Kind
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
        let recording = snapshot.recording
        let ink = recording.anchoredLayout?.inkExtent
        let width = ink.map { Float($0.width) } ?? Float(snapshot.frame.width)
        let height = ink.map { Float($0.height) } ?? Float(snapshot.frame.height)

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
        let ink = recording.anchoredLayout?.inkIdentity ?? 0
        let cacheKey = PaintCacheKey(
            width: width, height: height, recording: recording,
            digest: ink == 0
                ? recording.retainedDigest ?? recording.paintDigest()
                : Int(truncatingIfNeeded: ink),
            ink: ink)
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
        if let previous {
            cacheDelta.change(previous, editedLabel ? .editLabel : .release)
        }
        cacheDelta.change(entry, .acquire)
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
        if let entry = state.paint { cacheDelta.change(entry, .release) }
    }

    func applyPaintCacheDelta(
        _ cacheDelta: PublicationCacheDelta
    ) -> UInt64 {
        for (key, entry) in cacheDelta.paintInsertions { paintCache[key] = entry }
        // Settle every new user before recycling any old entry. An entry
        // evicted by one edit can be acquired by another in this transaction.
        for change in cacheDelta.paintReferenceChanges {
            let entry = change.entry
            entry.users += change.kind == .acquire ? 1 : -1
            entry.pendingEdit = change.kind == .editLabel || entry.pendingEdit == true
        }
        var evicted = recentLabels.expire(
            for: semanticContext?.services.textSystem.layoutGeneration)
        var reconciled: UInt64 = 0
        for change in cacheDelta.paintReferenceChanges {
            let entry = change.entry
            guard let edited = entry.pendingEdit else { continue }
            entry.pendingEdit = nil
            reconciled += 1
            precondition(entry.users >= 0, "paint reference count became negative")
            guard entry.users == 0 else { continue }
            if edited, let old = recentLabels.remember(entry), old.users == 0 {
                evicted.append(old)
            }
            if !entry.recent { paintCache[entry.key] = nil }
        }
        for old in evicted where !old.recent && old.users == 0 { paintCache[old.key] = nil }
        return reconciled
    }

}

extension PaintRecording {
    func paintDigest() -> Int {
        var hasher = Hasher()
        // A plain text command has no path, shader or image data. A
        // collision still compares the complete recording.
        if commands.count == 1, commands[0].kind == .textLayout, textLayouts.count == 1 {
            hasher.combine(textLayouts[0].text)
            hasher.combine(commands[0].w)
            hasher.combine(commands[0].h)
            hasher.combine(commands[0].color.r)
            hasher.combine(commands[0].color.g)
            hasher.combine(commands[0].color.b)
            hasher.combine(commands[0].color.a)
            return hasher.finalize()
        }
        hasher.combine(commands.count)
        hasher.combine(payload.count)
        for command in commands {
            hasher.combine(command.kind)
            hasher.combine(command.flags.rawValue)
            hasher.combine(command.shading)
            hasher.combine(command.blend.rawValue)
            // A digest mismatch rules out equality. Hash floats by value
            // so both signs of zero agree, as they do in PaintCommand.
            hasher.combine(command.x)
            hasher.combine(command.y)
            hasher.combine(command.w)
            hasher.combine(command.h)
            hasher.combine(command.radius)
            hasher.combine(command.strokeWidth)
            hasher.combine(command.fontSize)
            hasher.combine(command.alpha)
            hasher.combine(command.blurSigma)
            hasher.combine(command.saturation)
            hasher.combine(command.color.r)
            hasher.combine(command.color.g)
            hasher.combine(command.color.b)
            hasher.combine(command.color.a)
            hasher.combine(command.imageHandle)
            hasher.combine(command.textLayoutHandle)
            hasher.combine(command.effectHandle)
            hasher.combine(command.payloadOffset)
            hasher.combine(command.payloadLength)
            hasher.combine(command.transformA)
            hasher.combine(command.transformB)
            hasher.combine(command.transformC)
            hasher.combine(command.transformD)
            hasher.combine(command.transformTX)
            hasher.combine(command.transformTY)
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
