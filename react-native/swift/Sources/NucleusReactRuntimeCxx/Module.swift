import CxxStdlib
import Foundation
import NucleusFoundation
import NucleusReactRuntimeCxxBridge
import NucleusTextBackend
import NucleusTextRenderingBridge
import Synchronization
package import NucleusUI

package struct RuntimeMountReport: Sendable, Equatable {
    package var commitCount: UInt32
    package var mutationCount: UInt32
}

package struct RuntimeHostOperationError: Error, Sendable, Equatable, CustomStringConvertible {
    package let message: String
    package var description: String { message }
}

private func requireSuccess(_ result: nucleus.react.RuntimeHostResult) throws {
    guard result.succeeded else {
        throw RuntimeHostOperationError(message: runtimeHostErrorMessage(result))
    }
}

package func runtimeHostErrorMessage(
    _ result: nucleus.react.RuntimeHostResult
) -> String {
    String(
        decoding: Array(result.errorStorage).prefix { $0 != 0 }
            .map(UInt8.init(bitPattern:)),
        as: UTF8.self)
}

// The functions below are called by the runtime on its JavaScript thread. A
// closure written inside the main-actor-isolated `RuntimeHost` would inherit
// that isolation, and Swift traps when a thread other than the main actor's
// enters it, so each is built here, outside any actor.

/// Fabric commits on the JavaScript thread, so the observer's closures must
/// not inherit the main actor; the consumer serializes them itself.
private nonisolated func makeMountingObserver(
    _ consumer: MountConsumer
) -> nucleus.react.SharedMountingObserver {
    unsafe nucleus.react.makeMountingObserver(
        .init { mutation in
            consumer.didMount(mutation)
        },
        .init { surfaceID in
            consumer.didFinishTransaction(surfaceID: surfaceID)
        },
        .init { surfaceID, tag, name, argumentsJSON in
            consumer.didDispatchCommand(
                surfaceID: surfaceID,
                tag: tag,
                name: String(name),
                argumentsJSON: String(argumentsJSON))
        }
    )
}

private nonisolated func makeTextMeasureFunction(
    _ measurer: ReactTextMeasurer
) -> nucleus.react.TextMeasureFunction {
    unsafe .init { request in measurer.measure(request) }
}

private nonisolated func makeCommandHandler(
    _ handler: @escaping @MainActor @Sendable (String, String) -> Void
) -> nucleus.react.ReactRuntimeHostFacade.HostCommand {
    unsafe .init { command, argsJson in
        // Both parameters borrow locals the TurboModule call destroys on
        // return, so copy them before the task rather than capturing the
        // references.
        let commandValue = String(command)
        let argsJsonValue = String(argsJson)
        Task { @MainActor in
            handler(commandValue, argsJsonValue)
        }
    }
}

private nonisolated func makeMainWake(
    _ handler: @escaping @Sendable () -> Void
) -> nucleus.react.ReactRuntimeHostFacade.MainWake {
    unsafe .init { handler() }
}

/// The outcome of a call queued on a runtime's JavaScript thread. The call is
/// queued when the `RuntimeHost` method returns, so calls run in the order
/// they were made; awaiting `value` waits for the JavaScript thread to run
/// this one. A failure no one has awaited by then is logged.
package final class RuntimeCall: Sendable {
    private enum State {
        case pending([CheckedContinuation<String, any Error>], observed: Bool)
        case finished(Result<String, RuntimeHostOperationError>)
    }

    private let operation: String
    private let state = Mutex(State.pending([], observed: false))

    fileprivate init(_ operation: String) {
        self.operation = operation
    }

    /// The call's result, such as the string an evaluation produced.
    package var value: String {
        get async throws {
            try await withCheckedThrowingContinuation { continuation in
                let finished: Result<String, RuntimeHostOperationError>? = state.withLock {
                    switch $0 {
                    case .pending(var waiters, _):
                        waiters.append(continuation)
                        $0 = .pending(waiters, observed: true)
                        return nil
                    case .finished(let result):
                        return result
                    }
                }
                if let finished {
                    continuation.resume(with: finished.mapError { $0 as any Error })
                }
            }
        }
    }

    fileprivate func finish(_ result: Result<String, RuntimeHostOperationError>) {
        let (waiters, observed) = state.withLock { state in
            guard case .pending(let waiters, let observed) = state else {
                return ([CheckedContinuation<String, any Error>](), true)
            }
            state = .finished(result)
            return (waiters, observed)
        }
        for waiter in waiters {
            waiter.resume(with: result.mapError { $0 as any Error })
        }
        if case .failure(let error) = result, !observed {
            NucleusLogger(subsystem: "react-runtime").error("\(operation) failed: \(error)")
        }
    }
}

/// Called once, on the JavaScript thread, with the outcome of the call it was
/// handed to.
private nonisolated func makeCompletion(
    _ call: RuntimeCall
) -> nucleus.react.ReactRuntimeHostFacade.Completion {
    unsafe .init { result in
        call.finish(
            result.succeeded
                ? .success(String(result.stringValue))
                : .failure(RuntimeHostOperationError(message: runtimeHostErrorMessage(result))))
    }
}

private nonisolated func makeAnimationFrameRequest(
    _ handler: @escaping @Sendable () -> Bool
) -> nucleus.react.ReactRuntimeHostFacade.AnimationFrameRequest {
    unsafe .init { handler() }
}

/// Runs on the JavaScript thread: the request is copied out of the borrowed
/// C++ value before the hop to the main actor.
private nonisolated func makeDevelopmentHandler(
    _ handler: @escaping @MainActor @Sendable (ReactDevelopmentRequest) -> Void
) -> nucleus.react.DevelopmentHandler {
    unsafe .init { request in
        let value = ReactDevelopmentRequest(request)
        Task { @MainActor in
            handler(value)
        }
    }
}

/// Runs on the JavaScript thread: the entry is copied out of the borrowed C++
/// value before `handler` sees it.
private nonisolated func makeJavaScriptLogHandler(
    _ handler: @escaping @Sendable (ReactJavaScriptLog) -> Void
) -> nucleus.react.JavaScriptLogHandler {
    unsafe .init { entry in
        handler(ReactJavaScriptLog(entry))
    }
}

private nonisolated func makeAnimationFrameCancel(
    _ handler: @escaping @Sendable () -> Void
) -> nucleus.react.ReactRuntimeHostFacade.AnimationFrameCancel {
    unsafe .init { handler() }
}

/// One React runtime, which runs on a JavaScript thread of its own. The host
/// belongs to the main actor: its calls queue work on the JavaScript thread
/// and return, and those whose outcome matters are `async`, completing when
/// the JavaScript thread has done the work. Work the runtime hands the main
/// actor, such as Reanimated's UI jobs, runs when the main actor next turns.
@MainActor
@safe package final class RuntimeHost {
    private var facade: nucleus.react.ReactRuntimeHostFacade
    private let networkTransport: ReactNetworkTransport
    package let mountConsumer: MountConsumer

    /// A runtime whose text Fabric measures with `textSystem`: the text system
    /// of the views the runtime mounts, so measured and drawn text agree. A
    /// runtime that mounts no views measures with a Skia text system of its
    /// own.
    package init(textSystem: TextSystem? = nil) throws {
        let textSystem = textSystem ?? Self.standaloneTextSystem()
        guard
            nucleus.text.installTextRenderingBridge()
                != nucleus.text.TextRenderingBridgeInstallStatus
                .conflictingProvider
        else {
            throw RuntimeHostOperationError(
                message:
                    "conflicting Graphite text borrow provider")
        }
        let consumer = MountConsumer()
        mountConsumer = consumer
        let networkTransport = ReactNetworkTransport()
        self.networkTransport = networkTransport
        facade = nucleus.react.ReactRuntimeHostFacade(
            networkTransport.makeFacade())
        try requireSuccess(facade.initializationResult())
        unsafe facade.setMountingObserver(makeMountingObserver(consumer))
        // Fabric lays text out on the JavaScript thread, through the text
        // system's measurer.
        guard let textMeasurer = textSystem.measurer else {
            throw RuntimeHostOperationError(
                message: "the runtime's text system has no text backend installed")
        }
        let measurer = ReactTextMeasurer(textMeasurer)
        unsafe facade.setTextMeasureFunction(makeTextMeasureFunction(measurer))
        unsafe facade.setMainWake(
            makeMainWake { [weak self] in
                Task { @MainActor in self?.drainMainQueue() }
            })
    }

    /// Runs the work the runtime queued for the main actor.
    private func drainMainQueue() {
        _ = facade.drainMainQueue()
    }

    /// Queues `call` on the JavaScript thread, with a completion that
    /// reports its outcome to the returned handle.
    private func perform(
        _ operation: String,
        _ call: (
            inout nucleus.react.ReactRuntimeHostFacade,
            nucleus.react.ReactRuntimeHostFacade.Completion
        ) -> Void
    ) -> RuntimeCall {
        let runtimeCall = RuntimeCall(operation)
        unsafe call(&facade, makeCompletion(runtimeCall))
        return runtimeCall
    }

    private static func standaloneTextSystem() -> TextSystem {
        let textSystem = TextSystem()
        SkiaTextLayoutBackend.install(in: textSystem)
        return textSystem
    }

    @discardableResult
    package func evaluateBytecode(at path: String) -> RuntimeCall {
        unsafe perform("evaluateBytecode") { unsafe $0.evaluateBytecode(std.string(path), $1) }
    }

    @discardableResult
    package func installFabric() -> RuntimeCall {
        unsafe perform("installFabric") { unsafe $0.installFabric($1) }
    }

    package func registerSurface(id: Int) {
        facade.registerSurface(CInt(id))
    }

    package func configureSurface(id: Int, width: Double, height: Double) {
        facade.configureSurface(CInt(id), width, height)
    }

    /// Updates the `DeviceInfo` TurboModule's window/screen metrics so
    /// JS-side `Dimensions.get('window')` reflects the real output size.
    /// `width`/`height` are logical points. Defaults to `scale = 1.0`,
    /// `fontScale = 1.0` when those aren't known.
    package func setDisplayMetrics(
        width: Double,
        height: Double,
        scale: Double = 1.0,
        fontScale: Double = 1.0
    ) {
        facade.setDisplayMetrics(width, height, scale, fontScale)
    }

    package func stopSurface(id: Int) {
        facade.stopSurface(CInt(id))
    }

    @discardableResult
    package func runApplication(surfaceID: Int, appKey: String) -> RuntimeCall {
        unsafe perform("runApplication") {
            unsafe $0.runApplication(CInt(surfaceID), std.string(appKey), $1)
        }
    }

    @discardableResult
    package func evaluateJavaScriptSource(_ source: String, sourceUrl: String) -> RuntimeCall {
        unsafe perform("evaluateJavaScriptSource") {
            unsafe $0.evaluateJavaScriptSource(std.string(source), std.string(sourceUrl), $1)
        }
    }

    /// Evaluates `source` on the JavaScript thread; the call's value is its
    /// result as a string.
    @discardableResult
    package func evaluateJavaScriptForString(
        _ source: String,
        sourceUrl: String
    ) -> RuntimeCall {
        unsafe perform("evaluateJavaScriptForString") {
            unsafe $0.evaluateJavaScriptForString(std.string(source), std.string(sourceUrl), $1)
        }
    }

    /// Installs the platform's one-shot presentation callback, which the
    /// runtime calls on the main actor. All native and JavaScript animation
    /// demand in this runtime is coalesced onto it.
    package func setAnimationFrameScheduler(
        request: @escaping @Sendable () -> Bool,
        cancel: @escaping @Sendable () -> Void
    ) {
        unsafe facade.setAnimationFrameScheduler(
            makeAnimationFrameRequest(request),
            makeAnimationFrameCancel(cancel))
    }

    /// Delivers one monotonic platform presentation timestamp.
    package func deliverAnimationFrame(timestampNanoseconds: UInt64) {
        facade.deliverAnimationFrame(timestampNanoseconds)
    }

    /// Thread-safe. Queues a device event with the given name and optional
    /// JSON-encoded payload on the JavaScript thread.
    package func emitDeviceEvent(name: String, payloadJson: String = "") {
        facade.emitDeviceEvent(std.string(name), std.string(payloadJson))
    }

    package func setAppState(_ state: String) {
        facade.setAppState(std.string(state))
    }

    /// Install the JS→native command handler. JS initiates
    /// `NucleusHostCommand.invoke(command, argsJson)` within a runtime call; Swift
    /// receives the copied values asynchronously on `MainActor`. The runtime
    /// owns the closure and drops it once no in-flight invocation can still
    /// reference it, so replacing the handler or tearing the runtime down
    /// releases the previous closure's captures exactly once.
    package func setCommandHandler(
        _ handler:
            @escaping @MainActor @Sendable (
                String,
                String
            ) -> Void
    ) {
        unsafe facade.setCommandHandler(makeCommandHandler(handler))
    }

    /// Loads this runtime's images through `pipeline`: remote images are
    /// fetched with the runtime's network transport, sharing JavaScript's
    /// cookies, and `Image.getSize`, `Image.prefetch`, and `Image.queryCache`
    /// answer from the pipeline.
    package func installImagePipeline(_ pipeline: ImageRequestPipeline) {
        let transport = networkTransport
        pipeline.remoteImageLoader = RemoteImageLoader { request in
            try await transport.fetchBytes(
                request.url, headers: request.headers.map { ($0.name, $0.value) })
        }
        facade.setImageLoader(Self.makeImageLoader(pipeline))
    }

    /// The loader's functions run on the JavaScript thread, so they are built
    /// outside the main actor's isolation and hop to it for the pipeline.
    private nonisolated static func makeImageLoader(
        _ pipeline: ImageRequestPipeline
    ) -> nucleus.react.ImageLoader {
        unsafe nucleus.react.ImageLoader(
            .init { uri, headers, completion in
                let completion = ImageCompletion(completion)
                let uri = String(uri)
                let headers = headers.map {
                    RemoteImageRequest.Header(
                        name: String($0.name), value: String($0.value))
                }
                Task { @MainActor in
                    switch await Self.resolve(uri, headers: headers, in: pipeline) {
                    case .success(let resolved):
                        guard let size = resolved.pixelSize else {
                            completion.value.reject(
                                std.string("\(uri) has no size of its own"))
                            return
                        }
                        completion.value.resolve(size.width, size.height)
                    case .failure(let failure):
                        completion.value.reject(std.string(failure.message))
                    }
                }
            },
            .init { uri, completion in
                let completion = ImageCompletion(completion)
                let uri = String(uri)
                Task { @MainActor in
                    switch await Self.resolve(uri, in: pipeline) {
                    case .success: completion.value.resolve()
                    case .failure(let failure):
                        completion.value.reject(std.string(failure.message))
                    }
                }
            },
            .init { uris, completion in
                let completion = ImageCompletion(completion)
                let uris = uris.map { String($0) }
                Task { @MainActor in
                    var cached = nucleus.react.ImageCacheQueryCompletion.CachedFlags()
                    for uri in uris {
                        let source = ReactImageProps.requestSource(for: uri)
                        let held = source.flatMap { pipeline.cachedResolution(for: $0) }
                        cached.push_back(held == nil ? 0 : 1)
                    }
                    completion.value.resolve(cached)
                }
            })
    }

    private struct ImageLoadFailure: Error {
        let message: String
    }

    @MainActor
    private static func resolve(
        _ uri: String, headers: [RemoteImageRequest.Header] = [], in pipeline: ImageRequestPipeline
    ) async -> Result<ResolvedImageSource, ImageLoadFailure> {
        guard let source = ReactImageProps.requestSource(for: uri, headers: headers) else {
            return .failure(ImageLoadFailure(message: "Unsupported image source \(uri)"))
        }
        switch await pipeline.resolve(source) {
        case .success(let resolved): return .success(resolved)
        case .failure(.undecodable):
            return .failure(ImageLoadFailure(message: "\(uri) is not an image"))
        case .failure: return .failure(ImageLoadFailure(message: "Could not load image \(uri)"))
        }
    }

    /// Calls `method` on the JavaScript module registered as `module` through
    /// `RN$registerCallableModule`, with `arguments` encoded as a JSON array.
    @discardableResult
    package func callFunctionOnModule(
        _ module: String,
        method: String,
        argumentsJSON: String
    ) -> RuntimeCall {
        unsafe perform("callFunctionOnModule") {
            unsafe $0.callFunctionOnModule(
                std.string(module), std.string(method), std.string(argumentsJSON), $1)
        }
    }

    /// Sends `console` output and the exceptions JavaScript reports to
    /// `handler`, on the JavaScript thread.
    package func setJavaScriptLogHandler(
        _ handler: @escaping @Sendable (ReactJavaScriptLog) -> Void
    ) {
        unsafe facade.setJavaScriptLogHandler(makeJavaScriptLogHandler(handler))
    }

    /// Registers React Native's development modules, which keep what they
    /// remember across launches, such as React DevTools' settings, in
    /// `storage`. Their requests arrive on the main actor.
    package func enableDevelopment(
        storage: URL,
        _ handler: @escaping @MainActor @Sendable (ReactDevelopmentRequest) -> Void
    ) {
        unsafe facade.enableDevelopment(makeDevelopmentHandler(handler), std.string(storage.path))
    }

    /// Registers the runtime with `inspector`'s page, so React Native
    /// DevTools debugs it. Call before the bundle evaluates.
    @discardableResult
    package func attach(to inspector: ReactInspector) -> RuntimeCall {
        let host = inspector.host
        return unsafe perform("attachInspector") { unsafe $0.attachInspector(host, $1) }
    }

    /// Starts Hermes's sampling profiler, which samples every Hermes runtime
    /// in the process.
    @discardableResult
    package func startSamplingProfiler() -> RuntimeCall {
        unsafe perform("startSamplingProfiler") { unsafe $0.startSamplingProfiler($1) }
    }

    /// Stops the sampling profiler and writes its profile to `path`, in the
    /// Chrome trace format.
    @discardableResult
    package func stopSamplingProfiler(writingTo path: String) -> RuntimeCall {
        unsafe perform("stopSamplingProfiler") {
            unsafe $0.stopSamplingProfiler(std.string(path), $1)
        }
    }

    package var surfaceCount: UInt32 {
        UInt32(facade.surfaceCount())
    }

    package var fabricMountReport: RuntimeMountReport {
        let report = facade.readFabricMountReport()
        return RuntimeMountReport(
            commitCount: UInt32(report.commitCount),
            mutationCount: UInt32(report.mutationCount)
        )
    }

    @MainActor
    package func pendingMountEventCount(surfaceID: Int) -> UInt32 {
        mountConsumer.pendingCount(surfaceID: surfaceID)
    }

    nonisolated package static func hermesCanCreateRuntime() -> Bool {
        nucleus.react.ReactRuntimeHostFacade.hermesCanCreateRuntime()
    }

    nonisolated package static func hermesBytecodeVersion() -> UInt32 {
        UInt32(
            nucleus.react.ReactRuntimeHostFacade.hermesBytecodeVersion())
    }

    nonisolated package static func hermesIntlDateTimeFormatWorks() -> Bool {
        nucleus.react.ReactRuntimeHostFacade.hermesIntlDateTimeFormatWorks()
    }
}

extension RuntimeHost: ReactSurfaceInputSink {
    package func dispatchTouch(_ phase: ReactTouchPhase, _ input: ReactTouchInput) {
        var touch = nucleus.react.TouchInput()
        touch.surfaceId = Int32(input.surfaceID)
        touch.target = Int32(input.target)
        touch.identifier = Int32(input.identifier)
        touch.pageX = input.page.x
        touch.pageY = input.page.y
        touch.offsetX = input.offset.x
        touch.offsetY = input.offset.y
        touch.screenX = input.page.x
        touch.screenY = input.page.y
        touch.force = Float(input.force)
        touch.timestamp = input.timestamp
        let cxxPhase: nucleus.react.TouchPhase =
            switch phase {
            case .start: .Start
            case .move: .Move
            case .end: .End
            case .cancel: .Cancel
            }
        facade.dispatchTouch(cxxPhase, touch)
    }

    package func dispatchPointer(_ phase: ReactPointerPhase, _ input: ReactPointerInput) {
        var pointer = nucleus.react.PointerInput()
        pointer.surfaceId = Int32(input.surfaceID)
        pointer.target = Int32(input.target)
        pointer.pointerId = Int32(input.pointerID)
        pointer.kind =
            switch input.kind {
            case .mouse: .Mouse
            case .pen: .Pen
            case .touch: .Touch
            }
        pointer.clientX = input.client.x
        pointer.clientY = input.client.y
        pointer.offsetX = input.offset.x
        pointer.offsetY = input.offset.y
        pointer.screenX = input.client.x
        pointer.screenY = input.client.y
        pointer.pressure = Float(input.pressure)
        pointer.button = Int32(input.button)
        pointer.buttons = Int32(input.buttons)
        pointer.ctrlKey = input.modifiers.contains(.control)
        pointer.shiftKey = input.modifiers.contains(.shift)
        pointer.altKey = input.modifiers.contains(.option)
        pointer.metaKey = input.modifiers.contains(.command)
        pointer.timestamp = input.timestamp
        let cxxPhase: nucleus.react.PointerPhase =
            switch phase {
            case .down: .Down
            case .move: .Move
            case .up: .Up
            case .cancel: .Cancel
            case .leave: .Leave
            }
        facade.dispatchPointer(cxxPhase, pointer)
    }

    package func dispatchScrollEvent(
        _ type: ReactScrollEventType,
        tag: Int,
        metrics: ReactScrollMetrics
    ) {
        var cxx = nucleus.react.ScrollMetrics()
        cxx.contentOffsetX = metrics.contentOffset.x
        cxx.contentOffsetY = metrics.contentOffset.y
        cxx.contentWidth = metrics.contentSize.width
        cxx.contentHeight = metrics.contentSize.height
        cxx.containerWidth = metrics.containerSize.width
        cxx.containerHeight = metrics.containerSize.height
        cxx.insetTop = metrics.contentInset.top
        cxx.insetLeft = metrics.contentInset.left
        cxx.insetBottom = metrics.contentInset.bottom
        cxx.insetRight = metrics.contentInset.right
        cxx.velocityX = metrics.velocity.x
        cxx.velocityY = metrics.velocity.y
        cxx.targetContentOffsetX = metrics.targetContentOffset.x
        cxx.targetContentOffsetY = metrics.targetContentOffset.y
        cxx.timestamp = metrics.timestamp
        let cxxType: nucleus.react.ScrollEventType =
            switch type {
            case .scroll: .Scroll
            case .beginDrag: .BeginDrag
            case .endDrag: .EndDrag
            case .momentumBegin: .MomentumBegin
            case .momentumEnd: .MomentumEnd
            }
        facade.dispatchScrollEvent(CInt(tag), cxxType, cxx)
    }

    package func updateScrollContentOffset(tag: Int, offset: Point) {
        facade.updateScrollContentOffset(CInt(tag), offset.x, offset.y)
    }

    package func dispatchTextInputEvent(
        _ type: ReactTextInputEventType,
        tag: Int,
        metrics: ReactTextInputMetrics
    ) {
        var cxx = nucleus.react.TextInputMetrics()
        cxx.text = std.string(metrics.text)
        cxx.selectionStart = CInt(metrics.selection.lowerBound)
        cxx.selectionEnd = CInt(metrics.selection.upperBound)
        cxx.eventCount = CInt(metrics.eventCount)
        cxx.contentWidth = metrics.contentSize.width
        cxx.contentHeight = metrics.contentSize.height
        cxx.containerWidth = metrics.containerSize.width
        cxx.containerHeight = metrics.containerSize.height
        let cxxType: nucleus.react.TextInputEventType =
            switch type {
            case .focus: .Focus
            case .blur: .Blur
            case .change: .Change
            case .selectionChange: .SelectionChange
            case .submitEditing: .SubmitEditing
            case .endEditing: .EndEditing
            case .contentSizeChange: .ContentSizeChange
            }
        facade.dispatchTextInputEvent(CInt(tag), cxxType, cxx)
    }

    package func dispatchTextInputKeyPress(tag: Int, key: String, eventCount: Int) {
        facade.dispatchTextInputKeyPress(CInt(tag), std.string(key), CInt(eventCount))
    }

    package func dispatchImageEvent(_ event: ReactImageEvent, tag: Int, uri: String) {
        var type = nucleus.react.ImageEventType.LoadStart
        var size = Size.zero
        var message = ""
        switch event {
        case .loadStart: type = .LoadStart
        case .load(let loaded):
            type = .Load
            size = loaded
        case .error(let description):
            type = .Error
            message = description
        case .loadEnd: type = .LoadEnd
        }
        facade.dispatchImageEvent(
            CInt(tag), type, std.string(uri), size.width, size.height, std.string(message))
    }

    package func updateTextInputState(tag: Int, text: String, eventCount: Int) {
        facade.updateTextInputState(CInt(tag), std.string(text), CInt(eventCount))
    }

    package func responderState(surfaceID: Int) -> ReactResponderState {
        let state = facade.responderState(CInt(surfaceID))
        return ReactResponderState(
            isJSResponder: state.isJSResponder,
            blockNativeResponder: state.blockNativeResponder)
    }

}

/// A completion the runtime hands over on the JavaScript thread, answered
/// later on the main actor. Each completion's callables may be invoked from any
/// thread.
@safe private final class ImageCompletion<Value>: @unchecked Sendable {
    let value: Value

    init(_ value: consuming Value) {
        self.value = value
    }
}
