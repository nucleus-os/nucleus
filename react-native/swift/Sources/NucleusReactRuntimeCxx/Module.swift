import CxxStdlib
import NucleusFoundation
import NucleusReactRuntimeCxxBridge
import NucleusTextRenderingBridge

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

private nonisolated func makeJSWorkWake(
    _ handler: @escaping @Sendable () -> Void
) -> nucleus.react.ReactRuntimeHostFacade.JSWorkWake {
    unsafe .init { handler() }
}

private nonisolated func makeAnimationFrameRequest(
    _ handler: @escaping @Sendable () -> Bool
) -> nucleus.react.ReactRuntimeHostFacade.AnimationFrameRequest {
    unsafe .init { handler() }
}

/// Runs within a runtime call: the request is copied out of the borrowed C++
/// value before the hop to the main actor.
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

/// Runs within a runtime call: the entry is copied out of the borrowed C++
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

@MainActor
@safe package final class RuntimeHost {
    private var facade: nucleus.react.ReactRuntimeHostFacade
    private let networkTransport: ReactNetworkTransport
    package let mountConsumer: MountConsumer

    package init() throws {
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
        try requireSuccess(
            unsafe facade.setMountingObserver(
                nucleus.react.makeMountingObserver(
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
            ))
        let textLayout = DefaultTextLayoutHandler()
        try requireSuccess(
            unsafe facade.setTextMeasureFunction(
                .init { request in
                    textLayout.measure(request)
                }
            ))
    }

    package func evaluateBytecode(at path: String) throws {
        try requireSuccess(facade.evaluateBytecode(std.string(path)))
    }

    package func installFabric() throws {
        try requireSuccess(facade.installFabric())
    }

    package func registerSurface(id: Int) throws {
        try requireSuccess(facade.registerSurface(CInt(id)))
    }

    package func configureSurface(id: Int, width: Double, height: Double) throws {
        try requireSuccess(
            facade.configureSurface(CInt(id), width, height))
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
    ) throws {
        try requireSuccess(
            facade.setDisplayMetrics(width, height, scale, fontScale))
    }

    package func stopSurface(id: Int) throws {
        try requireSuccess(facade.stopSurface(CInt(id)))
    }

    package func runApplication(surfaceID: Int, appKey: String) throws {
        try requireSuccess(
            facade.runApplication(CInt(surfaceID), std.string(appKey)))
    }

    package func evaluateJavaScriptSource(_ source: String, sourceUrl: String) throws {
        try requireSuccess(
            facade.evaluateJavaScriptSource(
                std.string(source),
                std.string(sourceUrl)))
    }

    @discardableResult
    package func evaluateJavaScriptForString(
        _ source: String,
        sourceUrl: String
    ) throws -> String {
        let result = facade.evaluateJavaScriptForString(
            std.string(source),
            std.string(sourceUrl))
        try requireSuccess(result)
        return String(result.stringValue)
    }

    @discardableResult
    package func drainPendingJSCalls() throws -> UInt32 {
        let result = facade.drainPendingJSCalls()
        try requireSuccess(result)
        return UInt32(result.unsignedValue)
    }

    /// Install the embedding event loop's cross-thread JS-work wake. The
    /// closure runs on whichever thread first queues work onto an empty
    /// invoker queue, and the runtime retires it once no signal can still
    /// reference it.
    package func setJSWorkWakeHandler(
        _ handler: @escaping @Sendable () -> Void
    ) throws {
        try requireSuccess(
            unsafe facade.setJSWorkWakeHandler(makeJSWorkWake(handler)))
    }

    /// Installs the platform's one-shot presentation callback. All native and
    /// JavaScript animation demand in this runtime is coalesced onto it.
    package func setAnimationFrameScheduler(
        request: @escaping @Sendable () -> Bool,
        cancel: @escaping @Sendable () -> Void
    ) throws {
        try requireSuccess(
            unsafe facade.setAnimationFrameScheduler(
                makeAnimationFrameRequest(request),
                makeAnimationFrameCancel(cancel)
            ))
    }

    /// Delivers one monotonic platform presentation timestamp.
    package func deliverAnimationFrame(timestampNanoseconds: UInt64) throws {
        try requireSuccess(
            facade.deliverAnimationFrame(timestampNanoseconds))
    }

    /// Thread-safe. Queues a device event with the given name and optional
    /// JSON-encoded payload; it is delivered the next time
    /// `drainPendingJSCalls` runs.
    package func emitDeviceEvent(name: String, payloadJson: String = "") throws {
        try requireSuccess(
            facade.emitDeviceEvent(
                std.string(name),
                std.string(payloadJson)))
    }

    package func setAppState(_ state: String) throws {
        try requireSuccess(facade.setAppState(std.string(state)))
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
    ) throws {
        try requireSuccess(
            unsafe facade.setCommandHandler(
                .init { command, argsJson in
                    // Runs within a runtime call. Both parameters borrow locals the
                    // TurboModule call destroys on return, so copy them before
                    // the task rather than capturing the references.
                    let commandValue = String(command)
                    let argsJsonValue = String(argsJson)
                    Task { @MainActor in
                        handler(commandValue, argsJsonValue)
                    }
                }))
    }

    /// Calls `method` on the JavaScript module registered as `module` through
    /// `RN$registerCallableModule`, with `arguments` encoded as a JSON array.
    package func callFunctionOnModule(
        _ module: String,
        method: String,
        argumentsJSON: String
    ) throws {
        try requireSuccess(
            facade.callFunctionOnModule(
                std.string(module), std.string(method), std.string(argumentsJSON)))
    }

    /// Sends `console` output and the exceptions JavaScript reports to
    /// `handler`, on the JavaScript thread.
    package func setJavaScriptLogHandler(
        _ handler: @escaping @Sendable (ReactJavaScriptLog) -> Void
    ) throws {
        try requireSuccess(unsafe facade.setJavaScriptLogHandler(makeJavaScriptLogHandler(handler)))
    }

    /// Registers React Native's development modules. Their requests arrive on
    /// the main actor, after the JavaScript call that raised them returns.
    package func enableDevelopment(
        _ handler: @escaping @MainActor @Sendable (ReactDevelopmentRequest) -> Void
    ) throws {
        try requireSuccess(unsafe facade.enableDevelopment(makeDevelopmentHandler(handler)))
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
        reportInputFailure(facade.dispatchTouch(cxxPhase, touch), kind: "touch")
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
        reportInputFailure(facade.dispatchPointer(cxxPhase, pointer), kind: "pointer")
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
        reportInputFailure(
            facade.dispatchScrollEvent(CInt(tag), cxxType, cxx), kind: "scroll")
    }

    package func updateScrollContentOffset(tag: Int, offset: Point) {
        reportInputFailure(
            facade.updateScrollContentOffset(CInt(tag), offset.x, offset.y),
            kind: "scroll state")
    }

    package func responderState(surfaceID: Int) -> ReactResponderState {
        let state = facade.responderState(CInt(surfaceID))
        return ReactResponderState(
            isJSResponder: state.isJSResponder,
            blockNativeResponder: state.blockNativeResponder)
    }

    /// Input is fire-and-forget, as on every React Native platform: a handler
    /// that throws reports through the runtime's error handling, and the
    /// failure is logged rather than returned to the scene that delivered it.
    private func reportInputFailure(
        _ result: nucleus.react.RuntimeHostResult,
        kind: String
    ) {
        guard !result.succeeded else { return }
        NucleusLogger(subsystem: "react-runtime").error(
            "\(kind) input dispatch failed: \(runtimeHostErrorMessage(result))")
    }
}
