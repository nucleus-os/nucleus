package import FrameExecution
internal import FramePlanning
internal import RenderModel
internal import WebGPUC

package enum CompositionError: Error {
    /// Something a draw samples, or a pass draws into, is not there.
    case missingImage
    /// A pass lies beside its image, or would sample the image it draws into.
    case incompatibleImage
    /// Nothing that a page lends or shows needs it.
    case unsupported(FrameDraws.Program)
}

/// Draws the passes of `FrameDraws` on the page's own device and queue.
///
/// A page may not block, so nothing here waits, and the browser takes work in
/// the order it is given. Images need no fences, and one buffer serves each
/// frame after the other: what is written to it between two submissions shows
/// from the second on. The browser reports what a device refuses later, as an
/// error of the page's.
package final class Composer {
    private let device: WGPUDevice
    private let queue: WGPUQueue
    private let pipelines: CompositionPipelines
    /// Filters between pixels, and holds the last ones at the edges.
    private let sampler: WGPUSampler
    private let noise: WebGPUImage
    private let noiseGroup: WGPUBindGroup
    /// Bound where a pass samples nothing.
    private let unused: WebGPUImage
    private var records: Buffer
    private var passes: Buffer
    private var passGroup: WGPUBindGroup?
    /// The last submission made, and the last that the device finished.
    package private(set) var submitted: UInt64 = 0
    package private(set) var completed: UInt64 = 0

    /// How far apart the values of two passes lie.
    private static let passStride = 256

    private struct Buffer {
        let usage: WGPUBufferUsage
        var handle: WGPUBuffer?
        var bytes = 0

        init(_ usage: WGPUBufferUsage) { self.usage = usage }

        /// Have room for `needed` bytes. Returns whether another buffer has it.
        mutating func reserve(_ needed: Int, on device: WGPUDevice) -> Bool {
            guard needed > bytes else { return false }
            release()
            bytes = 16_384
            while bytes < needed { bytes *= 2 }
            var info = WGPUBufferDescriptor()
            info.usage = usage | WGPUBufferUsage_CopyDst
            info.size = UInt64(bytes)
            handle = wgpuDeviceCreateBuffer(device, &info)
            return true
        }

        /// The device keeps the memory until what was submitted has finished.
        mutating func release() {
            guard let old = handle else { return }
            wgpuBufferDestroy(old)
            wgpuBufferRelease(old)
            handle = nil
            bytes = 0
        }
    }

    /// Takes a reference of its own to `device`, a `WGPUDevice`.
    package init(device: OpaquePointer) {
        wgpuDeviceAddRef(device)
        self.device = device
        queue = wgpuDeviceGetQueue(device)
        pipelines = CompositionPipelines(device: device)
        var info = WGPUSamplerDescriptor()
        info.addressModeU = WGPUAddressMode_ClampToEdge
        info.addressModeV = WGPUAddressMode_ClampToEdge
        info.addressModeW = WGPUAddressMode_ClampToEdge
        info.magFilter = WGPUFilterMode_Linear
        info.minFilter = WGPUFilterMode_Linear
        info.mipmapFilter = WGPUMipmapFilterMode_Nearest
        info.lodMaxClamp = 32
        info.maxAnisotropy = 1
        sampler = wgpuDeviceCreateSampler(device, &info)
        noise = WebGPUImage(.noise, on: device, queue)
        unused = WebGPUImage(.unused, on: device, queue)
        var entry = WGPUBindGroupEntry()
        entry.textureView = noise.view
        noiseGroup = Self.group([entry], as: pipelines.noise, on: device)
        records = Buffer(WGPUBufferUsage_Vertex)
        passes = Buffer(WGPUBufferUsage_Uniform)
        pipelines.warm(for: WGPUTextureFormat_RGBA8Unorm)
    }

    deinit {
        records.release()
        passes.release()
        if let passGroup { wgpuBindGroupRelease(passGroup) }
        wgpuBindGroupRelease(noiseGroup)
        wgpuSamplerRelease(sampler)
        wgpuQueueRelease(queue)
        wgpuDeviceRelease(device)
    }

    private static func group(
        _ entries: [WGPUBindGroupEntry], as layout: WGPUBindGroupLayout, on device: WGPUDevice
    ) -> WGPUBindGroup {
        entries.withUnsafeBufferPointer { entries in
            var info = WGPUBindGroupDescriptor()
            info.layout = layout
            info.entryCount = entries.count
            info.entries = entries.baseAddress
            return wgpuDeviceCreateBindGroup(device, &info)
        }
    }

    // MARK: - Submitting

    /// Submit the passes of `draws`, which show a frame in `target`. `image` is
    /// asked for everything else they draw into or sample, and names one image
    /// for a source throughout. An error consumes neither the serial nor any
    /// image.
    package func submit(
        _ draws: FrameDraws, as serial: UInt64, into target: WebGPUImage,
        image: (FrameDraws.Source) -> WebGPUImage?
    ) throws(CompositionError) {
        precondition(serial > submitted)
        // A clear covers all of an image. Less than that is a quad of its own,
        // and those follow the frame's quads.
        let clears = draws.runs.compactMap(\.clearQuad)
        let quadBytes = MemoryLayout<FrameDraws.Quad>.stride
        let clearsFrom = draws.quads.count
        let styledFrom = (clearsFrom + clears.count) * quadBytes
        let recordBytes =
            styledFrom + draws.styled.count * MemoryLayout<FrameDraws.Styled>.stride
        _ = records.reserve(recordBytes, on: device)
        if passes.reserve(draws.runs.count * Self.passStride, on: device) {
            if let passGroup { wgpuBindGroupRelease(passGroup) }
            var entry = WGPUBindGroupEntry()
            entry.buffer = passes.handle
            entry.size = UInt64(CompositionPipelines.passBytes)
            passGroup = Self.group([entry], as: pipelines.pass, on: device)
        }
        let values = Self.passStride / MemoryLayout<SIMD4<Float>>.stride
        var scales = [SIMD4<Float>](repeating: .zero, count: draws.runs.count * values)

        let encoder: WGPUCommandEncoder = wgpuDeviceCreateCommandEncoder(device, nil)
        defer { wgpuCommandEncoderRelease(encoder) }
        var clear = clearsFrom
        for (index, run) in draws.runs.enumerated() {
            guard let into = run.image == .target ? target : image(.image(run.image)) else {
                throw .missingImage
            }
            scales[index * values] = SIMD4(2 / Float(into.width), -2 / Float(into.height), 0, 0)
            try encode(
                run, of: draws, into: into, clearing: clear, styledFrom: styledFrom,
                passAt: UInt32(index * Self.passStride), with: encoder
            ) { $0 == .image(.target) ? target : image($0) }
            if run.clearQuad != nil { clear += 1 }
        }

        write(draws.quads, to: records, at: 0)
        write(clears, to: records, at: clearsFrom * quadBytes)
        write(draws.styled, to: records, at: styledFrom)
        write(scales, to: passes, at: 0)
        var commands: WGPUCommandBuffer? = wgpuCommandEncoderFinish(encoder, nil)
        wgpuQueueSubmit(queue, 1, &commands)
        wgpuCommandBufferRelease(commands)
        submitted = serial
        var info = WGPUQueueWorkDoneCallbackInfo()
        info.mode = WGPUCallbackMode_AllowSpontaneous
        info.userdata1 = Unmanaged.passRetained(Submission(self, serial)).toOpaque()
        info.callback = { _, _, submission, _ in
            let done = Unmanaged<Submission>.fromOpaque(submission!).takeRetainedValue()
            done.owner.completed = max(done.owner.completed, done.serial)
        }
        _ = wgpuQueueOnSubmittedWorkDone(queue, info)
    }

    private final class Submission {
        let owner: Composer
        let serial: UInt64
        init(_ owner: Composer, _ serial: UInt64) {
            self.owner = owner
            self.serial = serial
        }
    }

    private func write<Record: BitwiseCopyable>(
        _ values: [Record], to buffer: Buffer, at offset: Int
    ) {
        guard !values.isEmpty else { return }
        values.withUnsafeBytes {
            wgpuQueueWriteBuffer(queue, buffer.handle, UInt64(offset), $0.baseAddress, $0.count)
        }
    }

    // MARK: - Passes

    /// `clearing` is the record that clears the area of a run that needs one.
    private func encode(
        _ run: FrameDraws.Run, of draws: FrameDraws, into target: WebGPUImage, clearing: Int,
        styledFrom: Int, passAt offset: UInt32, with encoder: WGPUCommandEncoder,
        image: (FrameDraws.Source) -> WebGPUImage?
    ) throws(CompositionError) {
        let area = run.area
        guard area.x >= 0, area.y >= 0, Int(area.x) + Int(area.width) <= target.width,
            Int(area.y) + Int(area.height) <= target.height
        else { throw .incompatibleImage }
        let isWhole = Int(area.width) == target.width && Int(area.height) == target.height
        var isScratch = false
        if case .level = run.image { isScratch = true }
        var color = WGPURenderPassColorAttachment()
        color.view = target.view
        color.depthSlice = .max
        color.storeOp = WGPUStoreOp_Store
        color.loadOp = WGPULoadOp_Load
        if isWhole, case .clear(let c) = run.load {
            color.loadOp = WGPULoadOp_Clear
            color.clearValue = WGPUColor(
                r: Double(c.x), g: Double(c.y), b: Double(c.z), a: Double(c.w))
        } else if run.load == .discard, isWhole || isScratch {
            // Nothing reads what was there, and a clear costs less than a load.
            color.loadOp = WGPULoadOp_Clear
        }
        let pass: WGPURenderPassEncoder = withUnsafePointer(to: &color) { color in
            var info = WGPURenderPassDescriptor()
            info.colorAttachmentCount = 1
            info.colorAttachments = color
            return wgpuCommandEncoderBeginRenderPass(encoder, &info)
        }
        defer {
            wgpuRenderPassEncoderEnd(pass)
            wgpuRenderPassEncoderRelease(pass)
        }
        wgpuRenderPassEncoderSetBindGroup(pass, 1, noiseGroup, 0, nil)
        var offset = offset
        wgpuRenderPassEncoderSetBindGroup(pass, 2, passGroup, 1, &offset)

        var placed: Int?
        var bound: WGPURenderPipeline?
        var sampled: WebGPUImage?
        func draw(
            _ program: FrameDraws.Program, replacing: Bool, sampling input: WebGPUImage?,
            _ first: Int, _ count: Int
        ) throws(CompositionError) {
            guard let state = pipelines.state(program, replacing: replacing, into: target.format)
            else { throw .unsupported(program) }
            if state != bound {
                wgpuRenderPassEncoderSetPipeline(pass, state)
                bound = state
            }
            // Pipelines that sample nothing still take an image.
            if sampled == nil || input != nil && input !== sampled {
                let next = input ?? unused
                wgpuRenderPassEncoderSetBindGroup(pass, 0, group(of: next), 0, nil)
                sampled = next
            }
            let start = program == .styled ? styledFrom : 0
            if start != placed {
                wgpuRenderPassEncoderSetVertexBuffer(
                    pass, 0, records.handle, UInt64(start), UInt64(records.bytes - start))
                placed = start
            }
            wgpuRenderPassEncoderDraw(pass, 4, UInt32(count), 0, UInt32(first))
        }

        if !isWhole, run.clearQuad != nil {
            try draw(.fill, replacing: true, sampling: nil, clearing, 1)
        }
        for index in run.batches {
            let batch = draws.batches[index]
            var input: WebGPUImage?
            if let source = batch.source {
                guard let found = image(source) else { throw .missingImage }
                guard found !== target else { throw .incompatibleImage }
                input = found
            }
            try draw(
                batch.program, replacing: batch.replaces, sampling: input, batch.first,
                batch.count)
        }
    }

    private func group(of image: WebGPUImage) -> WGPUBindGroup {
        image.sampled { view in
            var texture = WGPUBindGroupEntry()
            texture.binding = 0
            texture.textureView = view
            var filter = WGPUBindGroupEntry()
            filter.binding = 1
            filter.sampler = sampler
            return Self.group([texture, filter], as: pipelines.image, on: device)
        }
    }
}
