package import FrameExecution
internal import FramePlanning
package import Metal
internal import RenderModel

/// One serial owner, on the host's rendering thread. Each submission has a slot
/// of its own, which holds the records and textures its commands use.
package final class Composer {
    package enum Target {
        case image(any MTLTexture)
        /// The texture of a newly acquired drawable, which has no usable prior
        /// contents, and the set that keeps its layer's drawables in memory.
        /// `admit` runs last, once nothing else can fail, and declines the frame
        /// by returning nil.
        case drawable(
            any MTLTexture, residency: any MTLResidencySet, admit: () -> PresentedFrame?)
    }

    private let queue: CompositionQueue
    private let pipelines: CompositionPipelines
    private let noise: any MTLTexture
    private let unused: any MTLTexture

    /// An image that a submission draws and reads back at once, from its top left
    /// corner. No other submission sees what it holds.
    package typealias Readback = (image: any MTLTexture, rows: ImageRows)

    private struct Submission {
        let serial: UInt64
        let slot: CompositionSlot
        let outcome: CompositionOutcome
        /// Nobody else gets their memory while the GPU can write it.
        let rows: [ImageRows]
    }

    /// Oldest first. Every window of a host shares this composer, so each
    /// host bounds its own frames and none waits here for another's.
    private var pending: [Submission] = []
    /// Slots that no submission has.
    private var idle: [CompositionSlot] = []
    /// How the frame being encoded is drawn.
    private var division = DrawDivision()
    /// The textures and the row memory of the frame being encoded, each once.
    private var used: [any MTLResource] = []
    /// The drawable of the frame being encoded, which its layer's own set holds.
    private var drawable: (any MTLTexture)?
    /// Those of the last one submitted. An idle slot keeps no others.
    private var latest: [any MTLResource] = []
    package private(set) var submitted: UInt64 = 0
    package private(set) var completed: UInt64 = 0

    /// A producer with this serial can finish before the composition that
    /// reads it. No device-wide completion report may cross that boundary.
    package var firstPending: UInt64? { pending.first?.serial }

    package init(queue: CompositionQueue) throws {
        self.queue = queue
        pipelines = try CompositionPipelines(device: queue.device)
        noise = try OutputConversion.upload(.noise, on: queue.device)
        unused = try OutputConversion.upload(.unused, on: queue.device)
    }

    /// Prepare once for a display preference. Only tables the transfer
    /// actually reads need backing of their own.
    package func makeConversion(
        _ parameters: FinalPassParameters, tables: FinalPassParameters.Tables
    ) throws -> OutputConversion {
        try OutputConversion(parameters, tables: tables, unused: unused)
    }

    /// Never infer success from a later submission. On failure the owner
    /// must invalidate the images and replace this generation.
    package func retire() throws {
        while let first = pending.first, let isCompleted = first.outcome.isCompleted {
            guard isCompleted else { throw CompositionError.submissionFailed }
            completed = first.serial
            if !first.slot.holds(latest) { first.slot.empty() }
            idle.append(first.slot)
            pending.removeFirst()
        }
    }

    /// For teardown and explicit readback. Normal admission only polls.
    package func drain() throws {
        while let first = pending.first {
            first.outcome.wait()
            try retire()
        }
    }

    /// Keep no texture past the submissions that use it now.
    package func trim() {
        latest.removeAll()
        for slot in idle { slot.empty() }
    }

    /// Compose ready images, and then give the CPU the rows of `readbacks`.
    /// `image` is asked for all but the target, which copies alone do without. A
    /// source names the same texture throughout the frame, with the extent used
    /// to lower the draws. `waits` are the points at which work on other queues
    /// has finished what this reads. An error consumes neither the serial nor
    /// the drawable.
    package func submit(
        _ draws: FrameDraws, as serial: UInt64, into target: Target?,
        conversion: OutputConversion? = nil, readbacks: [Readback] = [],
        waits: [CompositionQueue.Point] = [], image: (FrameDraws.Source) -> (any MTLTexture)?
    ) throws {
        precondition(serial > submitted)
        try retire()
        guard !queue.hasFailed else { throw CompositionError.submissionFailed }
        let destination: (any MTLTexture)?
        var drawables: (any MTLResidencySet)?
        switch target {
        case nil: destination = nil
        case .image(let texture): destination = texture
        case .drawable(let texture, let residency, _):
            destination = texture
            drawables = residency
            guard let run = draws.runs.first(where: { $0.image == .target }),
                run.load != .keep, Self.whole(run.area, texture)
            else { throw CompositionError.incompleteDrawable }
        }

        let slot =
            try idle.popLast() ?? CompositionSlot(device: queue.device, pipelines: pipelines)
        var isSubmitted = false
        drawable = drawables == nil ? nil : destination
        defer {
            drawable = nil
            used.removeAll(keepingCapacity: true)
            if !isSubmitted { idle.append(slot) }
        }
        division.divide(draws)
        try slot.reserve(size(of: draws), on: queue.device)
        let quads = slot.write(draws.quads)
        // The parts follow the frame's own records, as they are numbered.
        _ = slot.write(division.parts)
        let records = Records(
            quads: quads, glyphs: slot.write(draws.glyphs), styled: slot.write(draws.styled),
            decoded: slot.write(draws.decoded),
            conversion: conversion.map { slot.write(one: $0.values) })
        // A material reads what the target holds by then.
        func texture(_ source: FrameDraws.Source) -> (any MTLTexture)? {
            source == .image(.target) ? destination : image(source)
        }
        slot.begin(using: drawables)
        do {
            defer { slot.command.endCommandBuffer() }
            var rest = draws.runs[...]
            while let run = rest.first {
                // A run without a batch only clears.
                let steps = rest.prefix { run in
                    run.batches.first.map { draws.batches[$0].program.isStep } ?? false
                }
                guard steps.isEmpty else {
                    try encode(steps, of: draws, in: slot, quads: quads, image: texture)
                    rest = rest[steps.endIndex...]
                    continue
                }
                guard let into = texture(.image(run.image)) else {
                    throw CompositionError.missingImage
                }
                use(into)
                try encode(
                    run, of: draws, into: into,
                    isScratch: readbacks.contains { $0.image === into }, in: slot,
                    records: records, conversion: conversion, image: texture)
                rest.removeFirst()
            }
            if !readbacks.isEmpty { try read(readbacks, in: slot) }
        }
        var frame: PresentedFrame?
        if case .drawable(_, _, let admit) = target {
            frame = admit()
            guard frame != nil else { throw CompositionError.refused }
        }

        slot.hold(used)
        swap(&latest, &used)
        let outcome = CompositionOutcome()
        pending.append(
            Submission(
                serial: serial, slot: slot, outcome: outcome, rows: readbacks.map(\.rows)))
        submitted = serial
        isSubmitted = true
        queue.commit(slot.command, after: waits, showing: frame) {
            [slot, completed = frame?.completed] feedback in
            withExtendedLifetime(slot) { outcome.settle(feedback, telling: completed) }
        }
    }

    /// Whether passes can draw into `texture`, whoever made it.
    package func canDraw(into texture: any MTLTexture) -> Bool {
        texture.device.registryID == queue.device.registryID && texture.textureType == .type2D
            && texture.storageMode != .memoryless
            && (texture.usage.isEmpty || texture.usage.contains(.renderTarget))
            && (texture.pixelFormat == .bgra8Unorm || texture.pixelFormat == .rgba16Float)
    }

    /// Whether a step of a blur can fill `texture`.
    private func canFill(_ texture: any MTLTexture) -> Bool {
        texture.device.registryID == queue.device.registryID && texture.textureType == .type2D
            && texture.usage.contains(.shaderWrite)
            && (texture.pixelFormat == .bgra8Unorm || texture.pixelFormat == .rgba16Float)
    }

    /// Whether a pass or a step can read `texture`.
    private func canSample(_ texture: any MTLTexture) -> Bool {
        texture.device.registryID == queue.device.registryID && !texture.isFramebufferOnly
            && texture.textureType == .type2D && Self.sampledFormats.contains(texture.pixelFormat)
            && (texture.usage.isEmpty || texture.usage.contains(.shaderRead))
    }

    /// The stages that write an image which another frame or pass reads.
    private static let drawing: MTLStages = [.fragment, .dispatch]

    /// What a pass can read: filtered colors that sampling does not decode.
    private static let sampledFormats: Set<MTLPixelFormat> = [
        .bgra8Unorm, .rgba8Unorm, .bgr10a2Unorm, .rgb10a2Unorm, .rgba16Float,
    ]

    private static func whole(_ area: RegionRect, _ texture: any MTLTexture) -> Bool {
        area.x == 0 && area.y == 0 && area.width == texture.width && area.height == texture.height
    }

    private func use(_ resource: any MTLResource) {
        guard resource !== drawable, !used.contains(where: { $0 === resource }) else { return }
        used.append(resource)
    }

    /// Copy what the passes before this drew into memory the CPU can read.
    private func read(_ readbacks: [Readback], in slot: CompositionSlot) throws {
        for (image, rows) in readbacks {
            guard image.pixelFormat == .bgra8Unorm, image.width >= rows.width,
                image.height >= rows.height, rows.buffer.device === queue.device
            else { throw CompositionError.incompatibleImage }
        }
        guard let encoder = slot.command.makeComputeCommandEncoder() else {
            throw CompositionError.allocation
        }
        defer { encoder.endEncoding() }
        encoder.barrier(
            afterQueueStages: .fragment, beforeStages: .blit, visibilityOptions: .device)
        for (image, rows) in readbacks {
            use(image)
            use(rows.buffer)
            encoder.copy(
                sourceTexture: image, sourceSlice: 0, sourceLevel: 0,
                sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                sourceSize: MTLSize(width: rows.width, height: rows.height, depth: 1),
                destinationBuffer: rows.buffer, destinationOffset: 0,
                destinationBytesPerRow: rows.rowBytes,
                destinationBytesPerImage: rows.height * rows.rowBytes)
        }
        // Later passes wait for passes alone, and can draw into these again.
        encoder.barrier(afterStages: .blit, beforeQueueStages: .fragment, visibilityOptions: [])
    }

    /// Where the GPU finds what every pass of a frame reads.
    private struct Records {
        let quads: UInt64
        let glyphs: UInt64
        let styled: UInt64
        let decoded: UInt64
        let conversion: UInt64?

        func address(of program: FrameDraws.Program) -> UInt64 {
            switch program {
            case .styled: styled
            case .glyph: glyphs
            case .decoded: decoded
            case .fill, .quad, .shrunk, .shape, .shadow, .descend, .ascend, .glass, .halve,
                .gaussian, .enlarge, .convert:
                quads
            }
        }
    }

    /// Room for the frame's records, a conversion, and a scale and a clear for
    /// each pass.
    private func size(of draws: FrameDraws) -> Int {
        let quad = MemoryLayout<FrameDraws.Quad>.stride
        return (draws.quads.count + division.parts.count) * quad
            + draws.glyphs.count * MemoryLayout<FrameDraws.GlyphInstance>.stride
            + draws.styled.count * MemoryLayout<FrameDraws.Styled>.stride
            + draws.decoded.count * MemoryLayout<FrameDraws.Decoded>.stride
            + draws.runs.count * (MemoryLayout<SIMD4<Float>>.stride + quad)
            + MemoryLayout<OutputConversion.Values>.stride
    }

    /// Work out `runs`, which are steps of blurs, one after the other. None
    /// touches a pixel beside its area, and together they take one encoder. A
    /// render pass for each would cost more than its pixels do.
    private func encode(
        _ runs: ArraySlice<FrameDraws.Run>, of draws: FrameDraws, in slot: CompositionSlot,
        quads: UInt64, image: (FrameDraws.Source) -> (any MTLTexture)?
    ) throws {
        guard let encoder = slot.command.makeComputeCommandEncoder() else {
            throw CompositionError.allocation
        }
        defer { encoder.endEncoding() }
        encoder.barrier(
            afterQueueStages: Self.drawing, beforeStages: .dispatch, visibilityOptions: .device)
        let table = slot.fragment
        encoder.setArgumentTable(table)
        var isFirst = true
        for run in runs {
            guard let filled = image(.image(run.image)) else { throw CompositionError.missingImage }
            guard canFill(filled), run.area.x >= 0, run.area.y >= 0,
                Int(run.area.x) + Int(run.area.width) <= filled.width,
                Int(run.area.y) + Int(run.area.height) <= filled.height
            else { throw CompositionError.incompatibleImage }
            for index in run.batches {
                guard let source = draws.batches[index].source, let input = image(source) else {
                    throw CompositionError.missingImage
                }
                guard input !== filled, canSample(input) else {
                    throw CompositionError.incompatibleImage
                }
                for step in division[index] {
                    if !isFirst {
                        encoder.barrier(
                            afterEncoderStages: .dispatch, beforeEncoderStages: .dispatch,
                            visibilityOptions: .device)
                    }
                    isFirst = false
                    let record = step.records.lowerBound
                    let area = draws.quads[record].area
                    encoder.setComputePipelineState(pipelines.step(step.shader))
                    bind(input, to: table, at: 0)
                    bind(filled, to: table, at: 1)
                    table.setAddress(
                        quads + UInt64(record * MemoryLayout<FrameDraws.Quad>.stride), index: 1)
                    encoder.dispatchThreads(
                        threadsPerGrid: MTLSize(
                            width: Int(area.z - area.x), height: Int(area.w - area.y), depth: 1),
                        threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
                }
            }
        }
    }

    /// Draw `run` into `texture`. Nothing reads what one that `isScratch` holds
    /// beside the area.
    private func encode(
        _ run: FrameDraws.Run, of draws: FrameDraws, into texture: any MTLTexture,
        isScratch: Bool, in slot: CompositionSlot, records: Records,
        conversion: OutputConversion?, image: (FrameDraws.Source) -> (any MTLTexture)?
    ) throws {
        let area = run.area
        guard canDraw(into: texture), area.x >= 0, area.y >= 0,
            Int(area.x) + Int(area.width) <= texture.width,
            Int(area.y) + Int(area.height) <= texture.height
        else { throw CompositionError.incompatibleImage }

        let pass = MTL4RenderPassDescriptor()
        let color = pass.colorAttachments[0]!
        color.texture = texture
        color.storeAction = .store
        // Metal attachment actions apply to the entire texture. Even a
        // discard must preserve everything outside a partial repair.
        let whole = Self.whole(area, texture)
        var extent = SIMD2(texture.width, texture.height)
        if isScratch {
            // What lies beside the area is neither loaded nor stored.
            precondition(run.load == .discard, "a pass that adds to another")
            color.loadAction = .dontCare
            extent = SIMD2(Int(area.x + area.width), Int(area.y + area.height))
            pass.renderTargetWidth = extent.x
            pass.renderTargetHeight = extent.y
        } else if whole {
            switch run.load {
            case .discard: color.loadAction = .dontCare
            case .keep: color.loadAction = .load
            case .clear(let c):
                color.loadAction = .clear
                color.clearColor = MTLClearColor(
                    red: Double(c.x), green: Double(c.y), blue: Double(c.z), alpha: Double(c.w))
            }
        } else {
            color.loadAction = .load
        }
        guard let encoder = slot.command.makeRenderCommandEncoder(descriptor: pass) else {
            throw CompositionError.allocation
        }
        defer { encoder.endEncoding() }
        // Images pass between passes and frames as attachments, samples and
        // what a step fills. Vertices read only records, so they need not wait.
        encoder.barrier(
            afterQueueStages: Self.drawing, beforeStages: .fragment, visibilityOptions: .device)
        let (vertex, fragment) = (slot.vertex, slot.fragment)
        encoder.setArgumentTable(vertex, stages: .vertex)
        encoder.setArgumentTable(fragment, stages: .fragment)
        encoder.setViewport(
            MTLViewport(
                originX: 0, originY: 0, width: Double(extent.x), height: Double(extent.y),
                znear: 0, zfar: 1))
        let scale = SIMD4(2 / Float(extent.x), -2 / Float(extent.y), 0, 0)
        vertex.setAddress(slot.write(one: scale), index: 1)
        let format = texture.pixelFormat
        if !whole, let clear = run.clearQuad {
            encoder.setRenderPipelineState(
                try pipelines.state(.fill, replacing: true, into: format))
            let address = slot.write(one: clear)
            vertex.setAddress(address, index: 0)
            fragment.setAddress(address, index: 1)
            bind(unused, to: fragment, at: 0)
            encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        var bound: (any MTLRenderPipelineState)?
        var sampled: (any MTLTexture)?
        var placed: UInt64?
        var shaded: UInt64?
        var hasTables = false
        for index in run.batches {
            let batch = draws.batches[index]
            let address = records.address(of: batch.program)
            if address != placed {
                vertex.setAddress(address, index: 0)
                placed = address
            }
            if batch.program == .convert && !hasTables {
                guard let conversion, let values = records.conversion else {
                    throw CompositionError.missingConversion
                }
                guard conversion.tables.first?.device === queue.device else {
                    throw CompositionError.incompatibleImage
                }
                fragment.setAddress(values, index: 0)
                for (index, table) in conversion.tables.enumerated() {
                    bind(table, to: fragment, at: index + 1)
                }
                bind(noise, to: fragment, at: 4)
                hasTables = true
            }
            if batch.program == .glass { bind(noise, to: fragment, at: 4) }
            if let source = batch.source {
                guard let input = image(source) else { throw CompositionError.missingImage }
                guard input !== texture, canSample(input) else {
                    throw CompositionError.incompatibleImage
                }
                if input !== sampled {
                    bind(input, to: fragment, at: 0)
                    sampled = input
                }
            } else if sampled == nil {
                bind(unused, to: fragment, at: 0)
                sampled = unused
            }
            for draw in division[index] {
                let state = try pipelines.state(
                    draw.shader, replacing: batch.replaces, into: format)
                if state !== bound {
                    encoder.setRenderPipelineState(state)
                    bound = state
                }
                let first = draw.records.lowerBound
                let read =
                    draw.shader.isAlone
                    ? address + UInt64(first * batch.program.recordStride) : address
                if read != shaded {
                    fragment.setAddress(read, index: 1)
                    shaded = read
                }
                encoder.drawPrimitives(
                    primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4,
                    instanceCount: draw.records.count, baseInstance: first)
            }
        }
    }

    private func bind(_ texture: any MTLTexture, to table: any MTL4ArgumentTable, at index: Int) {
        use(texture)
        // Its pixels are in the buffer's memory.
        if let memory = texture.buffer { use(memory) }
        table.setTexture(texture.gpuResourceID, index: index)
    }
}
