import WinSDK
import WinSDK.DirectX.Direct3D12
import WinSDK.DirectX._DXGI
import WindowsGraphics

/// Reaches Direct3D 12 through the generated bindings on the GPU it runs on:
/// it finds a hardware adapter, makes a device and a direct queue on it, and
/// waits for the queue to pass a fence. It exits 0 once each step succeeded.
@main
enum D3D12Fixture {
    static func main() {
        do {
            try run()
        } catch {
            print("failed: \(error)")
            exit(1)
        }
    }

    static func run() throws(WindowsError) {
        let factory: DXGI.Factory6 = try createFactory()
        let adapter: DXGI.Adapter4 = try hardwareAdapter(factory)
        let device: D3D12.Device = try createDevice(adapter)
        let queue: D3D12.CommandQueue = try device.createCommandQueue(
            desc: D3D12_COMMAND_QUEUE_DESC(
                Type: D3D12_COMMAND_LIST_TYPE_DIRECT, Priority: 0,
                Flags: D3D12_COMMAND_QUEUE_FLAG_NONE,
                NodeMask: 0))
        let fence: D3D12.Fence = try device.createFence(
            initialValue: 0, flags: D3D12_FENCE_FLAG_NONE)
        try queue.signal(fence: fence, value: 1)
        guard let event = unsafe CreateEventW(nil, false, false, nil) else {
            throw WindowsError(HRESULT(bitPattern: 0x8000_4005))
        }
        defer { unsafe _ = CloseHandle(event) }
        try unsafe fence.setEventOnCompletion(value: 1, hEvent: event)
        guard unsafe WaitForSingleObject(event, 10_000) == WAIT_OBJECT_0,
            fence.getCompletedValue() == 1
        else {
            print("the queue never passed its fence")
            exit(1)
        }
        print("queue passed its fence")
    }

    /// The first adapter by performance that is no software rasterizer.
    static func hardwareAdapter(_ factory: borrowing DXGI.Factory6) throws(WindowsError)
        -> DXGI.Adapter4
    {
        var index: UInt32 = 0
        while true {
            let adapter: DXGI.Adapter4 = try factory.enumAdapterByGpuPreference(
                adapter: index, gpuPreference: DXGI_GPU_PREFERENCE_HIGH_PERFORMANCE)
            var description = DXGI_ADAPTER_DESC3()
            try unsafe adapter.getDesc3(desc: &description)
            let software = description.Flags.rawValue & DXGI_ADAPTER_FLAG3_SOFTWARE.rawValue != 0
            print(
                "adapter \(index): vendor 0x\(String(description.VendorId, radix: 16)) software \(software)"
            )
            if !software { return adapter }
            index += 1
        }
    }

    static func createFactory<Result: ComInterface & ~Copyable>() throws(WindowsError) -> Result {
        var iid = Result.iid
        var created: UnsafeMutableRawPointer? = nil
        try check(unsafe CreateDXGIFactory2(0, &iid, &created))
        return unsafe Result(owning: created!)
    }

    static func createDevice<Result: ComInterface & ~Copyable>(
        _ adapter: borrowing DXGI.Adapter4
    ) throws(WindowsError) -> Result {
        var iid = Result.iid
        var created: UnsafeMutableRawPointer? = nil
        let unknown = unsafe adapter.raw.assumingMemoryBound(to: IUnknown.self)
        try check(unsafe D3D12CreateDevice(unknown, D3D_FEATURE_LEVEL_12_0, &iid, &created))
        return unsafe Result(owning: created!)
    }
}
