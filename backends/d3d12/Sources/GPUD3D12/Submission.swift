#if os(Windows)
internal import GPUCore
internal import WinSDK
internal import WinSDK.DirectX.Direct3D12
internal import WindowsCOM
internal import WindowsGraphics

// A slot owns its allocator and command list until the fence passes its
// submission, and a range of the shader-visible heap its draws' texture
// tables are copied into.
@safe final class Submission {
    let allocator: D3D12.CommandAllocator
    let list: D3D12.GraphicsCommandList
    var serial: UInt64 = 0
    // Resource handles may leave the device registry while the GPU still
    // reads their storage. Keep one strong reference per distinct use.
    var uses: [AnyObject] = []
    let tables: Range<Int>
    var cursor: Int

    init(_ device: borrowing D3D12.Device, tables: Range<Int>) throws(GPUError) {
        do {
            allocator = try device.createCommandAllocator(type: D3D12_COMMAND_LIST_TYPE_DIRECT)
            list = unsafe try device.createCommandList(
                nodeMask: 0, type: D3D12_COMMAND_LIST_TYPE_DIRECT, commandAllocator: allocator,
                initialState: nil)
            // A list starts open; each frame resets it.
            try list.close()
        } catch {
            throw .deviceUnavailable("Command allocator and list: \(error)")
        }
        self.tables = tables
        cursor = tables.lowerBound
    }
}

/// A fence of another queue, held while this one waits on it.
@safe private final class ForeignFence {
    let fence: D3D12.Fence
    init(_ fence: consuming D3D12.Fence) { self.fence = fence }
}

@safe final class Queue {
    static let slotCount = 3
    static let tablesPerSlot = 1024
    let context: Context
    let commands: D3D12.CommandQueue
    let fence: D3D12.Fence
    let event: HANDLE
    let slots: [Submission]
    let tables: D3D12.DescriptorHeap
    let tableStart: (cpu: D3D12_CPU_DESCRIPTOR_HANDLE, gpu: D3D12_GPU_DESCRIPTOR_HANDLE)
    let tableStride: UInt64
    private(set) var serial: UInt64 = 0
    private(set) var recording = false
    var activePass: UInt64?
    var colorAttachment: Target?
    var depthAttachment: Target?
    var storeDepth = false
    var pipeline: Pipeline?
    /// Why the device was removed, once it was. A removed device runs no
    /// more work: its fence reads its largest value, so no wait blocks, and
    /// every resource it held is released at once.
    private(set) var removal: HRESULT?
    var winding = Winding.counterClockwise
    /// Fences of other queues this one waits on, kept until the next frame
    /// takes them.
    private var waits: [AnyObject] = []

    init(_ context: Context) throws(GPUError) {
        self.context = context
        do {
            commands = try context.device.createCommandQueue(
                desc: D3D12_COMMAND_QUEUE_DESC(
                    Type: D3D12_COMMAND_LIST_TYPE_DIRECT, Priority: 0,
                    Flags: D3D12_COMMAND_QUEUE_FLAG_NONE,
                    NodeMask: 0))
            fence = try context.device.createFence(initialValue: 0, flags: D3D12_FENCE_FLAG_SHARED)
            tables = try context.device.createDescriptorHeap(
                descriptorHeapDesc: D3D12_DESCRIPTOR_HEAP_DESC(
                    Type: D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV,
                    NumDescriptors: UInt32(Self.slotCount * Self.tablesPerSlot),
                    Flags: D3D12_DESCRIPTOR_HEAP_FLAG_SHADER_VISIBLE, NodeMask: 0))
        } catch {
            throw .deviceUnavailable("Queue, fence and descriptor tables: \(error)")
        }
        guard let event = unsafe CreateEventW(nil, false, false, nil) else {
            throw .deviceUnavailable("Fence event")
        }
        unsafe self.event = event
        tableStart = (
            tables.getCPUDescriptorHandleForHeapStart(), tables.getGPUDescriptorHandleForHeapStart()
        )
        tableStride = UInt64(
            context.device.getDescriptorHandleIncrementSize(
                descriptorHeapType: D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV))
        var slots: [Submission] = []
        for index in 0..<Self.slotCount {
            let start = index * Self.tablesPerSlot
            slots.append(try Submission(context.device, tables: start..<start + Self.tablesPerSlot))
        }
        self.slots = slots
    }

    deinit {
        waitForSubmittedWork()
        unsafe _ = CloseHandle(event)
    }

    func use(_ resource: some SubmissionResource) {
        precondition(
            recording && resource.context === context,
            "Resource belongs to a different device or frame")
        guard resource.lastUse != serial else { return }
        current.uses.append(resource)
        resource.lastUse = serial
    }

    func releaseUses(through completed: UInt64) {
        for slot in slots where slot.serial != 0 && slot.serial <= completed {
            slot.uses.removeAll(keepingCapacity: true)
        }
    }

    var current: Submission { slots[Int((serial - 1) % UInt64(slots.count))] }

    /// Records into the current frame's list. A removed device records
    /// nothing: its lists may have failed to reset, and none of them runs.
    func record(_ body: (borrowing D3D12.GraphicsCommandList) -> Void) {
        guard removal == nil else { return }
        body(current.list)
    }
    var completed: UInt64 { fence.getCompletedValue() }

    /// Whether the slot the next frame takes has left the GPU.
    var hasFreeSlot: Bool {
        precondition(!recording)
        return slots[Int(serial % UInt64(slots.count))].serial <= completed
    }

    /// A recording has no signal yet. Only accepted submissions participate
    /// in an explicit drain or a slot reuse wait.
    func waitForSubmittedWork() {
        wait(through: recording ? serial - 1 : serial)
    }

    private func wait(through submitted: UInt64) {
        guard submitted != 0, removal == nil, submitted > completed else { return }
        do {
            try unsafe fence.setEventOnCompletion(value: submitted, hEvent: event)
        } catch {
            failed("SetEventOnCompletion", error)
            return
        }
        precondition(unsafe WaitForSingleObject(event, INFINITE) == WAIT_OBJECT_0)
        // A removed device's fence signals every value.
        if completed == .max { noteRemoval() }
    }

    /// Records why the device was removed, when it was.
    @discardableResult
    func noteRemoval() -> Bool {
        if removal != nil { return true }
        do {
            try context.device.getDeviceRemovedReason()
            return false
        } catch {
            removal = error.result
            return true
        }
    }

    /// A call failed: the device was removed, or the backend broke its own
    /// contract.
    private func failed(_ call: StaticString, _ error: WindowsError) {
        guard noteRemoval() else { preconditionFailure("\(call) failed: \(error)") }
    }

    func begin() {
        precondition(!recording)
        serial += 1
        let slot = current
        wait(through: slot.serial)
        slot.uses.removeAll(keepingCapacity: true)
        slot.serial = 0
        slot.cursor = slot.tables.lowerBound
        do {
            try slot.allocator.reset()
            unsafe try slot.list.reset(allocator: slot.allocator, initialState: nil)
        } catch {
            // A removed device records nothing; the frame's calls fall on
            // a list that runs nowhere.
            failed("Command list reset", error)
        }
        var heap: UnsafeMutablePointer<ID3D12DescriptorHeap>? = unsafe tables.pointer
        record { list in
            unsafe list.setDescriptorHeaps(numDescriptorHeaps: 1, descriptorHeaps: &heap)
        }
        slot.uses.append(contentsOf: waits)
        waits.removeAll(keepingCapacity: true)
        recording = true
        pipeline = nil
        winding = .counterClockwise
    }

    /// Holds every later submission until `fence` reaches `value`.
    func wait(for fence: consuming D3D12.Fence, value: UInt64) {
        precondition(!recording, "wait between frames")
        guard removal == nil else { return }
        let fence = ForeignFence(fence)
        do {
            try commands.wait(fence: fence.fence, value: value)
        } catch {
            failed("Queue wait", error)
        }
        waits.append(fence)
    }

    /// Runs the recorded frame. `presenting` runs before the frame's fence
    /// signals, so the fence covers the work it queues: DXGI's `Present`
    /// queues the presentation's own work on this queue.
    func submit(presenting: () -> Void = {}) {
        precondition(recording && activePass == nil)
        let slot = current
        guard removal == nil else {
            recording = false
            slot.serial = serial
            presenting()
            return
        }
        do {
            try slot.list.close()
            var list: UnsafeMutablePointer<ID3D12CommandList>? = unsafe slot.list.raw
                .assumingMemoryBound(to: ID3D12CommandList.self)
            unsafe commands.executeCommandLists(numCommandLists: 1, commandLists: &list)
        } catch {
            failed("Submission", error)
        }
        // A texture that allows simultaneous access returns to the common
        // state after each submission.
        for case let target as Target in slot.uses where target.shared {
            target.state = D3D12_RESOURCE_STATE_COMMON
        }
        presenting()
        do {
            try commands.signal(fence: fence, value: serial)
        } catch {
            failed("Fence signal", error)
        }
        if completed == .max { noteRemoval() }
        recording = false
        slot.serial = serial
    }

    /// Copies `count` shader views into the current slot's range of the
    /// shader-visible heap and returns where the table starts.
    func table(_ views: [D3D12_CPU_DESCRIPTOR_HANDLE]) -> D3D12_GPU_DESCRIPTOR_HANDLE {
        let slot = current
        precondition(
            slot.cursor + views.count <= slot.tables.upperBound, "Descriptor tables exhausted")
        let first = UInt64(slot.cursor)
        for (offset, view) in views.enumerated() {
            let destination = D3D12_CPU_DESCRIPTOR_HANDLE(
                ptr: tableStart.cpu.ptr + (first + UInt64(offset)) * tableStride)
            context.device.copyDescriptorsSimple(
                numDescriptors: 1, destDescriptorRangeStart: destination,
                srcDescriptorRangeStart: view,
                descriptorHeapsType: D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV)
        }
        slot.cursor += views.count
        return D3D12_GPU_DESCRIPTOR_HANDLE(ptr: tableStart.gpu.ptr + first * tableStride)
    }

    /// Moves `target` to `state`, recording the barrier when it changes.
    func transition(_ target: Target, to state: D3D12_RESOURCE_STATES) {
        guard target.state != state else { return }
        var barrier = unsafe D3D12_RESOURCE_BARRIER()
        unsafe barrier.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION
        unsafe barrier.Transition = D3D12_RESOURCE_TRANSITION_BARRIER(
            pResource: target.resource.pointer,
            Subresource: D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES,
            StateBefore: target.state, StateAfter: state)
        record { list in unsafe list.resourceBarrier(numBarriers: 1, barriers: &barrier) }
        target.state = state
    }
}
#endif
