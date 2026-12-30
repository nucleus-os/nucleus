internal import Dispatch
internal import FrameExecution
internal import Metal
internal import Synchronization

/// What one submission needs until the GPU is done with it. Metal 4 commands
/// retain nothing, so the commit holds the slot. The composer's owner alone
/// touches it, and only while no submission has it.
final class CompositionSlot: @unchecked Sendable {
    let command: any MTL4CommandBuffer
    let vertex: any MTL4ArgumentTable
    /// What fragments read. The steps of a blur find theirs in it as well.
    let fragment: any MTL4ArgumentTable
    private let allocator: any MTL4CommandAllocator
    private let residency: any MTLResidencySet
    /// Held, not used: a submission can outlast its composer.
    private let pipelines: CompositionPipelines

    private var records: (any MTLBuffer)?
    private var written = 0
    private var resources: [any MTLResource] = []
    private var isStale = true

    init(device: any MTLDevice, pipelines: CompositionPipelines) throws {
        guard let command = device.makeCommandBuffer(),
            let allocator = device.makeCommandAllocator()
        else { throw CompositionError.allocation }
        let table = MTL4ArgumentTableDescriptor()
        table.maxBufferBindCount = 2
        vertex = try device.makeArgumentTable(descriptor: table)
        table.maxTextureBindCount = 5
        fragment = try device.makeArgumentTable(descriptor: table)
        residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
        self.command = command
        self.allocator = allocator
        self.pipelines = pipelines
    }

    /// Start commands that use this slot's memory, and `others`.
    func begin(using others: (any MTLResidencySet)?) {
        allocator.reset()
        command.beginCommandBuffer(allocator: allocator)
        command.useResidencySet(residency)
        if let others { command.useResidencySet(others) }
    }

    /// Make room for `size` bytes of records. The previous ones have been read.
    func reserve(_ size: Int, on device: any MTLDevice) throws {
        written = 0
        guard (records?.length ?? 0) < size else { return }
        guard
            let made = device.makeBuffer(
                length: max(4096, size), options: [.storageModeShared, .cpuCacheModeWriteCombined])
        else { throw CompositionError.allocation }
        records = made
        isStale = true
    }

    /// Copy `values` in after the previous ones, and give their GPU address.
    /// Every type written is made of 16-byte rows, or is padded to them.
    func write<Value: BitwiseCopyable>(_ values: [Value]) -> UInt64 {
        values.withUnsafeBytes { bytes in unsafe append(bytes) }
    }

    /// A single record such as the scale of each pass needs no array.
    func write<Value: BitwiseCopyable>(one value: Value) -> UInt64 {
        withUnsafeBytes(of: value) { bytes in unsafe append(bytes) }
    }

    private func append(_ bytes: UnsafeRawBufferPointer) -> UInt64 {
        guard let records else { preconditionFailure("records without room") }
        precondition(written + bytes.count <= records.length)
        defer { written += (bytes.count + 15) & ~15 }
        if unsafe !bytes.isEmpty {
            unsafe records.contents().advanced(by: written).copyMemory(
                from: bytes.baseAddress!, byteCount: bytes.count)
        }
        return records.gpuAddress + UInt64(written)
    }

    /// Keep `used` in memory for the commands about to be committed. Successive
    /// frames mostly use the same resources, and then nothing changes.
    func hold(_ used: [any MTLResource]) {
        guard isStale || !holds(used) else { return }
        resources = used
        residency.removeAllAllocations()
        if let records { residency.addAllocation(records) }
        for resource in used { residency.addAllocation(resource) }
        residency.commit()
        isStale = false
    }

    func holds(_ others: [any MTLResource]) -> Bool {
        resources.count == others.count && zip(resources, others).allSatisfy { $0 === $1 }
    }

    /// Let go of every resource, once no submission has the slot.
    func empty() {
        guard !resources.isEmpty else { return }
        hold([])
    }
}

/// What became of one submission.
final class CompositionOutcome: Sendable {
    private let state = Atomic<UInt8>(0)
    private let reported = DispatchSemaphore(value: 0)

    /// Nil while the GPU has yet to finish.
    var isCompleted: Bool? {
        switch state.load(ordering: .acquiring) {
        case 0: nil
        case 1: true
        default: false
        }
    }

    /// Settle it, then tell `listener`, then whoever waits. A listener can
    /// start the next frame, which has to find this one settled.
    func settle(_ feedback: (any MTL4CommitFeedback)?, telling listener: CompositionCompletion?) {
        state.store(feedback != nil ? 1 : 2, ordering: .releasing)
        listener?(feedback)
        reported.signal()
    }

    func wait() {
        reported.wait()
        reported.signal()
    }
}
