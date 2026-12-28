import NucleusGraphics
internal import NucleusRendering
import RenderModel
import RendererVulkan
import Testing
import Vulkan
import VulkanC

@testable import CompositionVulkan
@testable import FrameExecution
@testable import FramePlanning

/// Frames the native renderer draws hold what drawing every operation of the
/// scene alone gives, to the byte: however they are repaired, wherever their
/// scene is drawn, and whatever was refused or gave way before.
@MainActor
@Suite struct FrameRendererTests {
    /// A client that fills the output, a translucent layer over all of it, and
    /// a small translucent window.
    private static func stack() -> Transaction {
        var scene = Transaction(contextId: compositorContextId)
        var base = FrameDriverTests.layer(1, x: 0, y: 0, w: 64, h: 64)
        base.initialContent = .external(ClientSurfaceID(raw: RepairPixelTests.client))
        var middle = FrameDriverTests.layer(2, x: 0, y: 0, w: 64, h: 64)
        middle.visualStyle = VisualStyle(backgroundColor: Color(0.2, 0.4, 0.6, 0.4))
        var window = FrameDriverTests.layer(3, x: 4, y: 8, w: 24, h: 28)
        window.visualStyle = VisualStyle(backgroundColor: Color(0.8, 0.2, 0.4, 0.6))
        scene.created = [base, middle, window]
        scene.inserted = (1...3).map { LayerInserted(nodeId: $0, parentId: 0, index: .max) }
        return scene
    }

    private static func arrow(_ x: Int32, _ y: Int32, side: Int32 = 12) -> OutputCursor {
        OutputCursor(
            pixels: [[UInt8]](repeating: [16, 96, 32, 128], count: Int(side * side))
                .flatMap { $0 },
            width: side, height: side, x: x, y: y, generation: 1)
    }

    // MARK: - What a frame shows

    @Test(arguments: 1...12 as ClosedRange<UInt64>)
    func gpuHeadless_aRepairedFrameShowsWhatARedrawDoes(seed: UInt64) throws {
        try compareWithRedraws(seed: seed, steps: 40, isDirect: false)
    }

    /// The display's images take the scene themselves until a copy or a
    /// conversion needs a composition, which then stays a while.
    @Test(arguments: 1...6 as ClosedRange<UInt64>)
    func gpuHeadless_aFrameDrawnIntoTheDisplaysImageShowsWhatARedrawDoes(seed: UInt64) throws {
        try compareWithRedraws(seed: seed, steps: 170, isDirect: true)
    }

    private func compareWithRedraws(seed: UInt64, steps: Int, isDirect: Bool) throws {
        let copied = 12
        let converted = 82..<88
        // They take the scene from the display's images while they show.
        let backdrops = isDirect ? 40..<70 : 8..<38
        try withNativeFrames(
            RepairPixelTests.scene(), side: RepairPixelTests.side, scale: 1.25
        ) { frames in
            try frames.edit(RepairPixelTests.show(false))
            frames.isDirect = isDirect
            frames.target.materialBlur = RepairPixelTests.blur
            let half = frames.output.width / 2
            // The images one display cycles through, and those of two copies:
            // one that takes only what changed, and a scaled one with a
            // pointer of its own.
            let images = [
                try frames.makeImage(), try frames.makeImage(), try frames.makeImage(),
            ]
            let whole = try frames.makeImage()
            let scaled = try frames.makeImage(width: half, height: half)
            let history = FinalPassHistory()
            frames.pipeline = !isDirect && seed % 2 == 0 ? FinalPassTests.sRGB8 : nil
            var random = RepairPixelTests.Random(state: seed)
            // When the system runs short of memory, apart from the edits.
            var pressure = RepairPixelTests.Random(state: seed + 100)
            var client = RepairPixelTests.ClientImage()
            try frames.commit(client.rgba)
            var sizes: [UInt64: Bounds] = [:]
            var holdsCopy = false
            var direct = 0
            var reused = 0
            var disjoint = 0
            var blended = 0
            var painted = 0
            var filters: [RepairPixelTests.Filter: Int] = [:]
            var spread = 0
            for step in 0..<steps {
                if isDirect {
                    frames.pipeline = converted.contains(step) ? FinalPassTests.sRGB8 : nil
                }
                if step == backdrops.lowerBound || step == backdrops.upperBound {
                    try frames.edit(RepairPixelTests.show(backdrops.contains(step)))
                }
                if step > 0 {
                    let absent = backdrops.contains(step) ? [] : RepairPixelTests.backdrops
                    let edit =
                        step % 3 == 0
                        ? RepairPixelTests.editCells(
                            &client, sizes: sizes, step: step, &random)
                        : RepairPixelTests.edit(step, &random, absent: absent, scalesMasks: true)
                    if step % 3 == 0 { try frames.commit(client.rgba) }
                    for update in edit.propertyUpdates {
                        if let bounds = update.bounds { sizes[update.nodeId] = bounds }
                    }
                    try frames.edit(edit)
                }
                let cursor =
                    random.next(4) == 0
                    ? nil : Self.arrow(Int32(random.next(170)) - 10, Int32(random.next(170)) - 10)
                let isCopied = !isDirect || step == copied
                let frame = frames.prepare(cursor: cursor, isCopied: isCopied)
                let copies = [
                    FrameRenderer.CopyTarget(
                        .init(
                            id: 1, source: frames.output, width: frames.output.width,
                            height: frames.output.height,
                            repair: holdsCopy && !frame.damage.full ? frame.damage.repair : nil),
                        into: whole),
                    FrameRenderer.CopyTarget(
                        .init(
                            id: 2, source: frames.output, width: half, height: half,
                            pointer: cursor.map {
                                RegionRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
                            }), into: scaled, cursor: cursor),
                    // The same again, for the CPU to read.
                    FrameRenderer.CopyTarget(
                        .init(
                            id: 3, source: frames.output, width: half, height: half,
                            pointer: cursor.map {
                                RegionRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
                            }, readsBack: true), into: nil, cursor: cursor),
                ]
                let slot = Int(random.next(3))
                let rendered = try frames.render(
                    frame, into: images[slot], history: history, copies: isCopied ? copies : [])
                #expect(rendered.copies.failed.isEmpty)
                holdsCopy = isCopied
                if frame.isDirect { direct += 1 }
                if rendered.written != nil { reused += 1 }
                if frame.damage.repair.rectangleCount > 1 { disjoint += 1 }
                if rendered.graph.storage[.pointerBlend] != nil { blended += 1 }
                let composition = rendered.scene.composition
                for case .backdrop(let backdrop) in composition.passes {
                    guard let filter = RepairPixelTests.filter(of: backdrop, in: composition)
                    else {
                        spread += 1
                        continue
                    }
                    filters[filter, default: 0] += 1
                }
                let paintsInPlace = rendered.scene.composition.passes.contains {
                    if case .draw(let pieces) = $0 {
                        pieces.contains(where: \.inPlace)
                    } else {
                        false
                    }
                }
                if paintsInPlace { painted += 1 }

                let name = "seed \(seed) step \(step), \(frame.isDirect ? "direct" : "kept")"
                let shown = try frames.converted(frames.redraw(with: cursor))
                guard try frames.compare(images[slot], shown, name) else { return }
                if isCopied {
                    let redrawn = try frames.redraw()
                    guard try frames.compare(whole, redrawn, "\(name), copied") else { return }
                    let expected = try frames.makeImage(width: half, height: half)
                    try frames.scale(redrawn, copies[1].copy, into: expected, cursor)
                    guard try frames.compare(scaled, expected, "\(name), scaled") else { return }
                    let rows = try requireValue(rendered.copies.rows[3], "no rows")
                    let isRead = try frames.pixels(of: rows) == frames.pixels(of: expected)
                    #expect(isRead, "\(name), read")
                    guard isRead else { return }
                }
                let isAccepted = random.next(10) != 0
                frames.answer(isAccepted: isAccepted)
                if !isAccepted { holdsCopy = false }
                if pressure.next(8) == 0 {
                    // Every submission has finished, so all that can be made
                    // again goes. The next repair must not show that.
                    try frames.finish()
                    frames.renderer.relieveMemory()
                }
            }
            #expect(reused > 10, "only \(reused) frames repaired an image shown before")
            #expect(disjoint > 5, "only \(disjoint) frames repaired separate areas")
            #expect(painted > 3, "only \(painted) frames drew a painting's commands")
            #expect(filters[.whole] != nil && filters[.mended] != nil, "materials were \(filters)")
            #expect(spread > 2, "only \(spread) frames drew a clear blur")
            #expect(isDirect ? direct > 20 : direct == 0, "\(direct) frames were drawn directly")
            if frames.pipeline != nil || isDirect { #expect(blended > 0) }
        }
    }

    /// A stack that lies still beneath a moving window is drawn once, and
    /// again only when its client changes, its output shows something else or
    /// its image gave way.
    @Test(arguments: [false, true])
    func gpuHeadless_aRetainedStackShowsWhatARedrawDoes(converts: Bool) throws {
        try withNativeFrames(Self.stack(), side: 64) { frames in
            var client = RepairPixelTests.ClientImage()
            try frames.commit(client.rgba)
            frames.pipeline = converts ? FinalPassTests.sRGB8 : nil
            let image = try frames.makeImage()
            let history = FinalPassHistory()
            for step in 0...10 {
                if step > 0 {
                    let x: Float = step.isMultiple(of: 2) ? 12 : 8
                    try frames.edit(Self.moving(3, to: Point2D(x: x, y: 8)))
                }
                if step == 4 {
                    client.shades[4 * 16 + 4] = 200
                    try frames.commit(client.rgba)
                }
                if step == 9 {
                    try frames.finish()
                    frames.renderer.relieveMemory()
                }
                // The stack is drawn in the second frame and read alone in the
                // fourth.
                let names = [1: "native-stack-drawn", 3: "native-stack-read"]
                let rendered = try frames.render(
                    frames.prepare(), into: image, history: history,
                    named: converts ? names[step] : nil)
                frames.answer(isAccepted: step != 6)
                let shown = try frames.converted(frames.redraw())
                guard try frames.compare(image, shown, "step \(step)") else { return }
                // The first frame has no stack to keep, and neither has the
                // one after a refusal.
                guard step != 0, step != 7 else {
                    #expect(rendered.scene.group == nil)
                    continue
                }
                let group = try requireValue(rendered.scene.group, "no stack in step \(step)")
                switch step {
                case 1, 4, 8, 9: #expect(group.write == group.read, "step \(step)")
                case 2: #expect(!group.write.isEmpty && group.write != group.read)
                default: #expect(group.write.isEmpty, "step \(step)")
                }
            }
        }
    }

    /// Glass that lies still is part of the stack, with the painting over it.
    /// It is drawn into the image once, and again only when that gave way with
    /// what was filtered.
    @Test(arguments: [false, true])
    func gpuHeadless_aStackWithGlassShowsWhatARedrawDoes(converts: Bool) throws {
        var scene = Self.stack()
        let still = RepairPixelTests.stillLayers()
        scene.created += still
        scene.inserted.insert(
            contentsOf: still.map { LayerInserted(nodeId: $0.nodeId, parentId: 0, index: .max) },
            at: 2)
        try withNativeFrames(scene, side: 64) { frames in
            try frames.commit(RepairPixelTests.ClientImage().rgba)
            frames.target.materialBlur = RepairPixelTests.blur
            frames.pipeline = converts ? FinalPassTests.sRGB8 : nil
            let image = try frames.makeImage()
            let history = FinalPassHistory()
            let shortage = 5
            for step in 0...8 {
                if step > 0 {
                    let x: Float = step.isMultiple(of: 2) ? 12 : 8
                    try frames.edit(Self.moving(3, to: Point2D(x: x, y: 8)))
                }
                if step == shortage {
                    try frames.finish()
                    frames.renderer.relieveMemory()
                }
                let rendered = try frames.render(frames.prepare(), into: image, history: history)
                frames.answer()
                let shown = try frames.converted(frames.redraw())
                guard try frames.compare(image, shown, "step \(step)") else { return }
                if step == 0 {
                    #expect(rendered.scene.group == nil)
                } else {
                    RepairPixelTests.checkStillLayers(
                        try requireValue(rendered.scene.group, "no stack in step \(step)"),
                        step: step, shortage: shortage)
                }
            }
        }
    }

    /// What moves over a material takes no step of its blur, and what moves
    /// beneath takes those of the part it shows in. Losing what was filtered
    /// costs a filter alone.
    @Test(arguments: [false, true])
    func gpuHeadless_aMaterialIsFilteredOnlyWhereItChanged(converts: Bool) throws {
        func pane(_ id: UInt64, x: Float, y: Float, w: Float, h: Float) -> LayerCreated {
            var pane = FrameDriverTests.layer(id, x: x, y: y, w: w, h: h)
            pane.backdropAttachment = BackdropAttachment(
                materialRole: .default, clearBlurSigma: nil, blendingMode: .behindWindow,
                state: .active, appearance: .auto, emphasized: false, mask: .none,
                shape: .rect((0, 0, w, h)))
            return pane
        }
        var scene = Self.stack()
        var label = FrameDriverTests.layer(5, x: 60, y: 60, w: 30, h: 10)
        label.visualStyle = VisualStyle(backgroundColor: Color(0.9, 0.9, 0.9, 0.5))
        // One lies partly behind the other, where neither can keep all it
        // shows.
        scene.created += [
            pane(6, x: 8, y: 30, w: 70, h: 64), pane(4, x: 24, y: 40, w: 112, h: 80), label,
        ]
        scene.inserted += [6, 4, 5].map { LayerInserted(nodeId: $0, parentId: 0, index: .max) }
        try withNativeFrames(scene, side: 160) { frames in
            try frames.commit(RepairPixelTests.ClientImage().rgba)
            frames.target.materialBlur = RepairPixelTests.blur
            frames.pipeline = converts ? FinalPassTests.sRGB8 : nil
            let image = try frames.makeImage()
            let history = FinalPassHistory()
            /// Show the scene. Returns how much of the half size it filtered.
            @MainActor func show(_ name: String) throws -> UInt64 {
                let rendered = try frames.render(frames.prepare(), into: image, history: history)
                frames.answer()
                let shown = try frames.converted(frames.redraw())
                #expect(try frames.compare(image, shown, name))
                return rendered.graph.passes.reduce(0) { filtered, pass in
                    pass.write.version.resource == .filtered
                        ? filtered + pass.write.region.pixelCount : filtered
                }
            }
            let whole = try show("whole")
            #expect(whole > 0)
            for step in 1...4 {
                try frames.edit(Self.moving(5, to: Point2D(x: 60 + Float(step * 5), y: 60)))
                #expect(try show("a label over it, \(step)") == 0)
            }
            for step in 1...4 {
                try frames.edit(Self.moving(3, to: Point2D(x: 4 + Float(step * 24), y: 50)))
                let filtered = try show("a window beneath it, \(step)")
                #expect(filtered > 0 && filtered < whole)
            }
            try frames.finish()
            let evictions = frames.renderer.stores.storage.evictions
            frames.renderer.relieveMemory()
            #expect(frames.renderer.stores.storage.evictions > evictions)
            try frames.edit(Self.moving(5, to: Point2D(x: 62, y: 60)))
            #expect(try show("a label over what is lost") > 0)
        }
    }

    /// How much of a pixel a rounded mask covers depends on where the pixel
    /// lies and on the mask alone, whatever is cut from what it masks.
    @Test(arguments: RoundedMaskPixelTests.Cut.allCases, RoundedMaskPixelTests.Content.allCases)
    func gpuHeadless_aCornerIsTheSameHoweverItsDrawIsCut(
        _ cut: RoundedMaskPixelTests.Cut, _ content: RoundedMaskPixelTests.Content
    ) throws {
        try withNativeFrames(RoundedMaskPixelTests.scene(cut, content), side: 64) { frames in
            frames.isDirect = true
            try frames.commit(
                [[UInt8]](repeating: [200, 120, 40, 255], count: 16 * 16).flatMap { $0 })
            let image = try frames.makeImage()
            let history = FinalPassHistory()
            _ = try frames.render(frames.prepare(), into: image, history: history)
            frames.answer()
            #expect(try frames.compare(image, frames.redraw(), "whole"))
            if cut == .repair {
                try frames.edit(Self.moving(3, to: Point2D(x: 10, y: 8)))
                let rendered = try frames.render(frames.prepare(), into: image, history: history)
                #expect(rendered.written != nil)
                #expect(try frames.compare(image, frames.redraw(), "repaired"))
            }
        }
    }

    private static func moving(_ layer: UInt64, to position: Point2D) -> Transaction {
        var update = LayerPropertyUpdate(nodeId: layer)
        update.position = position
        var change = Transaction(contextId: compositorContextId)
        change.propertyUpdates = [update]
        return change
    }

    // MARK: - Between frames

    /// A copy taken once a frame is shown is of that frame, and so is one of a
    /// client's buffer. A layer drawn by itself has nothing beneath it.
    @Test func gpuHeadless_copiesShowWhatTheyAreTakenOf() throws {
        try withNativeFrames(
            RepairPixelTests.scene(), side: RepairPixelTests.side, scale: 1.25
        ) { frames in
            try frames.commit(RepairPixelTests.ClientImage().rgba)
            func copy(_ bounds: RegionRect) -> FrameGraph.Copy {
                .init(id: 1, source: bounds, width: bounds.width, height: bounds.height)
            }
            // The same as `copy`, for the CPU to read.
            func read(_ bounds: RegionRect) -> FrameRenderer.CopyTarget {
                .init(
                    .init(
                        id: 2, source: bounds, width: bounds.width, height: bounds.height,
                        readsBack: true), into: nil)
            }
            let renderer = frames.renderer
            let copied = try frames.makeImage()
            #expect(throws: FrameRenderer.Failure.unavailable) {
                try renderer.copy(
                    [.init(copy(frames.output), into: copied)], of: .output(1),
                    as: frames.nextSerial(), inputs: frames.inputs)
            }
            _ = try frames.render(frames.prepare(), into: frames.makeImage())
            frames.answer()
            let shown = try renderer.copy(
                [.init(copy(frames.output), into: copied), read(frames.output)], of: .output(1),
                as: frames.nextSerial(), inputs: frames.inputs
            ).copies
            #expect(shown.failed.isEmpty)
            #expect(try frames.compare(copied, frames.redraw(), "shown"))
            #expect(
                try frames.pixels(of: requireValue(shown.rows[2], "no rows"))
                    == frames.pixels(of: copied))

            let alone = try frames.makeImage()
            let layers = try renderer.renderOffscreen(
                frames.draft(isWhole: true), as: frames.nextSerial(),
                copies: [.init(copy(frames.output), into: alone), read(frames.output)],
                inputs: frames.inputs
            ).copies
            #expect(layers.failed.isEmpty)
            #expect(try frames.compare(alone, frames.redraw(over: (0, 0, 0, 0)), "alone"))
            #expect(
                try frames.pixels(of: requireValue(layers.rows[2], "no rows"))
                    == frames.pixels(of: alone))

            guard case .texture(let client) = NativeFrames.client else { return }
            let buffer = try requireValue(frames.inputs.images[NativeFrames.client], "no client")
            let taken = try frames.makeImage(width: 16, height: 16)
            let bounds = RegionRect(x: 0, y: 0, width: 16, height: 16)
            let clients = try renderer.copy(
                [.init(copy(bounds), into: taken), read(bounds)], of: .client(client),
                as: frames.nextSerial(), inputs: frames.inputs
            ).copies
            #expect(clients.failed.isEmpty)
            #expect(try frames.compare(taken, buffer, "a client's"))
            #expect(
                try frames.pixels(of: requireValue(clients.rows[2], "no rows"))
                    == frames.pixels(of: buffer))

            // One of another size than its copy fails alone, and what is not
            // there gives nothing.
            let half = try frames.makeImage(width: 8, height: 8)
            let mixed = try renderer.copy(
                [.init(copy(bounds), into: half), read(bounds)], of: .client(client),
                as: frames.nextSerial(), inputs: frames.inputs
            ).copies
            #expect(mixed.failed == [1] && mixed.rows[2] != nil)
            frames.inputs.images[NativeFrames.client] = nil
            #expect(throws: FrameRenderer.Failure.unavailable) {
                try renderer.copy(
                    [read(bounds)], of: .client(client), as: frames.nextSerial(),
                    inputs: frames.inputs)
            }
        }
    }

    // MARK: - What it takes

    /// From the second time on, a frame makes, uploads and binds nothing new,
    /// though its pointer blends into an image of its own.
    @Test func gpuHeadless_aRepeatedFrameMakesNothing() throws {
        try withNativeFrames(
            RepairPixelTests.scene(), side: RepairPixelTests.side, scale: 1.25
        ) { frames in
            // A scene's first snapshot has every frame drawn whole.
            try frames.edit(Self.moving(3, to: Point2D(x: 10, y: 8)))
            try frames.commit(RepairPixelTests.ClientImage().rgba)
            frames.pipeline = FinalPassTests.sRGB8
            let image = try frames.makeImage()
            let history = FinalPassHistory()
            @MainActor
            func frame(_ x: Int32, named name: String? = nil) throws -> Composer.Work {
                let copy = FrameGraph.Copy(id: 1, source: frames.output, width: 80, height: 80)
                _ = try frames.render(
                    frames.prepare(cursor: Self.arrow(x, 40), isCopied: true), into: image,
                    history: history, copies: [.init(copy, into: copied)], named: name)
                frames.answer()
                try frames.finish()
                return frames.composer.work
            }
            let copied = try frames.makeImage(width: 80, height: 80)
            _ = try frame(20)
            let before = try frame(24)
            let after = try frame(28)
            #expect(after.allocations == before.allocations)
            #expect(after.uploads == before.uploads)
            #expect(after.pipelines == before.pipelines)
            #expect(after.descriptorWrites == before.descriptorWrites)
            // The pointer's image, the display's and the copy's.
            #expect(after.passes - before.passes == 3)
            _ = try frame(24, named: "native-pointer-copy")

            // What no frame used for a while is let go of, and made again.
            for _ in 0..<CompositionRetention.heldFrames {
                _ = try frames.render(frames.prepare(), into: image, history: history)
                frames.answer()
                try frames.finish()
            }
            #expect(frames.renderer.stores.storage.bytes(of: .pointer) == 0)
            #expect(frames.renderer.stores.storage.bytes(of: .scratch) == 0)
            _ = try frame(32)
            #expect(frames.composer.work.allocations == after.allocations + 2)
            #expect(
                try frames.compare(
                    image, frames.converted(frames.redraw(with: Self.arrow(32, 40))), "again"))
        }
    }

    /// A frame that is timed names each image its passes drew into, in order,
    /// once the device is done with it. How long it took is not judged here.
    @Test func gpuHeadless_aTimedFrameNamesWhatItsPassesDrewInto() throws {
        try withNativeFrames(Self.stack(), side: 64) { frames in
            try frames.commit(RepairPixelTests.ClientImage().rgba)
            frames.pipeline = FinalPassTests.sRGB8
            let image = try frames.makeImage()
            // One more than there is room to time.
            let copies = try (0...SubmissionTimer.passLimit).map { index in
                FrameRenderer.CopyTarget(
                    .init(id: UInt64(index + 1), source: frames.output, width: 16, height: 8),
                    into: try frames.makeImage(width: 16, height: 8))
            }
            @MainActor
            func draw(
                _ count: Int, isTimed: Bool = true
            ) throws -> (FrameAttachments, Composer.Time?) {
                let rendered = try frames.render(
                    frames.prepare(cursor: Self.arrow(20, 30), isCopied: true, isWhole: true),
                    into: image, copies: Array(copies.prefix(count)), isTimed: isTimed)
                #expect((rendered.timings.submission != nil) == isTimed)
                frames.answer()
                #expect(frames.composer.takeTime(of: frames.serial) == nil, "not known to be done")
                try frames.finish()
                let time = frames.composer.takeTime(of: frames.serial)
                #expect(frames.composer.takeTime(of: frames.serial) == nil, "taken already")
                return (rendered.attachments, time)
            }

            let (_, whole) = try draw(1)
            #expect(whole?.nanoseconds != nil)
            #expect(whole?.passes == [])

            frames.composer.timesPasses = true
            let (drawn, timed) = try draw(1)
            let passes = try requireValue(timed, "no time").passes
            #expect(passes.count == frames.counted["passes"])
            #expect(
                passes.map(\.image) == [
                    drawn.composition, drawn.pointerBlend, drawn.target, copies[0].image?.id,
                ])
            #expect(Set(passes.map(\.image)).count == 4)
            #expect(passes.map(\.width) == [64, 12, 64, 16])
            #expect(passes.map(\.height) == [64, 12, 64, 8])

            let (_, crowded) = try draw(copies.count)
            #expect(crowded?.nanoseconds != nil)
            #expect(crowded?.passes == [])
            let (_, untimed) = try draw(1, isTimed: false)
            #expect(untimed == nil)
        }
    }

    /// Where an image finds no room, nothing of the frame is submitted. A copy
    /// that lacks its pointer is left out, and costs the frame nothing.
    @Test func gpuHeadless_whatFindsNoRoomIsLeftWhole() throws {
        let side: UInt32 = 64
        let composition = UInt64(side) * UInt64(side) * 8
        // Room for a composition of extended range, its conversion and a
        // pointer, but not for what the pointer blends into.
        let limit = composition + 4096
        try withNativeFrames(
            Self.stack(), side: side, limits: .init(budget: limit, ceiling: limit)
        ) { frames in
            try frames.commit(RepairPixelTests.ClientImage().rgba)
            frames.pipeline = FinalPassTests.sRGB8
            let image = try frames.makeImage()
            let history = FinalPassHistory()
            _ = try frames.render(frames.prepare(), into: image, history: history)
            frames.answer()
            let work = frames.composer.work
            #expect(throws: FrameRenderer.Failure.unavailable) {
                try frames.render(
                    frames.prepare(cursor: Self.arrow(40, 40)), into: image, history: history)
            }
            #expect(frames.composer.work.submissions == work.submissions)
            #expect(frames.renderer.stores.storage.shortages == 1)

            // The next frame trusts nothing the refused one touched, and a
            // pointer larger than the room left takes only its copy along.
            let copied = [try frames.makeImage(), try frames.makeImage()]
            let copies = [1, 2].map { (id: UInt64) in
                let cursor = id == 2 ? Self.arrow(40, 40, side: 40) : nil
                return FrameRenderer.CopyTarget(
                    .init(
                        id: id, source: frames.output, width: Int32(side), height: Int32(side),
                        pointer: cursor.map {
                            RegionRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
                        }), into: copied[Int(id) - 1], cursor: cursor)
            }
            let frame = frames.prepare(isCopied: true)
            #expect(frame.damage.full)
            let rendered = try frames.render(
                frame, into: image, history: history, copies: copies)
            #expect(rendered.copies.failed == [2])
            let redrawn = try frames.redraw()
            #expect(try frames.compare(image, frames.converted(redrawn), "shown"))
            #expect(try frames.compare(copied[0], redrawn, "copied"))
        }
    }

    /// Nothing samples a client before its producer is done, and no image is
    /// kept of it until then.
    @Test func gpuHeadless_aFrameWaitsForTheClientsItShows() throws {
        try withNativeFrames(
            RepairPixelTests.scene(), side: RepairPixelTests.side, scale: 1.25
        ) { frames in
            try frames.edit(RepairPixelTests.show(false))
            try frames.commit(RepairPixelTests.ClientImage().rgba)
            let image = try frames.makeImage()
            // What was uploaded for it is not what the frame waits for.
            _ = try frames.render(frames.prepare(), into: image)
            frames.answer()
            try frames.finish()

            let id = UInt64(RepairPixelTests.client)
            let producer = try HeldProducer(frames.gpu)
            frames.inputs.acquires[id] = producer.isDone
            let rendered = try frames.render(frames.prepare(isWhole: true), into: image)
            #expect(rendered.clients.sampled == [id])
            #expect(rendered.clients.acquired == [id])
            #expect(rendered.scene.group == nil)
            try frames.composer.retire()
            #expect(frames.composer.completed == frames.serial - 1)
            producer.finish()
            try frames.finish()
            #expect(frames.composer.completed == frames.serial)
            frames.inputs.acquires = [:]
            #expect(try frames.compare(image, frames.redraw(), "acquired"))
        }
    }

    /// A display's image that is replaced, and the semaphore that says it is
    /// drawn, stay until the frame that uses them completes, and no longer.
    @Test func gpuHeadless_aFrameKeepsWhatItUsesUntilItCompletes() throws {
        try withNativeFrames(
            RepairPixelTests.scene(), side: RepairPixelTests.side, scale: 1.25
        ) { frames in
            try frames.edit(RepairPixelTests.show(false))
            try frames.commit(RepairPixelTests.ClientImage().rgba)
            let producer = try HeldProducer(frames.gpu)
            frames.inputs.acquires[UInt64(RepairPixelTests.client)] = producer.isDone

            weak var image: ComparisonImage?
            weak var signal: HeldProducer?
            do {
                let side = RepairPixelTests.side
                let lent = try ComparisonImage(
                    frames.gpu, extent: VkExtent2D(width: side, height: side),
                    format: VK_FORMAT_B8G8R8A8_UNORM)
                let drawn = try HeldProducer(frames.gpu)
                (image, signal) = (lent, drawn)
                let target = try frames.composer.adopt(
                    lent.image.borrowed, of: lent, width: Int32(side), height: Int32(side),
                    format: lent.format, use: .untouched, home: EncoderComparison.shared,
                    isSampled: false)
                _ = try frames.render(
                    frames.prepare(), into: target, signals: [drawn.isDone])
                #expect(target.use == EncoderComparison.shared)
            }
            try frames.composer.retire()
            #expect(image != nil && signal != nil)
            producer.finish()
            try frames.finish()
            #expect(image == nil && signal == nil)
        }
    }

    /// Once the device is lost, a frame says so, and nothing waits for it.
    @Test func gpuHeadless_aLostDeviceEndsEveryFrame() throws {
        try withNativeFrames(
            RepairPixelTests.scene(), side: RepairPixelTests.side, scale: 1.25
        ) { frames in
            try frames.edit(RepairPixelTests.show(false))
            try frames.commit(RepairPixelTests.ClientImage().rgba)
            let image = try frames.makeImage()
            _ = try frames.render(frames.prepare(), into: image)
            frames.answer()
            try frames.finish()
            frames.gpu.markLost()
            #expect(throws: FrameRenderer.Failure.device(.deviceLost)) {
                try frames.render(frames.prepare(isWhole: true), into: image)
            }
            #expect(frames.renderer.stores.compositions.history(of: 1).isIntact == false)
        }
    }
}
