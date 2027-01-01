#if os(Linux) || os(Android) || os(Windows)
package import FrameExecution
internal import RenderModel
package import Vulkan
package import VulkanC

/// Draws frames on a Vulkan device: takes the `FrameDraws` that say what to
/// draw, and the images to draw them with, and submits each frame's work whole.
///
/// What a frame needs is made before frames repeat, and then found: pipelines,
/// an image's view and descriptor set, and the memory for records. A frame
/// then binds, draws and submits once.
///
/// Only the thread that owns the device's queue uses it.
@safe package final class Composer {
    /// A point on a semaphore to wait for or to signal.
    package struct SemaphorePoint {
        package let semaphore: VK.Semaphore
        /// 0 for one that is no timeline.
        package let value: UInt64
        /// What waits for it, or what it follows.
        package let stages: VK.PipelineStageFlags2
        /// Keeps the semaphore. The composer keeps this until the submission
        /// completes.
        package let owner: AnyObject

        package init(
            _ semaphore: VK.Semaphore, value: UInt64 = 0, stages: VK.PipelineStageFlags2,
            of owner: AnyObject
        ) {
            self.semaphore = semaphore
            self.value = value
            self.stages = stages
            self.owner = owner
        }
    }

    /// What it has asked of the device since the start.
    package struct Work: Equatable, Sendable {
        package internal(set) var submissions = 0
        /// Render passes, and those of them that load what the image held.
        package internal(set) var passes = 0
        package internal(set) var loads = 0
        package internal(set) var draws = 0
        /// Rectangles that become one color without being drawn.
        package internal(set) var fills = 0
        package internal(set) var pipelineBinds = 0
        package internal(set) var descriptorBinds = 0
        /// Commands that wait for images, and the images they name.
        package internal(set) var barriers = 0
        package internal(set) var transitions = 0
        /// Those of them that take an image from another holder or give it back.
        package internal(set) var handovers = 0
        /// Images filled with pixels from memory.
        package internal(set) var uploads = 0
        /// Images whose pixels are copied into memory.
        package internal(set) var readbacks = 0
        /// Pieces of device memory, for images, records and rows.
        package internal(set) var allocations = 0
        package internal(set) var pipelines = 0
        package internal(set) var descriptorWrites = 0
    }

    private let device: VulkanDeviceLifetime
    private let commands: CompositionCommands
    private let images: ImageBindings
    private let tables: ImageBindings
    private var videos: [VulkanYCbCrConversion: VideoSampling] = [:]
    private let pipelines: CompositionPipelines
    /// Counts the submissions that completed.
    private let timeline: VkOwned<VK.Semaphore>
    /// One pixel, for a shader that takes an image it does not read.
    private let unused: CompositionImage
    private let noise: CompositionImage
    /// The threshold map where a conversion has it, for the grain of materials.
    private let grain: ImageBinding

    /// The longest side an image can have.
    let longestSide: Int32

    private var slots: [FrameSlot] = []
    /// The serials of the last submission, and of the last known to have
    /// completed; 0 before the first.
    package private(set) var submitted: UInt64 = 0
    package private(set) var completed: UInt64 = 0

    private var uploads: [Upload] = []
    private var counted = Work()
    private var labels: CommandLabels?
    /// Whether each pass of a timed submission is timed too.
    package var timesPasses = false
    /// The times nobody has taken, oldest first. Only so many are kept: whoever
    /// has submissions timed need not take them.
    private var times: [Time] = []
    private static let timeLimit = 256

    // A frame's scratch, kept for its storage.
    private var targets: [CompositionImage] = []
    private var batches: [ResolvedBatch] = []
    private var barriers: [VkImageMemoryBarrier2] = unsafe []
    /// What images were last used for before this frame, oldest first.
    private var journal: [(image: CompositionImage, use: ImageUse)] = []

    /// Pixels to copy into an image before the next frame draws.
    private struct Upload {
        var image: CompositionImage
        let bytes: [UInt8]
    }

    private struct ResolvedBatch {
        /// Nil for one that no shader draws.
        let pipeline: VK.Pipeline?
        let layout: VK.PipelineLayout
        /// Nil for one that reads no image.
        let image: CompositionImage?
    }

    package var work: Work {
        var work = counted
        work.pipelines = pipelines.maker.made
        work.descriptorWrites = videos.values.reduce(images.written + tables.written) {
            $0 + $1.images.written
        }
        return work
    }

    /// `cachedPipelines` is what `PipelinePreparation.cacheData` held in an
    /// earlier run.
    package init(_ device: VulkanDeviceLifetime, cachedPipelines: [UInt8] = [])
        throws(CompositionError)
    {
        self.device = device
        commands = try CompositionCommands(device.dispatch)
        longestSide = try device.longestImageSide()
        let sampler = try Sampler(device)
        let images = try ImageBindings(device, sampler: sampler, count: 1)
        let tables = try ImageBindings(device, sampler: sampler, count: 4)
        self.images = images
        self.tables = tables
        pipelines = CompositionPipelines(
            try PipelineMaker(device, images: images, tables: tables, cached: cachedPipelines))
        timeline = try device.createTimeline()
        func make(_ table: FinalPassParameters.Table) throws(CompositionError) -> Upload {
            try Self.upload(table, device, images)
        }
        let unused = try make(.unused)
        let noise = try make(.noise)
        self.unused = unused.image
        self.noise = noise.image
        let none = unused.image.view
        grain = try tables.bind([none, none, none, noise.image.view])
        uploads = [unused, noise]
        counted.allocations = 2
    }

    deinit {
        // The GPU may still read what goes away with this.
        if submitted > 0, !device.isLost { _ = try? wait(for: submitted) }
    }

    // MARK: - What frames draw with

    /// Prepare drawing into `formats`. Add the host's conversions before
    /// running the preparation on any thread.
    package func preparation(for formats: [VkFormat]) -> PipelinePreparation {
        PipelinePreparation(maker: pipelines.maker, formats: formats)
    }

    /// Name the pipelines that frames waited for since the last call: those that
    /// no preparation had made by then.
    package func takeLatePipelines() -> [String] { pipelines.takeLate() }

    /// Name the passes of every later frame in captures. Returns false where the
    /// instance was created without debug labels.
    package func labelPasses() -> Bool {
        labels = CommandLabels(device)
        return labels != nil
    }

    /// A new image, which holds nothing until a frame draws into it.
    /// `isScratch` says that nothing it holds outlasts the submission that draws
    /// it, though a later one may draw into it again.
    package func makeImage(
        width: Int32, height: Int32, format: VkFormat, isScratch: Bool = false
    ) throws(CompositionError) -> CompositionImage {
        // Only what is drawn for the CPU alone to read is copied out of.
        try makeImage(
            width: width, height: height, format: format,
            usage: isScratch
                ? [.colorAttachmentBit, .sampledBit, .transferSrcBit]
                : [.colorAttachmentBit, .sampledBit],
            ignoresAlpha: false, isScratch: isScratch)
    }

    /// Memory for `bytes` of rows.
    func makeRowMemory(_ bytes: Int) throws(CompositionError) -> MappedBuffer {
        let memory = try MappedBuffer(device, for: .rows, bytes: bytes)
        counted.allocations += 1
        return memory
    }

    /// A new image for a `FramePainter` to draw into, and frames to sample.
    func makePaintedImage(
        width: Int32, height: Int32, format: VkFormat
    ) throws(CompositionError) -> CompositionImage {
        try makeImage(
            width: width, height: height, format: format, usage: CompositionImage.paintedUsage,
            ignoresAlpha: false, isScratch: false)
    }

    /// A new image of `pixels`, whose rows follow each other. The next frame
    /// carries them to the device.
    package func makeImage(
        width: Int32, height: Int32, format: VkFormat, ignoresAlpha: Bool = false,
        pixels: [UInt8]
    ) throws(CompositionError) -> CompositionImage {
        let image = try makeImage(
            width: width, height: height, format: format, usage: [.sampledBit, .transferDstBit],
            ignoresAlpha: ignoresAlpha, isScratch: false)
        uploads.append(Upload(image: image, bytes: pixels))
        return image
    }

    private func makeImage(
        width: Int32, height: Int32, format: VkFormat, usage: VK.ImageUsageFlags,
        ignoresAlpha: Bool, isScratch: Bool
    ) throws(CompositionError) -> CompositionImage {
        guard width > 0, height > 0, width <= longestSide, height <= longestSide
        else { throw .unsupportedSize }
        let image = try CompositionImage(
            device, width: width, height: height, format: format, usage: usage,
            ignoresAlpha: ignoresAlpha, isScratch: isScratch, bindings: images)
        counted.allocations += 1
        return image
    }

    /// Draw into or sample `image`, which `owner` keeps and `use` was the last
    /// use of. Every submission that uses it leaves it for `home`, if there is
    /// one, so that whoever has it in between finds it that way. `isSampled`
    /// says whether it may be sampled, and `ignoresAlpha` whether all of it
    /// counts as opaque, whatever its format's alpha holds; nothing is drawn
    /// into it then. `conversion` makes RGB of one that holds luma and chroma,
    /// which is only sampled.
    package func adopt(
        _ image: VkBorrowed<VK.Image>, of owner: AnyObject, width: Int32, height: Int32,
        format: VkFormat, use: ImageUse, home: ImageUse? = nil, isSampled: Bool,
        ignoresAlpha: Bool = false, conversion: VulkanYCbCrConversion? = nil
    ) throws(CompositionError) -> CompositionImage {
        precondition(conversion == nil || isSampled && ignoresAlpha, "video is opaque and sampled")
        var video: VideoSampling?
        if let conversion { video = try sampling(conversion) }
        return CompositionImage(
            try CompositionImage.Backing(
                image, of: owner, on: device, width: width, height: height, format: format,
                use: use, home: home, ignoresAlpha: ignoresAlpha, isScratch: false,
                bindings: isSampled ? video?.images ?? images : nil, video: video))
    }

    private func sampling(
        _ conversion: VulkanYCbCrConversion
    ) throws(CompositionError) -> VideoSampling {
        if let made = videos[conversion] { return made }
        let made = try VideoSampling(device, conversion, tables: tables)
        videos[conversion] = made
        return made
    }

    /// What `parameters`, whose tables are `tables`, convert an output's
    /// composition with.
    package func makeConversion(
        _ parameters: FinalPassParameters, _ tables: FinalPassParameters.Tables
    ) throws(CompositionError) -> OutputConversion {
        var made: [Upload] = []
        let conversion = try OutputConversion(
            parameters, tables, noise: noise, bindings: self.tables
        ) { table throws(CompositionError) in
            guard table.size > 0 else { return unused }
            let upload = try Self.upload(table, device, images)
            made.append(upload)
            return upload.image
        }
        counted.allocations += made.count
        uploads += made
        return conversion
    }

    private static func upload(
        _ table: FinalPassParameters.Table, _ device: VulkanDeviceLifetime,
        _ bindings: ImageBindings
    ) throws(CompositionError) -> Upload {
        let image = try CompositionImage(
            device, width: Int32(table.width), height: Int32(table.height),
            format: VK_FORMAT_R16G16B16A16_SFLOAT, usage: [.sampledBit, .transferDstBit],
            bindings: bindings)
        return Upload(image: image, bytes: table.halves.withUnsafeBytes { unsafe Array($0) })
    }

    // MARK: - Completion

    /// Look at what completed, and let go of what that kept.
    package func retire() throws(CompositionError) {
        var value: UInt64 = 0
        try device.check(
            unsafe commands.vkGetSemaphoreCounterValue(
                device.handle, timeline.handle.raw, &value), .vkGetSemaphoreCounterValue)
        completed = value
        for slot in slots where slot.value <= value {
            slot.retained.removeAll()
            slot.reset()
            guard slot.isTimed else { continue }
            slot.isTimed = false
            if times.count == Self.timeLimit { times.removeFirst() }
            times.append(slot.timer.time(of: slot.value))
        }
    }

    /// How long the device drew the submission of `serial`, and forget it. Nil
    /// for one that is not known to have completed, or was not timed.
    package func takeTime(of serial: UInt64) -> Time? {
        times.firstIndex { $0.serial == serial }.map { times.remove(at: $0) }
    }

    /// Wait until the submission of `serial` completes.
    package func wait(for serial: UInt64) throws(CompositionError) {
        precondition(serial <= submitted, "nothing was submitted as \(serial)")
        let result = unsafe withUnsafePointer(to: Optional(timeline.handle.raw)) { semaphore in
            withUnsafePointer(to: serial) { value in
                var info = unsafe VkSemaphoreWaitInfo()
                unsafe info.sType = VK_STRUCTURE_TYPE_SEMAPHORE_WAIT_INFO
                unsafe info.semaphoreCount = 1
                unsafe info.pSemaphores = semaphore
                unsafe info.pValues = value
                return unsafe commands.vkWaitSemaphores(device.handle, &info, .max)
            }
        }
        try device.check(result, .vkWaitSemaphores)
        try retire()
    }

    // MARK: - Drawing

    /// Draw `draws` and submit them as `serial`, which is higher than any
    /// before it. `completed` reaches it when the GPU is done.
    ///
    /// `image` gives the image a batch samples, or a run draws into as
    /// `.image`. `conversion` is what a converting pass reads. `painted` are
    /// images that others filled on this queue, which it leaves as frames sample
    /// them, whether or not it does. The pixels of each of `readbacks`, which it
    /// draws, go into its rows. With `timing`, the device notes how long it
    /// takes, and the return value says what the CPU time went to.
    ///
    /// When this throws, the device was given nothing: every image is as it
    /// was, and no semaphore was waited for or signaled.
    @discardableResult
    package func submit(
        _ draws: FrameDraws, as serial: UInt64, conversion: OutputConversion? = nil,
        painted: [CompositionImage] = [],
        readbacks: [(image: CompositionImage, rows: ImageRows)] = [],
        waits: [SemaphorePoint] = [],
        signals: [SemaphorePoint] = [], timing: Timing? = nil,
        image: (FrameDraws.Source) -> CompositionImage?
    ) throws(CompositionError) -> ComposerSubmissionTimings? {
        precondition(serial > submitted, "submissions follow their serials")
        guard !device.isLost else { throw .deviceLost }
        defer { forget() }
        // Nobody reads the clock for a submission that is not timed.
        func now() -> ContinuousClock.Instant? { timing == nil ? nil : .now }
        let started = now()
        // Nobody can draw with an image that only its upload still keeps.
        for index in uploads.indices.reversed()
        where isKnownUniquelyReferenced(&uploads[index].image) { uploads.remove(at: index) }
        try resolve(draws, conversion, image)
        let resolved = now()
        let slot = try idleSlot()
        let retired = now()
        let placement = try place(draws, in: slot)
        let placed = now()
        let timer = timing == nil ? nil : slot.timer
        let encoded: ContinuousClock.Instant?
        let queueCallNs: UInt64?
        let before = counted
        do throws(CompositionError) {
            let recorded = slot.record(with: commands.encoding) { recording in
                if let timing {
                    timer?.begin(
                        timing, timedPasses(of: draws), takesOver: !painted.isEmpty,
                        in: recording.commandBuffer)
                }
                takeOver(painted, recording, timer)
                record(recording, draws, as: serial, conversion, slot, placement, timer)
                read(readbacks, recording)
                goHome(recording)
                timer?.end(in: recording.commandBuffer)
            }
            try device.check(recorded, .vkEndCommandBuffer)
            encoded = now()
            queueCallNs = try submit(slot, as: serial, waits, signals, isTimed: timing != nil)
        } catch {
            for (image, use) in journal.reversed() { image.use = use }
            counted = before
            throw error
        }
        submitted = serial
        slot.value = serial
        slot.isTimed = timer != nil
        slot.retained += targets
        slot.retained += painted
        slot.retained += readbacks.lazy.map(\.rows)
        slot.retained += batches.lazy.compactMap(\.image)
        slot.retained += uploads.lazy.map(\.image)
        slot.retained += waits.lazy.map(\.owner)
        slot.retained += signals.lazy.map(\.owner)
        if let conversion { slot.retained.append(conversion) }
        uploads.removeAll()
        counted.submissions += 1
        guard let started, let resolved, let retired, let placed, let encoded, let queueCallNs
        else { return nil }
        return ComposerSubmissionTimings(
            resolveNs: elapsedNanoseconds(started, resolved),
            retireNs: elapsedNanoseconds(resolved, retired),
            writeNs: elapsedNanoseconds(retired, placed),
            encodeNs: elapsedNanoseconds(placed, encoded), queueCallNs: queueCallNs)
    }

    private func forget() {
        targets.removeAll(keepingCapacity: true)
        batches.removeAll(keepingCapacity: true)
        journal.removeAll(keepingCapacity: true)
    }

    /// Find every image and pipeline first, so that recording cannot fail.
    private func resolve(
        _ draws: FrameDraws, _ conversion: OutputConversion?,
        _ image: (FrameDraws.Source) -> CompositionImage?
    ) throws(CompositionError) {
        for run in draws.runs {
            guard let target = image(.image(run.image)) else { throw .missingImage }
            precondition(!target.ignoresAlpha, "an image that only samples is drawn into")
            let area = run.area
            precondition(
                area.x >= 0 && area.y >= 0 && area.x + area.width <= target.width
                    && area.y + area.height <= target.height, "a run draws outside its image")
            targets.append(target)
            for batch in draws.batches[run.batches] {
                var source: CompositionImage?
                if let wanted = batch.source {
                    source = image(wanted)
                    guard source?.binding != nil else { throw .missingImage }
                }
                let steps = batch.program == .convert ? conversion?.steps : nil
                if batch.program == .convert, steps == nil { throw .missingImage }
                let pipeline =
                    batch.program == .fill
                    ? nil
                    : try pipelines.pipeline(
                        batch.program, replaces: batch.replaces, into: target.format,
                        steps: steps, reading: source?.video)
                batches.append(
                    ResolvedBatch(
                        pipeline: pipeline,
                        layout: source?.video?.layout.handle ?? pipelines.maker.layout.handle,
                        image: source))
            }
        }
    }

    /// One that nothing submitted still uses.
    private func idleSlot() throws(CompositionError) -> FrameSlot {
        // Frame preparation already polled this timeline. The painter
        // submits on the same queue but never signals this semaphore.
        if completed < submitted { try retire() }
        if let idle = slots.first(where: { $0.value <= completed }) { return idle }
        let slot = try FrameSlot(device)
        slots.append(slot)
        return slot
    }

    /// Where a frame's data lies in its slot's memory.
    private struct Placement {
        let quads: Int
        let glyphs: Int
        let styled: Int
        let decoded: Int
        /// One for each upload.
        let uploads: [Int]

        func records(of program: FrameDraws.Program) -> Int {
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

    private func place(
        _ draws: FrameDraws, in slot: FrameSlot
    ) throws(CompositionError) -> Placement {
        // Every record and pixel is a multiple of what comes after it needs.
        var end = 0
        func take(_ bytes: Int) -> Int {
            let start = end
            end = (start + bytes + 15) & ~15
            return start
        }
        let placement = Placement(
            quads: take(draws.quads.count * MemoryLayout<FrameDraws.Quad>.stride),
            glyphs: take(draws.glyphs.count * MemoryLayout<FrameDraws.GlyphInstance>.stride),
            styled: take(draws.styled.count * MemoryLayout<FrameDraws.Styled>.stride),
            decoded: take(draws.decoded.count * MemoryLayout<FrameDraws.Decoded>.stride),
            uploads: uploads.map { take($0.bytes.count) })
        if try slot.reserve(end) { counted.allocations += 1 }
        guard let memory = slot.memory else { return placement }
        memory.write(draws.quads, at: placement.quads)
        memory.write(draws.glyphs, at: placement.glyphs)
        memory.write(draws.styled, at: placement.styled)
        memory.write(draws.decoded, at: placement.decoded)
        for (upload, offset) in zip(uploads, placement.uploads) {
            memory.write(upload.bytes, at: offset)
        }
        return placement
    }

    private func submit(
        _ slot: FrameSlot, as serial: UInt64, _ waits: [SemaphorePoint],
        _ signals: [SemaphorePoint], isTimed: Bool
    ) throws(CompositionError) -> UInt64? {
        func info(_ point: SemaphorePoint) -> VkSemaphoreSubmitInfo {
            unsafe VkSemaphoreSubmitInfo(
                semaphore: point.semaphore, value: point.value, stageMask: point.stages,
                deviceIndex: 0)
        }
        let done = unsafe VkSemaphoreSubmitInfo(
            semaphore: timeline.handle, value: serial, stageMask: .allCommandsBit, deviceIndex: 0)
        let waits = unsafe waits.map(info)
        let signals = unsafe signals.map(info) + [done]
        let buffers = unsafe [
            VkCommandBufferSubmitInfo(commandBuffer: slot.commands.command, deviceMask: 0)
        ]
        let start = isTimed ? ContinuousClock.now : nil
        let result = unsafe commands.encoding.queueSubmit2(
            device.graphicsQueue, waitSemaphoreInfos: waits.span,
            commandBufferInfos: buffers.span, signalSemaphoreInfos: signals.span, fence: nil)
        let elapsed = start.map { elapsedNanoseconds($0, .now) }
        try device.check(result, .vkQueueSubmit2)
        return elapsed
    }

    // MARK: - Recording

    /// The passes to be timed of a submission that is: one for each run.
    private func timedPasses(of draws: FrameDraws) -> [Time.Pass] {
        guard timesPasses else { return [] }
        return zip(draws.runs, targets).map { run, target in
            Time.Pass(image: target.id, width: run.area.width, height: run.area.height)
        }
    }

    /// What a command buffer has bound, so that nothing is bound twice.
    private struct Bound {
        var pipeline: VK.Pipeline?
        /// What the sets were bound for. They have to be bound anew for another,
        /// unlike the constants, which every layout has alike.
        var layout: VK.PipelineLayout?
        var images: VK.DescriptorSet?
        var tables: VK.DescriptorSet?
        /// Where the records drawn begin.
        var records: Int?
        var constants: CompositionPipelines.Constants?
    }

    /// Have what others filled ready to be sampled. That goes with whatever else
    /// the first pass waits for, unless it is timed.
    private func takeOver(
        _ painted: [CompositionImage], _ recording: borrowing VulkanRecording,
        _ timer: SubmissionTimer?
    ) {
        for image in painted where image.use != .untouched { move(image, to: .sampled) }
        guard let timer, timer.timesTakeover else { return }
        flushBarriers(recording)
        timer.endTakeover(in: recording.commandBuffer)
    }

    private func record(
        _ recording: borrowing VulkanRecording, _ draws: FrameDraws, as serial: UInt64,
        _ conversion: OutputConversion?, _ slot: FrameSlot, _ placement: Placement,
        _ timer: SubmissionTimer?
    ) {
        upload(recording, slot, placement)
        var bound = Bound()
        var next = 0
        for (index, run) in draws.runs.enumerated() {
            let target = targets[index]
            let resolved = batches[next..<next + run.batches.count]
            next += run.batches.count
            // Whatever a run reads is ready before it begins.
            var fallback = unused
            for batch in resolved {
                guard let image = batch.image else { continue }
                move(image, to: .sampled)
                if image.video == nil { fallback = image }
            }
            if fallback === unused { move(unused, to: .sampled) }
            let converts = draws.batches[run.batches].contains { $0.program == .convert }
            if converts, let conversion {
                for table in conversion.tables { move(table, to: .sampled) }
            }
            if draws.batches[run.batches].contains(where: { $0.program == .glass }) {
                move(unused, to: .sampled)
                move(noise, to: .sampled)
            }
            // What is beside the area stays, unless it is an earlier
            // submission's scratch.
            let isWhole =
                run.area.width == target.width && run.area.height == target.height
            let isStale = target.isScratch && !journal.contains { $0.image === target }
            move(target, to: .drawn, discarding: run.load != .keep && (isWhole || isStale))
            flushBarriers(recording)
            labels?.begin(
                recording.commandBuffer,
                """
                Bitmeadow serial=\(serial) pass=\(index + 1) \(run.area.width)x\(run.area.height) \
                attachment=\(run.image.label)
                """)
            timer?.beginPass(index, in: recording.commandBuffer)
            begin(recording, run, target)
            var constants = converts ? conversion?.constants ?? .init() : .init()
            constants.scale = SIMD2(2 / Float(target.width), 2 / Float(target.height))
            for (batch, resolved) in zip(draws.batches[run.batches], resolved) {
                guard let pipeline = resolved.pipeline else {
                    fill(recording, draws.quads[batch.first..<batch.first + batch.count])
                    continue
                }
                let tables: ImageBinding? =
                    switch batch.program {
                    case .convert: conversion?.binding
                    case .glass: grain
                    default: nil
                    }
                draw(
                    recording, batch, pipeline, resolved.layout, resolved.image ?? fallback,
                    tables, constants, slot, placement, &bound)
            }
            unsafe commands.vkCmdEndRendering(recording.commandBuffer.raw)
            timer?.endPass(index, in: recording.commandBuffer)
            labels?.end(recording.commandBuffer)
            counted.passes += 1
            if run.load == .keep { counted.loads += 1 }
        }
    }

    /// Copy the pixels of each image into its rows, for the CPU to read once the
    /// submission completes.
    private func read(
        _ readbacks: [(image: CompositionImage, rows: ImageRows)],
        _ recording: borrowing VulkanRecording
    ) {
        guard !readbacks.isEmpty else { return }
        for (image, _) in readbacks { move(image, to: .copied) }
        flushBarriers(recording)
        for (image, rows) in readbacks {
            precondition(
                rows.width <= image.width && rows.height <= image.height
                    && image.format == VK_FORMAT_B8G8R8A8_UNORM, "an image without those rows")
            var region = VkBufferImageCopy()
            region.imageSubresource = VkImageSubresourceLayers(
                aspectMask: VK.ImageAspectFlags.colorBit.rawValue, mipLevel: 0, baseArrayLayer: 0,
                layerCount: 1)
            region.imageExtent = VkExtent3D(
                width: UInt32(rows.width), height: UInt32(rows.height), depth: 1)
            let regions = [region]
            unsafe recording.copyImageToBuffer(
                srcImage: image.image.handle, srcImageLayout: ImageUse.copied.layout,
                dstBuffer: rows.memory.buffer.handle, regions: regions.span)
        }
        // Completion alone does not make what was written visible to the CPU.
        let written = unsafe [
            VkMemoryBarrier2(
                srcStageMask: .copyBit, srcAccessMask: .transferWriteBit, dstStageMask: .hostBit,
                dstAccessMask: .hostReadBit)
        ]
        unsafe recording.pipelineBarrier2(memoryBarriers: written.span)
        counted.barriers += 1
        counted.readbacks += readbacks.count
    }

    /// Leave every image that has a home for whoever finds it there.
    private func goHome(_ recording: borrowing VulkanRecording) {
        // Whatever left its home is in the journal, which grows as it returns.
        for index in 0..<journal.count {
            let image = journal[index].image
            if let home = image.home, image.use != home { move(image, to: home) }
        }
        flushBarriers(recording)
    }

    private func upload(
        _ recording: borrowing VulkanRecording, _ slot: FrameSlot, _ placement: Placement
    ) {
        guard !uploads.isEmpty, let memory = slot.memory else { return }
        for upload in uploads { move(upload.image, to: .filled, discarding: true) }
        flushBarriers(recording)
        for (upload, offset) in zip(uploads, placement.uploads) {
            var region = VkBufferImageCopy()
            region.bufferOffset = UInt64(offset)
            region.imageSubresource = VkImageSubresourceLayers(
                aspectMask: VK.ImageAspectFlags.colorBit.rawValue, mipLevel: 0, baseArrayLayer: 0,
                layerCount: 1)
            region.imageExtent = VkExtent3D(
                width: UInt32(upload.image.width), height: UInt32(upload.image.height), depth: 1)
            let regions = [region]
            unsafe recording.copyBufferToImage(
                srcBuffer: memory.buffer.handle, dstImage: upload.image.image.handle,
                dstImageLayout: ImageUse.filled.layout, regions: regions.span)
        }
        counted.uploads += uploads.count
    }

    /// Begin drawing into `target`, only in the run's area.
    private func begin(
        _ recording: borrowing VulkanRecording, _ run: FrameDraws.Run, _ target: CompositionImage
    ) {
        let buffer = recording.commandBuffer
        let area = VkRect2D(
            offset: VkOffset2D(x: run.area.x, y: run.area.y),
            extent: VkExtent2D(width: UInt32(run.area.width), height: UInt32(run.area.height)))
        var attachment = unsafe VkRenderingAttachmentInfo()
        unsafe attachment.sType = VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO
        unsafe attachment.imageView = target.view.raw
        unsafe attachment.imageLayout = ImageUse.drawn.layout
        unsafe attachment.storeOp = VK_ATTACHMENT_STORE_OP_STORE
        switch run.load {
        case .keep: unsafe attachment.loadOp = VK_ATTACHMENT_LOAD_OP_LOAD
        case .discard: unsafe attachment.loadOp = VK_ATTACHMENT_LOAD_OP_DONT_CARE
        case .clear(let color):
            unsafe attachment.loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR
            unsafe attachment.clearValue.color.float32 = (color.x, color.y, color.z, color.w)
        }
        withUnsafePointer(to: attachment) { attachment in
            var info = unsafe VkRenderingInfo()
            unsafe info.sType = VK_STRUCTURE_TYPE_RENDERING_INFO
            unsafe info.renderArea = area
            unsafe info.layerCount = 1
            unsafe info.colorAttachmentCount = 1
            unsafe info.pColorAttachments = attachment
            unsafe commands.vkCmdBeginRendering(buffer.raw, &info)
        }
        var viewport = VkViewport(
            x: 0, y: 0, width: Float(target.width), height: Float(target.height), minDepth: 0,
            maxDepth: 1)
        unsafe commands.vkCmdSetViewport(buffer.raw, 0, 1, &viewport)
        var scissor = area
        unsafe commands.vkCmdSetScissor(buffer.raw, 0, 1, &scissor)
    }

    /// Clear each record's pixels to its color, which costs the device less than
    /// shading them.
    private func fill(
        _ recording: borrowing VulkanRecording, _ quads: ArraySlice<FrameDraws.Quad>
    ) {
        for quad in quads {
            var color = VkClearAttachment()
            color.aspectMask = VK.ImageAspectFlags.colorBit.rawValue
            unsafe color.clearValue.color.float32 = (
                quad.color.x, quad.color.y, quad.color.z, quad.color.w
            )
            var pixels = VkClearRect(
                rect: VkRect2D(
                    offset: VkOffset2D(x: Int32(quad.area.x), y: Int32(quad.area.y)),
                    extent: VkExtent2D(
                        width: UInt32(quad.area.z - quad.area.x),
                        height: UInt32(quad.area.w - quad.area.y))),
                baseArrayLayer: 0, layerCount: 1)
            unsafe commands.vkCmdClearAttachments(
                recording.commandBuffer.raw, 1, &color, 1, &pixels)
        }
        counted.fills += quads.count
    }

    private func draw(
        _ recording: borrowing VulkanRecording, _ batch: FrameDraws.Batch,
        _ pipeline: VK.Pipeline, _ layout: VK.PipelineLayout, _ image: CompositionImage,
        _ tables: ImageBinding?, _ constants: CompositionPipelines.Constants, _ slot: FrameSlot,
        _ placement: Placement, _ bound: inout Bound
    ) {
        guard let memory = slot.memory else { preconditionFailure("a batch without records") }
        let buffer = recording.commandBuffer
        if bound.pipeline != pipeline {
            unsafe commands.vkCmdBindPipeline(
                buffer.raw, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline.raw)
            bound.pipeline = pipeline
            counted.pipelineBinds += 1
        }
        if bound.layout != layout {
            (bound.layout, bound.images, bound.tables) = (layout, nil, nil)
        }
        if bound.constants != constants {
            withUnsafeBytes(of: constants) { bytes in
                unsafe commands.vkCmdPushConstants(
                    buffer.raw, layout.raw, CompositionPipelines.Constants.stages.rawValue, 0,
                    UInt32(MemoryLayout<CompositionPipelines.Constants>.size), bytes.baseAddress)
            }
            bound.constants = constants
        }
        if batch.program != .styled, let binding = image.binding, bound.images != binding.set {
            bind(buffer, binding.set, at: 0, of: layout)
            bound.images = binding.set
        }
        if let tables, bound.tables != tables.set {
            bind(buffer, tables.set, at: 1, of: layout)
            bound.tables = tables.set
        }
        let records = placement.records(of: batch.program)
        if bound.records != records {
            var vertices = unsafe Optional(memory.buffer.handle.raw)
            var offset = UInt64(records)
            unsafe commands.vkCmdBindVertexBuffers(buffer.raw, 0, 1, &vertices, &offset)
            bound.records = records
        }
        unsafe commands.vkCmdDraw(buffer.raw, 4, UInt32(batch.count), 0, UInt32(batch.first))
        counted.draws += 1
    }

    private func bind(
        _ buffer: VK.CommandBuffer, _ set: VK.DescriptorSet, at index: UInt32,
        of layout: VK.PipelineLayout
    ) {
        var set = unsafe Optional(set.raw)
        unsafe commands.vkCmdBindDescriptorSets(
            buffer.raw, VK_PIPELINE_BIND_POINT_GRAPHICS, layout.raw, index, 1, &set, 0, nil)
        counted.descriptorBinds += 1
    }

    // MARK: - Barriers

    /// Have `image` ready for `use`, once `flushBarriers` records it. What it
    /// holds is lost if `discarding`.
    private func move(_ image: CompositionImage, to use: ImageUse, discarding: Bool = false) {
        let last = image.use
        guard !last.allows(use) else { return }
        // Pixels that are lost need not be taken back from whoever had them.
        let changesHands = last.holder != use.holder && !discarding
        let ignored = UInt32(VK_QUEUE_FAMILY_IGNORED)
        unsafe barriers.append(
            VkImageMemoryBarrier2(
                srcStageMask: last.stages, srcAccessMask: last.written, dstStageMask: use.stages,
                dstAccessMask: use.access,
                oldLayout: discarding ? VK_IMAGE_LAYOUT_UNDEFINED : last.layout,
                newLayout: use.layout,
                srcQueueFamilyIndex: changesHands ? queueFamily(last.holder) : ignored,
                dstQueueFamilyIndex: changesHands ? queueFamily(use.holder) : ignored,
                image: image.image.handle, subresourceRange: CompositionImage.range))
        if changesHands { counted.handovers += 1 }
        journal.append((image, last))
        image.use = use
    }

    private func queueFamily(_ holder: ImageUse.Holder) -> UInt32 {
        switch holder {
        case .device: device.graphicsQueueFamily
        case .foreign: UInt32(VK_QUEUE_FAMILY_FOREIGN_EXT)
        }
    }

    private func flushBarriers(_ recording: borrowing VulkanRecording) {
        guard unsafe !barriers.isEmpty else { return }
        unsafe recording.pipelineBarrier2(imageMemoryBarriers: barriers.span)
        counted.barriers += 1
        unsafe counted.transitions += barriers.count
        unsafe barriers.removeAll(keepingCapacity: true)
    }
}

extension FrameGraph.Resource {
    /// What a capture calls it. No pass draws into the pointers' pictures.
    fileprivate var label: String {
        switch self {
        case .retained: "retained"
        case .composition: "composition"
        case .pointer, .copyPointer: "pointer"
        case .pointerBlend: "pointer_blend"
        case .target: "target"
        case .copy: "copy"
        case .filtered: "filtered"
        case .level(let level, beneath: _): "blur_level_\(level)"
        }
    }
}
#endif
