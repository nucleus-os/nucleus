#if os(Windows)
package import GPUCore
internal import WinSDK
internal import WinSDK.DirectX.Direct3D12
internal import WindowsCOM
internal import WindowsGraphics

/// When a frame's work ran, in ticks of its queue's GPU clock.
package struct D3D12FrameTicks {
    /// The GPU reached the frame, past any wait before it.
    package var start: UInt64
    /// What the frame recorded has completed.
    package var drawn: UInt64
    /// The copy to the surface has completed too, when the frame made one.
    package var end: UInt64
}

/// Three timestamps for each of a fixed number of frames.
@safe final class FrameTimer {
    private let heap: D3D12.QueryHeap
    private let results: D3D12.Resource
    private let capacity: Int
    private var frames = 0

    init(_ context: Context, frames capacity: Int) throws(GPUError) {
        self.capacity = capacity
        do {
            heap = try context.device.createQueryHeap(
                desc: D3D12_QUERY_HEAP_DESC(
                    Type: D3D12_QUERY_HEAP_TYPE_TIMESTAMP, Count: UInt32(capacity * 3), NodeMask: 0)
            )
            results = unsafe try context.device.createCommittedResource(
                heapProperties: D3D12_HEAP_PROPERTIES(D3D12_HEAP_TYPE_READBACK),
                heapFlags: D3D12_HEAP_FLAG_NONE,
                desc: .buffer(capacity * 24, flags: D3D12_RESOURCE_FLAG_NONE),
                initialResourceState: D3D12_RESOURCE_STATE_COPY_DEST, optimizedClearValue: nil)
        } catch {
            throw .allocationFailed(label: "frame timestamps", bytes: capacity * 24)
        }
    }

    /// Records timestamp `mark` of the open frame; the third ends it.
    func record(_ mark: Int, _ queue: Queue) {
        guard frames < capacity else { return }
        let first = frames * 3
        queue.record { list in
            list.endQuery(
                queryHeap: heap, type: D3D12_QUERY_TYPE_TIMESTAMP, index: UInt32(first + mark))
            guard mark == 2 else { return }
            list.resolveQueryData(
                queryHeap: heap, type: D3D12_QUERY_TYPE_TIMESTAMP, startIndex: UInt32(first),
                numQueries: 3, destinationBuffer: results,
                alignedDestinationBufferOffset: UInt64(first * 8))
        }
        if mark == 2 { frames += 1 }
    }

    /// The recorded frames' ticks, once the GPU is done with them.
    func ticks() throws(GPUError) -> [D3D12FrameTicks] {
        var mapped: UnsafeMutableRawPointer?
        var range = D3D12_RANGE(Begin: 0, End: UInt64(frames * 24))
        do {
            try unsafe results.map(subresource: 0, readRange: &range, data: &mapped)
        } catch {
            throw .deviceUnavailable("Map timestamps: \(error)")
        }
        let values = unsafe mapped!.assumingMemoryBound(to: UInt64.self)
        let ticks = (0..<frames).map { frame in
            unsafe D3D12FrameTicks(
                start: values[frame * 3], drawn: values[frame * 3 + 1], end: values[frame * 3 + 2])
        }
        var written = D3D12_RANGE(Begin: 0, End: 0)
        unsafe results.unmap(subresource: 0, writtenRange: &written)
        return ticks
    }
}

extension D3D12Device {
    /// Record when each of the next `frames` frames runs on the GPU, for
    /// ``measuredFrames()``.
    package mutating func measureFrames(_ frames: Int) throws(GPUError) {
        precondition(!queue.recording && frames > 0, "measure from between frames")
        waitIdle()
        timer = try FrameTimer(context, frames: frames)
    }

    /// The ticks of the frames measured so far, in the order they were
    /// drawn, and how many ticks a second has. Ends the measurement.
    package mutating func measuredFrames() throws(GPUError) -> (
        frames: [D3D12FrameTicks], ticksPerSecond: UInt64
    ) {
        waitIdle()
        guard let timer else { return ([], 1) }
        self.timer = nil
        if let removal { throw removal }
        var frequency: UInt64 = 0
        do {
            try unsafe queue.commands.getTimestampFrequency(frequency: &frequency)
        } catch {
            throw .deviceUnavailable("Timestamp frequency: \(error)")
        }
        return (try timer.ticks(), frequency)
    }
}
#endif
