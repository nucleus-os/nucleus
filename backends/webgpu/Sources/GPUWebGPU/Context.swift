internal import GPUCore
internal import WebGPUC

/// The page's GPU device, its queue, and how far the GPU has got.
///
/// A page may not block, so nothing here waits. Completion and errors arrive
/// in callbacks from the browser's event loop, which runs this module's only
/// thread.
final class Context {
    let device: WGPUDevice
    let queue: WGPUQueue
    let limits: WGPULimits
    /// The last frame submitted, and the last the GPU finished.
    private(set) var submitted: UInt64 = 0
    private(set) var completed: UInt64 = 0
    /// The first error the browser reported for this device's own work.
    private(set) var failure: String?
    /// Error scopes the browser has not answered yet.
    private var unanswered = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// Takes a reference of its own to `device`.
    init(_ device: WGPUDevice) throws(GPUError) {
        wgpuDeviceAddRef(device)
        self.device = device
        queue = wgpuDeviceGetQueue(device)
        var limits = WGPULimits()
        guard wgpuDeviceGetLimits(device, &limits) == WGPUStatus_Success else {
            wgpuQueueRelease(queue)
            wgpuDeviceRelease(device)
            throw .deviceUnavailable("The browser reported no WebGPU limits")
        }
        self.limits = limits
    }

    deinit {
        wgpuQueueRelease(queue)
        wgpuDeviceRelease(device)
    }

    // MARK: - Errors

    // Without a scope, an error would reach the page's handler for uncaptured
    // ones, which ends the application.

    private static let filters = [
        WGPUErrorFilter_Validation, WGPUErrorFilter_OutOfMemory, WGPUErrorFilter_Internal,
    ]

    func openScope() {
        for filter in Self.filters { wgpuDevicePushErrorScope(device, filter) }
    }

    /// Close the innermost scope and record what it caught against `label`.
    func closeScope(_ label: String) {
        for _ in Self.filters {
            unanswered += 1
            var info = WGPUPopErrorScopeCallbackInfo()
            info.mode = WGPUCallbackMode_AllowSpontaneous
            info.userdata1 = Unmanaged.passRetained(Scope(self, label)).toOpaque()
            info.callback = { _, type, message, scope, _ in
                let scope = Unmanaged<Scope>.fromOpaque(scope!).takeRetainedValue()
                scope.context.answered(type, String(message), scope.label)
            }
            _ = wgpuDevicePopErrorScope(device, info)
        }
    }

    func scoped<R>(_ label: String, _ body: () -> R) -> R {
        openScope()
        defer { closeScope(label) }
        return body()
    }

    private final class Scope {
        let context: Context
        let label: String
        init(_ context: Context, _ label: String) {
            self.context = context
            self.label = label
        }
    }

    private func answered(_ type: WGPUErrorType, _ message: String, _ label: String) {
        if type != WGPUErrorType_NoError, failure == nil {
            failure = "\(label): \(message)"
            print("WebGPU \(label): \(message)")
        }
        unanswered -= 1
        guard unanswered == 0 else { return }
        let ready = waiting
        waiting = []
        for continuation in ready { continuation.resume() }
    }

    /// Return once the browser has checked everything created so far.
    func settle() async {
        guard unanswered > 0 else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    // MARK: - Frames

    private final class Submission {
        let context: Context
        let frame: UInt64
        init(_ context: Context, _ frame: UInt64) {
            self.context = context
            self.frame = frame
        }
    }

    func submit(_ commands: WGPUCommandBuffer) {
        var commands: WGPUCommandBuffer? = commands
        wgpuQueueSubmit(queue, 1, &commands)
        submitted += 1
        var info = WGPUQueueWorkDoneCallbackInfo()
        info.mode = WGPUCallbackMode_AllowSpontaneous
        info.userdata1 = Unmanaged.passRetained(Submission(self, submitted)).toOpaque()
        info.callback = { _, _, submission, _ in
            let done = Unmanaged<Submission>.fromOpaque(submission!).takeRetainedValue()
            done.context.completed = max(done.context.completed, done.frame)
        }
        _ = wgpuQueueOnSubmittedWorkDone(queue, info)
    }
}

extension String {
    init(_ view: WGPUStringView) {
        guard let data = view.data else {
            self = ""
            return
        }
        // The browser passes some strings with a terminator and no length.
        if view.length == .max {
            self = String(cString: data)
        } else {
            let bytes = UnsafeRawBufferPointer(start: data, count: view.length)
            self = String(decoding: bytes, as: UTF8.self)
        }
    }

    /// The string as WebGPU takes it, valid during `body`.
    func withStringView<R>(_ body: (WGPUStringView) -> R) -> R {
        var copy = self
        return copy.withUTF8 { bytes in
            bytes.withMemoryRebound(to: CChar.self) {
                body(WGPUStringView(data: $0.baseAddress, length: $0.count))
            }
        }
    }
}
