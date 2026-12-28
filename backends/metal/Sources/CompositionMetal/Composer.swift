package import FrameExecution
internal import FramePlanning
package import Metal
package import QuartzCore
internal import RenderModel

/// One serial owner, on the host's rendering thread. Commands retain their
/// textures and pipeline states. Only the CPU-written records need a ring.
package final class Composer {
    package enum Target {
        case image(any MTLTexture)
        /// A newly acquired drawable has no usable prior contents.
        case drawable(any CAMetalDrawable)
    }

    private let queue: any MTLCommandQueue
    private let pipelines: CompositionPipelines
    private let noise: any MTLTexture
    private let unused: any MTLTexture

    private struct Slot {
        var records: (any MTLBuffer)?
        var command: (any MTLCommandBuffer)?
        var serial: UInt64 = 0
    }

    private var slots = [Slot](repeating: Slot(), count: 3)
    private var oldest = 0
    private var pending = 0
    package private(set) var submitted: UInt64 = 0
    package private(set) var completed: UInt64 = 0

    /// A producer with this serial can finish before the composition that
    /// reads it. No device-wide completion report may cross that boundary.
    package var firstPending: UInt64? { pending > 0 ? slots[oldest].serial : nil }

    package init(queue: any MTLCommandQueue) throws {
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

    /// Never infer success from a later command buffer. On failure the owner
    /// must invalidate the images and replace this generation.
    package func retire() throws {
        while let command = slots[oldest].command {
            switch command.status {
            case .completed:
                completed = slots[oldest].serial
                slots[oldest].command = nil
                oldest = (oldest + 1) % slots.count
                pending -= 1
            case .error: throw CompositionError.submissionFailed
            default: return
            }
        }
    }

    /// For teardown and explicit readback. Normal admission only polls.
    package func drain() throws {
        while let command = slots[oldest].command {
            command.waitUntilCompleted()
            try retire()
        }
    }

    /// Resolve ready images on this queue. A source names the same tracked
    /// texture throughout the frame, with the extent used to lower the draws.
    /// One command buffer orders the external waits, every
    /// pass, presentation and the host's completion notification. An error
    /// before commit consumes neither the serial nor the drawable.
    package func submit(
        _ draws: FrameDraws, as serial: UInt64, into target: Target,
        conversion: OutputConversion? = nil,
        waits: [(event: any MTLSharedEvent, value: UInt64)] = [],
        completion: (@Sendable (Bool) -> Void)? = nil,
        image: (FrameDraws.Source) -> (any MTLTexture)?
    ) throws {
        precondition(serial > submitted)
        try retire()
        guard pending < slots.count else { throw CompositionError.busy }
        let destination: any MTLTexture
        switch target {
        case .image(let texture): destination = texture
        case .drawable(let drawable):
            destination = drawable.texture
            guard let run = draws.runs.first(where: { $0.image == .target }),
                run.load != .keep, Self.whole(run.area, destination)
            else { throw CompositionError.incompleteDrawable }
        }
        guard let command = queue.makeCommandBuffer() else { throw CompositionError.allocation }
        for wait in waits { command.encodeWaitForEvent(wait.event, value: wait.value) }
        let index = (oldest + pending) % slots.count
        let records = try upload(draws, in: index)
        for run in draws.runs {
            guard let texture = run.image == .target ? destination : image(.image(run.image))
            else { throw CompositionError.missingImage }
            try encode(
                run, of: draws, into: texture, on: command, records: records,
                conversion: conversion, image: image)
        }
        if let completion {
            command.addCompletedHandler { completion($0.status == .completed) }
        }
        if case .drawable(let drawable) = target { command.present(drawable) }
        slots[index].command = command
        slots[index].serial = serial
        pending += 1
        submitted = serial
        command.commit()
    }

    private static func whole(_ area: RegionRect, _ texture: any MTLTexture) -> Bool {
        area.x == 0 && area.y == 0 && area.width == texture.width && area.height == texture.height
    }

    /// The two arrays consist of 16-byte vectors only. Neither can overrun
    /// the shared allocation and the slot's previous reader has retired.
    private func upload(_ draws: FrameDraws, in slot: Int) throws -> (any MTLBuffer)? {
        let split = draws.quads.count * MemoryLayout<FrameDraws.Quad>.stride
        let size = split + draws.styled.count * MemoryLayout<FrameDraws.Styled>.stride
        guard size > 0 else { return nil }
        if (slots[slot].records?.length ?? 0) < size {
            slots[slot].records = queue.device.makeBuffer(
                length: max(4096, size), options: [.storageModeShared, .cpuCacheModeWriteCombined])
        }
        guard let buffer = slots[slot].records else { throw CompositionError.allocation }
        draws.quads.withUnsafeBytes { bytes in
            if unsafe !bytes.isEmpty {
                unsafe buffer.contents().copyMemory(from: bytes.baseAddress!, byteCount: split)
            }
        }
        draws.styled.withUnsafeBytes { bytes in
            if unsafe !bytes.isEmpty {
                unsafe buffer.contents().advanced(by: split).copyMemory(
                    from: bytes.baseAddress!, byteCount: bytes.count)
            }
        }
        return buffer
    }

    private func encode(
        _ run: FrameDraws.Run, of draws: FrameDraws, into texture: any MTLTexture,
        on command: any MTLCommandBuffer, records: (any MTLBuffer)?,
        conversion: OutputConversion?, image: (FrameDraws.Source) -> (any MTLTexture)?
    ) throws {
        let area = run.area
        guard texture.device.registryID == queue.device.registryID, texture.textureType == .type2D,
            texture.storageMode != .memoryless, texture.hazardTrackingMode != .untracked,
            texture.usage.isEmpty || texture.usage.contains(.renderTarget),
            texture.pixelFormat == .bgra8Unorm || texture.pixelFormat == .rgba16Float,
            area.x >= 0, area.y >= 0, Int(area.x) + Int(area.width) <= texture.width,
            Int(area.y) + Int(area.height) <= texture.height
        else { throw CompositionError.incompatibleImage }

        let pass = MTLRenderPassDescriptor()
        let color = pass.colorAttachments[0]!
        color.texture = texture
        color.storeAction = .store
        // Metal attachment actions apply to the entire texture. Even a
        // discard must preserve everything outside a partial repair.
        let whole = Self.whole(area, texture)
        if whole {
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
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw CompositionError.allocation
        }
        defer { encoder.endEncoding() }
        var scale = SIMD2(2 / Float(texture.width), -2 / Float(texture.height))
        unsafe encoder.setVertexBytes(&scale, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        let format = texture.pixelFormat
        if !whole, var clear = run.clearQuad {
            encoder.setRenderPipelineState(
                try pipelines.state(.quad, replacing: true, into: format))
            encoder.setFragmentTexture(unused, index: 0)
            unsafe encoder.setVertexBytes(
                &clear, length: MemoryLayout<FrameDraws.Quad>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        var bound: (any MTLRenderPipelineState)?
        var sampled: (any MTLTexture)?
        var offset: Int?
        var hasTables = false
        for batch in draws.batches[run.batches] {
            let state = try pipelines.state(batch.program, replacing: batch.replaces, into: format)
            if state !== bound {
                encoder.setRenderPipelineState(state)
                bound = state
            }
            let start =
                batch.program == .styled
                ? draws.quads.count * MemoryLayout<FrameDraws.Quad>.stride : 0
            if start != offset {
                encoder.setVertexBuffer(records, offset: start, index: 0)
                offset = start
            }
            if batch.program == .convert && !hasTables {
                guard let conversion else { throw CompositionError.missingConversion }
                guard conversion.tables.first?.device === queue.device else {
                    throw CompositionError.incompatibleImage
                }
                var values = conversion.values
                unsafe encoder.setFragmentBytes(
                    &values, length: MemoryLayout<OutputConversion.Values>.stride, index: 0)
                for (index, table) in conversion.tables.enumerated() {
                    encoder.setFragmentTexture(table, index: index + 1)
                }
                encoder.setFragmentTexture(noise, index: 4)
                hasTables = true
            }
            if let source = batch.source {
                guard let input = image(source) else { throw CompositionError.missingImage }
                guard input.device.registryID == queue.device.registryID,
                    input !== texture, !input.isFramebufferOnly,
                    input.textureType == .type2D, input.hazardTrackingMode != .untracked,
                    input.pixelFormat == .bgra8Unorm || input.pixelFormat == .rgba8Unorm
                        || input.pixelFormat == .rgba16Float,
                    input.usage.isEmpty || input.usage.contains(.shaderRead)
                else { throw CompositionError.incompatibleImage }
                if input !== sampled {
                    encoder.setFragmentTexture(input, index: 0)
                    sampled = input
                }
            } else if sampled == nil {
                encoder.setFragmentTexture(unused, index: 0)
                sampled = unused
            }
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                instanceCount: batch.count, baseInstance: batch.first)
        }
    }
}
