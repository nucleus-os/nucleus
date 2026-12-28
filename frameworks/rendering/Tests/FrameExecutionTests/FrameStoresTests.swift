import FramePlanning
import NucleusGraphics
import NucleusRendering
import RenderModel
import Testing

@testable import FrameExecution

/// Whatever becomes of the images behind it, a frame shows its scene. Images
/// are kept, give way, find no room and go out of date while a scene changes,
/// and each frame has to match a redraw that keeps nothing.
@MainActor @Suite struct FrameStoresTests {
    private struct Random {
        var state: UInt64
        mutating func next(_ bound: UInt64) -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_88
            return (state >> 33) % bound
        }
    }

    /// What a run met.
    private struct Met {
        var repaired = 0
        /// Frames drawn over the image of the stationary stack, and those that
        /// read pixels of it an earlier one drew.
        var stacked = 0
        var reused = 0
        /// Backdrops drawn into that image, and the filters taken for them.
        var stackedBackdrops = 0
        var stackedFilters = 0
        /// Frames that read pixels of a backdrop there which an earlier one
        /// drew.
        var spared = 0
        /// Materials drawn from what the output kept of them, all or a part of
        /// it, and those filtered whole.
        var resident = 0
        var mended = 0
        var filtered = 0
        /// Filters taken before the window of their material drew.
        var behindWindow = 0
        var unchanged = 0
        var evicted: UInt64 = 0
        var refused = 0
        /// Frames that a device without memory kept from being drawn.
        var denied = 0
        /// Recordings the device did not take, and those it took only the
        /// paintings of.
        var lost = 0
        var painted = 0
        var held = 0
        var locked = 0
        var stale: Set<FrameGenerations.Staleness> = []
    }

    /// A scene that changes at random, shown on one output.
    @MainActor private final class Lane {
        private static let client = FrameBench.client
        /// The layers that show the client: all of the output, and a window.
        private static let clientLayers: [UInt64] = [1, 7]
        /// The painting that keeps a texture, and the one drawn in place.
        private static let paintedLayers: [UInt64] = [5, 6]
        private static let backdrops: [UInt64] = [10, 11]
        private static let material: UInt64 = 10
        private static let top: UInt64 = 12

        let bench: FrameBench
        let device: SymbolicDevice
        let isDirect: Bool
        private(set) var met = Met()
        private var random: Random
        private var cells = [UInt64](repeating: 1, count: 16 * 16)
        private var paintings: [UInt64: [PaintCommand]] = [:]
        private var sizes: [UInt64: Bounds] = [:]
        /// How far from the output's corner a layer can begin, in points.
        private let reach: UInt64
        /// Whether the material always shows. It comes and goes otherwise.
        private let keepsMaterial: Bool
        /// Whether the material is part of a window.
        private let isMaterialInWindow: Bool
        /// One in how many edits of a layer is of another than the topmost.
        private let stillness: UInt64
        private var showsMaterial: Bool
        private var isLocked = false
        private var lockGeneration: UInt64 = 0
        private var converts = false
        /// The display's image that shows the frame accepted last.
        private var shown: Int?

        /// Frames are drawn into the display's images where `isDirect`, as far
        /// as they can be.
        init(
            seed: UInt64, isDirect: Bool, side: UInt32 = 64, limits: ImageStorage.Limits,
            sharesPages: Bool = false, keepsMaterial: Bool = false,
            isMaterialInWindow: Bool = false, stillness: UInt64 = 4
        ) throws {
            self.isDirect = isDirect
            self.stillness = stillness
            self.keepsMaterial = keepsMaterial
            self.isMaterialInWindow = isMaterialInWindow
            showsMaterial = keepsMaterial
            random = Random(state: seed)
            reach = UInt64(side) * 4 / 5 - 15
            bench = try FrameBench(
                side: side, scale: 1.25, limits: limits, sharesPages: sharesPages)
            let whole = Bounds(w: Float(side), h: Float(side))
            sizes[1] = whole
            device = SymbolicDevice(bench)
            device.commit(Self.client, cells, width: 16)
            for id in Self.paintedLayers {
                paintings[id] = [
                    PaintCommand(
                        kind: .rect, x: 1, y: 2, w: 10, h: 9, saturation: id == 5 ? 0.5 : 1),
                    PaintCommand(kind: .roundedRect, x: 14, y: 12, w: 9, h: 8, radius: 3),
                ]
            }
            try publish { change in
                var base = LayerPropertyUpdate(nodeId: 1)
                base.contentSample = Self.sample(over: whole)
                change.propertyUpdates = [base]
                for id in 4...Self.top where !isDirect || !Self.backdrops.contains(id) {
                    add(id, to: &change)
                }
            }
        }

        private static func sample(over size: Bounds) -> ContentSample {
            ContentSample(
                sourceSurfaceId: client, srcSize: (16, 16), logicalSize: size,
                opaqueFullSurface: true)
        }

        private func register(_ commands: [PaintCommand]) -> PaintContentHandle {
            bench.store.resourceHost.paintContents.register(commands, width: 26, height: 22)
        }

        /// One shows inside a window, clipped with it, and so does the material
        /// where that has one.
        private func parent(of id: UInt64) -> UInt64 {
            id == 9 || id == Self.material && isMaterialInWindow ? 8 : 0
        }

        private func add(_ id: UInt64, to change: inout Transaction) {
            var layer = FrameBench.layer(
                id, x: Float(id * 19 % 31), y: Float(id * 29 % 33), w: 26, h: 22)
            var style = LayerPropertyUpdate(nodeId: id)
            switch id {
            case 4:
                layer.visualStyle = VisualStyle(
                    backgroundColor: Color(0.3, 0.7, 0.2, 0.8),
                    shadow: LayerShadow(
                        offsetX: 3, offsetY: 4, blurRadius: 4, color: Color(0, 0, 0, 0.6)))
                style.cornerRadii = (6, 2, 9, 4)
            case 5, 6: layer.initialContent = .paint(register(paintings[id]!))
            case 7:
                layer.initialContent = .external(ClientSurfaceID(raw: UInt32(Self.client)))
                style.contentSample = Self.sample(over: layer.bounds)
            case 8:
                layer.role = .windowRoot
                layer.visualStyle = VisualStyle(backgroundColor: Color(0.9, 0.6, 0.3, 1))
            case 10, 11:
                layer.backdropAttachment = BackdropAttachment(
                    materialRole: .default, clearBlurSigma: id == 11 ? 2 : nil,
                    blendingMode: .behindWindow, state: .active, appearance: .auto,
                    emphasized: false, mask: .none, shape: .rect((0, 0, 26, 22)))
                if id == Self.material { style.opacity = showsMaterial ? 1 : 0 }
            default:
                layer.visualStyle = VisualStyle(
                    backgroundColor: Color(0.1, Float(id) / 16, 0.8, 0.5))
            }
            sizes[id] = layer.bounds
            change.created.append(layer)
            change.inserted.append(
                LayerInserted(nodeId: id, parentId: parent(of: id), index: .max))
            change.propertyUpdates.append(style)
        }

        // MARK: - Changes

        private func publish(_ edits: (inout Transaction) -> Void = { _ in }) throws {
            try bench.publish(
                lock: isLocked ? [SymbolicDevice.output: []] : nil,
                lockGeneration: lockGeneration, edits)
            device.release(bench.dropped)
        }

        private func setLocked(_ locked: Bool) throws {
            isLocked = locked
            lockGeneration += 1
            try publish()
        }

        private func toggleMaterial() throws {
            showsMaterial.toggle()
            try publish { change in
                var update = LayerPropertyUpdate(nodeId: Self.material)
                update.opacity = showsMaterial ? 1 : 0
                change.propertyUpdates = [update]
            }
        }

        /// Two opposite cells of the client's surface change.
        private func editClient() throws {
            let x = Int(random.next(16))
            let y = Int(random.next(16))
            let changed = [(x, y), (15 - x, 15 - y)]
            for (x, y) in changed { cells[y * 16 + x] += 1 }
            device.commit(Self.client, cells, width: 16)
            try publish { change in
                change.propertyUpdates = Self.clientLayers.map { layer in
                    guard let size = sizes[layer] else { preconditionFailure("no such layer") }
                    var update = LayerPropertyUpdate(nodeId: layer)
                    update.content = .external(ClientSurfaceID(raw: UInt32(Self.client)))
                    // With the neighbors that filtering blends in.
                    update.contentDamage = changed.map { x, y in
                        RenderRect(
                            x: Float(x - 1) * size.w / 16, y: Float(y - 1) * size.h / 16,
                            w: 3 * size.w / 16, h: 3 * size.h / 16)
                    }
                    return update
                }
            }
        }

        /// A painting's second command moves or takes another color.
        private func editPainting() throws {
            let layer = Self.paintedLayers[Int(random.next(2))]
            guard var commands = paintings[layer] else { return }
            let old = commands[1]
            if random.next(2) == 0 {
                commands[1].x = Float(11 + random.next(6))
            } else {
                commands[1].color = Color(0, Float(random.next(255)) / 255, 0, 1)
            }
            let new = commands[1]
            paintings[layer] = commands
            let painting = register(commands)
            try publish { change in
                var update = LayerPropertyUpdate(nodeId: layer)
                update.content = .paint(painting)
                // With the neighbors that filtering blends in.
                let left = min(old.x, new.x) - 2
                update.contentDamage = [
                    RenderRect(
                        x: left, y: new.y - 2, w: max(old.x, new.x) + new.w + 2 - left,
                        h: new.h + 4)
                ]
                change.propertyUpdates = [update]
            }
        }

        private func editLayer() throws {
            func length(_ bound: UInt64) -> Float { Float(random.next(bound * 10)) / 10 }
            // Most often only the topmost layer moves, over a stack that stays.
            if random.next(stillness) != 0 {
                let position = Point2D(x: length(reach), y: length(reach))
                try publish { change in
                    var update = LayerPropertyUpdate(nodeId: Self.top)
                    update.position = position
                    change.propertyUpdates = [update]
                }
                return
            }
            var id = 3 + random.next(Self.top - 2)
            if isDirect, Self.backdrops.contains(id) { id -= 2 }
            var update = LayerPropertyUpdate(nodeId: id)
            var change = Transaction(contextId: compositorContextId)
            switch random.next(6) {
            case 0: update.position = Point2D(x: length(reach), y: length(reach))
            case 1: update.opacity = Float(random.next(5)) / 4
            case 2:
                change.detached = [LayerDetached(nodeId: id)]
                change.inserted = [
                    LayerInserted(
                        nodeId: id, parentId: parent(of: id),
                        index: random.next(2) == 0 ? 0 : .max)
                ]
            case 3:
                update.clip = .some(
                    random.next(4) == 0
                        ? nil
                        : RenderClip(
                            rect: (length(8), length(8), 5 + length(18), 5 + length(14)),
                            radii: (0, 0, 0, 0), antiAlias: false, transform: .identity))
            case 4:
                let scale = 0.7 + Float(random.next(12)) / 20
                update.transform = .scale(scale, scale, 1)
            default:
                guard !Self.paintedLayers.contains(id) else { break }
                let size = Bounds(w: 6 + length(40), h: 6 + length(40))
                sizes[id] = size
                update.bounds = size
                if Self.clientLayers.contains(id) { update.contentSample = Self.sample(over: size) }
            }
            change.propertyUpdates = [update]
            try publish { $0 = change }
        }

        private func edit() throws {
            switch random.next(8) {
            case 0: try editClient()
            case 1: try editPainting()
            default: try editLayer()
            }
        }

        // MARK: - Frames

        /// Prepare a frame, then have what it was prepared from move on in
        /// `way`. It may not be drawn, and comes to nothing.
        func outdate(_ way: FrameGenerations.Staleness) throws {
            let frame = try bench.prepare(isDirect: isDirect)
            switch way {
            case .device:
                device.lose()
                shown = nil
            case .output:
                converts.toggle()
                bench.admission.setColor(
                    outputID: SymbolicDevice.output, converts ? (.sRGBDefault, 8) : nil)
            case .lock: try setLocked(!isLocked)
            case .resources: try editClient()
            case .history: bench.content.stores.refuse(SymbolicDevice.output)
            }
            #expect(bench.admission.staleness(of: frame, holding: bench.content) == way)
            device.release(bench.admission.release(outputID: SymbolicDevice.output))
            met.stale.insert(way)
        }

        /// Change the scene and what the images behind it hold, then show it.
        /// `denies` says whether the device can be out of memory.
        func step(denies: Bool = false) throws {
            // What the images take is counted for as long as they exist.
            let storage = bench.content.storage
            #expect(device.existingBytes() <= storage.takenBytes)
            #expect(storage.takenBytes <= storage.limits.ceiling)
            if !isDirect, !keepsMaterial, random.next(12) == 0 {
                try toggleMaterial()
            } else {
                try edit()
            }
            if random.next(6) == 0 {
                let ways = FrameGenerations.Staleness.allCases
                let way = ways[Int(random.next(UInt64(ways.count)))]
                // A locked output draws no client.
                try outdate(way == .resources && isLocked ? .lock : way)
            } else if random.next(isLocked ? 3 : 16) == 0 {
                try setLocked(!isLocked)
            }
            device.pendingAcquires = random.next(8) == 0 ? [Self.client] : []
            device.lacksStack = random.next(8) == 0
            device.isFull = denies && random.next(2) == 0
            // The system that is out of memory got back what it could, so the
            // frame needs images made.
            if device.isFull { bench.content.storage.relieve() }
            try show(random.next(10) == 0 ? .refused : .accepted)
            device.isFull = false
            device.finish(allBut: Int(random.next(3)))
            if random.next(8) == 0 {
                let evictions = bench.content.storage.evictions
                bench.content.storage.relieve()
                met.evicted += bench.content.storage.evictions - evictions
            }
        }

        /// Show the scene, once there is room for it, and compare it.
        func show(_ ending: FrameEnding = .accepted) throws {
            var isLost = random.next(8) == 0
            for attempt in 0..<4 {
                let frame = try bench.prepare(isDirect: isDirect)
                if frame.drawsNothingNew {
                    let shown = try #require(shown, "nothing shows the scene")
                    bench.content.compositions.adoptUnchanged(frame)
                    device.release(
                        bench.admission.settleUnchanged(outputID: SymbolicDevice.output))
                    met.unchanged += 1
                    try compare(shown, with: "an image that lacks nothing")
                    return
                }
                let slot = Int(random.next(3))
                guard let drawing = try device.record(frame, slot: slot) else {
                    // It is still due, with its damage. The device finishes,
                    // and what it read can give way.
                    #expect(attempt < 3, "no room for the scene alone")
                    device.release(bench.admission.release(outputID: SymbolicDevice.output))
                    if device.isFull { met.denied += 1 } else { met.refused += 1 }
                    device.isFull = false
                    device.finish()
                    continue
                }
                if isLost {
                    // The device does not take the recording, so nothing it
                    // drew is anywhere. A device that takes paintings by
                    // themselves can have those, as it does every other time.
                    isLost = false
                    if met.lost <= met.painted {
                        device.discard()
                        met.lost += 1
                    } else {
                        device.discardAllButPaintings()
                        met.painted += 1
                    }
                    device.release(bench.admission.release(outputID: SymbolicDevice.output))
                    continue
                }
                if let group = drawing.scene.group {
                    met.stacked += 1
                    if !group.read.subtracting(group.write).isEmpty { met.reused += 1 }
                    for pass in group.materialize.passes {
                        switch pass {
                        case .backdrop: met.stackedBackdrops += 1
                        case .filter: met.stackedFilters += 1
                        case .clear, .restore, .draw: break
                        }
                    }
                    let kept = group.read.subtracting(group.write)
                    if let prefix = frame.prefix,
                        frame.plan.resourceSummary.backdrops.contains(where: {
                            $0.operation < prefix.end
                                && !kept.intersection(Region($0.writes)).isEmpty
                        })
                    {
                        met.spared += 1
                    }
                    #expect(
                        frame.prefix?.clients.isDisjoint(with: device.pendingAcquires) == true,
                        "content that waits for its producer was kept")
                }
                /// What is filtered for each material, by its operation.
                var written: [Int: RegionRect] = [:]
                for case .filter(let filtering) in drawing.scene.composition.passes {
                    let material = filtering.material
                    written[material.operation] = filtering.writes
                    if material.source < material.operation { met.behindWindow += 1 }
                }
                for case .backdrop(let backdrop) in drawing.scene.composition.passes {
                    guard let blur = backdrop.filter.blur else { continue }
                    let shown = blur.filtered(
                        under: backdrop.filter.writes, width: backdrop.output.width,
                        height: backdrop.output.height)
                    switch written[backdrop.operation] {
                    case nil: met.resident += 1
                    case shown: met.filtered += 1
                    default: met.mended += 1
                    }
                }
                if !frame.damage.full { met.repaired += 1 }
                if !device.pendingAcquires.isEmpty { met.held += 1 }
                if isLocked { met.locked += 1 }
                device.show(frame, drawing, ending)
                if ending == .accepted { shown = slot }
                try compare(
                    slot, with: frame.damage.full ? "a whole frame" : "\(frame.damage.repair)")
                return
            }
        }

        private func compare(_ slot: Int, with drawn: String) throws {
            let wanted = try device.redraw(bench.publication.scene, converts: converts)
            let symbols = device.targets[slot].symbols
            guard symbols != wanted,
                let first = zip(symbols, wanted).enumerated().first(where: { $1.0 != $1.1 })
            else { return }
            let width = Int(device.bounds.width)
            let count = zip(symbols, wanted).count { $0 != $1 }
            Issue.record(
                """
                \(count) pixels differ from the whole scene, the first at \
                (\(first.offset % width), \(first.offset / width)), after \(drawn)
                """)
        }
    }

    /// Keep a short redraw comparison in the edit loop for both painting
    /// paths, including frames where the device can refuse an allocation.
    @Test(arguments: [false, true])
    func movingPaintingsMatchARedraw(isDirect: Bool) throws {
        let lane = try Lane(
            seed: 2, isDirect: isDirect,
            limits: .init(budget: 44 << 10, ceiling: 50 << 10, stackSaving: 1))
        for _ in 0..<8 { try lane.step() }
        for _ in 0..<4 { try lane.step(denies: true) }
    }

    /// Every image can be drawn again, finds no room or goes out of date at
    /// any time, with frames still in the device's queue.
    @Test(arguments: [false, true], 1...8 as ClosedRange<UInt64>)
    func aFrameShowsItsSceneWhateverItsImagesDo(isDirect: Bool, seed: UInt64) throws {
        // Half of the runs have room to keep the stationary stack. The others
        // hold little more than one frame draws. Half of each draw paintings
        // on a page, and have room for one as well.
        let isTight = seed.isMultiple(of: 2)
        let sharesPages = seed > 4
        let page: UInt64 = sharesPages ? 256 : 0
        // The windows of these show for long enough to say anything.
        let isMaterialInWindow = [1, 4, 5].contains(seed)
        let lane = try Lane(
            seed: seed, isDirect: isDirect,
            limits: isTight
                ? .init(budget: (page + 44) << 10, ceiling: (page + 50) << 10, stackSaving: 1)
                : .init(budget: (page + 90) << 10, ceiling: (page + 120) << 10, stackSaving: 1),
            sharesPages: sharesPages, isMaterialInWindow: isMaterialInWindow)
        for _ in 0..<120 { try lane.step() }
        // The stores run short from the first denial on, and keep little.
        for _ in 0..<40 { try lane.step(denies: true) }
        // Every run meets what it is for.
        let met = lane.met
        #expect(met.repaired > 40)
        if !isDirect {
            #expect(
                met.resident > 0 && met.mended > 0 && met.filtered > 0,
                "\(met.resident) materials kept, \(met.mended) mended, \(met.filtered) filtered")
            #expect((met.behindWindow > 0) == isMaterialInWindow)
        }
        #expect(met.unchanged > 0)
        #expect(met.evicted > 0)
        #expect(met.lost > 0 && met.painted > 0)
        #expect(met.denied > 0)
        #expect(met.held > 0)
        #expect(met.locked > 0)
        #expect(met.stale.count > 2)
        #expect((lane.device.paintedOnPages > 0) == sharesPages)
        if isTight {
            // Where a page gives way, there is room for everything else.
            #expect(sharesPages || met.refused > 0)
        } else {
            #expect(met.stacked > met.reused && met.reused > 0)
            #expect(isDirect || met.stackedBackdrops > 0)
        }
    }

    /// Where a material takes in only a part of the output, a frame repairs
    /// that part, the rest or both.
    @Test(arguments: [3, 4] as [UInt64])
    func aFrameRepairsBesideAMaterial(seed: UInt64) throws {
        let lane = try Lane(
            seed: seed, isDirect: false, side: 192,
            limits: .init(budget: 1 << 20, ceiling: 2 << 20, stackSaving: 1),
            keepsMaterial: true, isMaterialInWindow: seed == 4)
        for _ in 0..<48 { try lane.step() }
        #expect(lane.met.repaired > 4)
        #expect(lane.met.resident > 0 && lane.met.mended > 0 && lane.met.filtered > 0)
    }

    /// Where hardly anything but the topmost layer moves, the image of the
    /// stack holds a material and a clear blur most of the time.
    @Test func aFrameShowsItsSceneOverAStackWithGlass() throws {
        var (backdrops, filters, spared) = (0, 0, 0)
        for seed in 1...4 as ClosedRange<UInt64> {
            let lane = try Lane(
                seed: seed, isDirect: false, side: 96,
                limits: .init(budget: 1 << 20, ceiling: 2 << 20, stackSaving: 1),
                keepsMaterial: true, isMaterialInWindow: seed.isMultiple(of: 2), stillness: 16)
            for _ in 0..<96 { try lane.step() }
            backdrops += lane.met.stackedBackdrops
            filters += lane.met.stackedFilters
            spared += lane.met.spared
        }
        #expect(
            backdrops > 40 && filters > 2 && spared > 20,
            "\(backdrops) backdrops, \(filters) filters, \(spared) frames that read a kept one")
    }

    /// Where all that a material samples stands still, the image of the stack
    /// keeps it as drawn. What moves over it then takes no part of it, also
    /// once what was filtered for it is gone.
    @Test(arguments: [nil, 2] as [Float?])
    func aStackKeepsABackdropThatStandsStill(sigma: Float?) throws {
        let bench = try FrameBench(
            side: 192, limits: .init(budget: 2 << 20, ceiling: 4 << 20, stackSaving: 1))
        let device = SymbolicDevice(bench)
        device.commit(FrameBench.client, [UInt64](1...256), width: 16)
        try bench.publish { change in
            var glass = FrameBench.layer(4, x: 20, y: 20, w: 120, h: 60)
            glass.backdropAttachment = BackdropAttachment(
                materialRole: .default, clearBlurSigma: sigma, blendingMode: .behindWindow,
                state: .active, appearance: .auto, emphasized: false, mask: .none,
                shape: .rect((0, 0, 120, 60)))
            // The material hides what lies beneath it. Its tint makes it cost
            // more to draw than the image does to read.
            var tint = FrameBench.layer(5, x: 20, y: 20, w: 120, h: 60)
            tint.visualStyle = VisualStyle(backgroundColor: Color(0, 0, 1, 0.25))
            var text = FrameBench.layer(6, x: 40, y: 30, w: 20, h: 10)
            text.visualStyle = VisualStyle(backgroundColor: Color(1, 1, 1, 0.5))
            change.created = [glass, tint, text]
            change.inserted = [4, 5, 6].map {
                LayerInserted(nodeId: $0, parentId: 0, index: .max)
            }
        }
        /// Move the text, show the scene and return what is drawn of its stack.
        func move(to x: Float) throws -> FrameComposition.Group {
            try bench.publish { change in
                var update = LayerPropertyUpdate(nodeId: 6)
                update.position = Point2D(x: x, y: 30)
                change.propertyUpdates = [update]
            }
            let frame = try bench.prepare()
            let drawing = try #require(try device.record(frame, slot: 0))
            device.show(frame, drawing)
            device.finish()
            #expect(
                try device.targets[0].symbols
                    == device.redraw(bench.publication.scene, converts: false))
            for pass in drawing.scene.composition.passes {
                switch pass {
                case .backdrop, .filter:
                    Issue.record("a backdrop of the stack is drawn over it")
                case .clear, .restore, .draw: break
                }
            }
            return try #require(drawing.scene.group)
        }
        func drawsBackdrop(_ group: FrameComposition.Group) -> Bool {
            group.materialize.passes.contains { if case .backdrop = $0 { true } else { false } }
        }
        let frame = try bench.prepare()
        let drawing = try #require(try device.record(frame, slot: 0))
        device.show(frame, drawing)
        device.finish()

        #expect(try drawsBackdrop(move(to: 60)))
        // A clear blur is drawn whole, and a material where it is wanted.
        #expect(try drawsBackdrop(move(to: 90)) == (sigma == nil))
        for x in [60, 40, 90] as [Float] {
            #expect(try move(to: x).write.isEmpty)
        }
    }

    /// A material is filtered again only where what lies beneath it changed.
    /// Losing what was filtered costs another filter and shows nothing else.
    @Test func aMaterialKeepsWhatItFiltered() throws {
        // No image of the stationary stack holds the material as well.
        let bench = try FrameBench(
            side: 192, limits: .init(budget: 1 << 20, ceiling: 2 << 20, stackSaving: 1 << 40))
        let device = SymbolicDevice(bench)
        device.commit(FrameBench.client, [UInt64](1...256), width: 16)
        let label: UInt64 = 5
        try bench.publish { change in
            var glass = FrameBench.layer(4, x: 20, y: 20, w: 120, h: 60)
            glass.backdropAttachment = BackdropAttachment(
                materialRole: .default, clearBlurSigma: nil, blendingMode: .behindWindow,
                state: .active, appearance: .auto, emphasized: false, mask: .none,
                shape: .rect((0, 0, 120, 60)))
            var text = FrameBench.layer(label, x: 40, y: 30, w: 20, h: 10)
            text.visualStyle = VisualStyle(backgroundColor: Color(1, 1, 1, 0.5))
            change.created = [glass, text]
            change.inserted = [4, label].map {
                LayerInserted(nodeId: $0, parentId: 0, index: .max)
            }
        }
        func edit(_ id: UInt64, _ edit: (inout LayerPropertyUpdate) -> Void) throws {
            try bench.publish { change in
                var update = LayerPropertyUpdate(nodeId: id)
                edit(&update)
                change.propertyUpdates = [update]
            }
        }
        /// Show the scene. Returns the material's pass, and what of the half
        /// size it filtered.
        func show() throws -> (backdrop: FrameComposition.Backdrop?, filtered: UInt64) {
            let frame = try bench.prepare()
            let drawing = try #require(try device.record(frame, slot: 0))
            device.show(frame, drawing)
            device.finish()
            #expect(
                try device.targets[0].symbols
                    == device.redraw(bench.publication.scene, converts: false))
            let backdrops = drawing.scene.composition.passes.compactMap {
                if case .backdrop(let backdrop) = $0 { backdrop } else { nil }
            }
            #expect(backdrops.count <= 1)
            let filtered = drawing.scene.composition.passes.reduce(UInt64(0)) {
                if case .filter(let filtering) = $1 { $0 + filtering.writes.pixelCount } else { $0 }
            }
            return (backdrops.first, filtered)
        }
        let whole = try show().filtered
        #expect(whole > 0)

        // What lies over the material changes, and nothing beneath it.
        try edit(label) { $0.position = Point2D(x: 60, y: 40) }
        var shown = try show()
        #expect(shown.backdrop != nil && shown.filtered == 0)

        // A small layer beneath it moves.
        try edit(3) { $0.position = Point2D(x: 100, y: 30) }
        shown = try show()
        #expect(shown.filtered > 0 && shown.filtered < whole)

        // Memory runs short, and what was filtered goes. The next frame that
        // draws any of the material filters all of it, for those that follow.
        let evictions = bench.content.storage.evictions
        bench.content.storage.relieve()
        #expect(bench.content.storage.evictions > evictions)
        try edit(label) { $0.position = Point2D(x: 62, y: 40) }
        #expect(try show().filtered == whole)
        try edit(label) { $0.position = Point2D(x: 60, y: 40) }
        #expect(try show().filtered == 0)

        // The output lets go of what no frame needed for a while.
        try edit(4) { $0.opacity = 0 }
        #expect(try show().backdrop == nil)
        let taken = bench.content.storage.takenBytes
        for step in 1..<CompositionRetention.heldFrames {
            #expect(bench.content.storage.takenBytes == taken, "after \(step) frames")
            try edit(label) { $0.position = Point2D(x: 60 + Float(step % 2), y: 40) }
            #expect(try show().backdrop == nil)
        }
        let half = CompositionFormat(width: 96, height: 96, range: .standard)
        #expect(bench.content.storage.takenBytes == taken - half.bytes)
        try edit(4) { $0.opacity = 1 }
        #expect(try show().filtered == whole)
    }

    /// A frame of what has moved on is not drawn, and the one after it shows
    /// the scene as it is.
    @Test(arguments: FrameGenerations.Staleness.allCases)
    func whatMovedOnIsNeverShown(way: FrameGenerations.Staleness) throws {
        let lane = try Lane(seed: 1, isDirect: false, limits: .init(deviceBytes: 0))
        try lane.show()
        try lane.outdate(way)
        try lane.show()
        try lane.outdate(way)
        try lane.show()
        #expect(lane.met.stale == [way])
    }
}
