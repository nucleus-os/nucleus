// The host state machine and error codes. AndroidHostCore
// is the C++-interop-side host (it owns the renderer/runtime/Vulkan sub-states
// that require cxx-interop). The non-cxx AndroidJNI facade `AndroidHost`
// wraps an instance of this and is what swift-java extracts; this type carries
// the whole state machine.

internal import AndroidHostLifecycle
internal import BitmeadowPresentation

package enum AndroidErrorCode: Int32 {
    case none = 0
    case invalid_handle = 1
    case allocation_failed = 2
    case registry_failed = 3
    case surface_null = 4
    case surface_acquire_failed = 5
    case no_surface = 6
    case not_started = 7
    case context_null = 8
    case asset_manager_failed = 9
    case asset_open_failed = 10
    case asset_read_failed = 11
    case asset_path_rejected = 12
    case runtime_not_attached = 13
    case render_not_started = 14
    case owner_thread_violation = 15
    case application_launch_failed = 16
}

@safe struct PlatformContext {
    var configured: Bool = false
    var asset_manager: UnsafeMutableRawPointer? = nil
    var density: Float = 1.0
    var sdk_int: Int32 = 0
    var files_dir: String? = nil
    var cache_dir: String? = nil
    var package_name: String? = nil

    // Always succeeds in Swift (String copies cannot fail allocation).
    mutating func configure(
        _ assetManager: UnsafeMutableRawPointer,
        _ density: Float,
        _ sdkInt: Int32,
        _ filesDir: String,
        _ cacheDir: String,
        _ packageName: String
    ) -> Bool {
        clear()
        unsafe self.asset_manager = assetManager
        self.density = density
        self.sdk_int = sdkInt
        self.files_dir = filesDir
        self.cache_dir = cacheDir
        self.package_name = packageName
        self.configured = true
        return true
    }

    mutating func clear() {
        files_dir = nil
        cache_dir = nil
        package_name = nil
        unsafe asset_manager = nil
        configured = false
        density = 1.0
        sdk_int = 0
    }
}

@safe struct SurfaceState {
    private var ownership =
        unsafe NativeSurfaceSlot<UnsafeMutableRawPointer>()
    var native_window: UnsafeMutableRawPointer? {
        unsafe ownership.handle
    }
    var width: Int32 = 0
    var height: Int32 = 0
    var format: Int32 = 0
    var generation: UInt64 = 0

    mutating func attach(
        _ window: UnsafeMutableRawPointer,
        _ width: Int32,
        _ height: Int32,
        _ format: Int32
    ) -> UnsafeMutableRawPointer? {
        let previous = unsafe ownership.adopt(window)
        self.width = width
        self.height = height
        self.format = format
        generation &+= 1
        return unsafe previous
    }

    mutating func update(_ width: Int32, _ height: Int32, _ format: Int32) -> Bool {
        if unsafe native_window == nil { return false }
        self.width = width
        self.height = height
        self.format = format
        return true
    }

    mutating func detach() -> UnsafeMutableRawPointer? {
        guard unsafe native_window != nil,
            let previous = unsafe ownership.detach()
        else { return nil }
        width = 0
        height = 0
        format = 0
        generation &+= 1
        return unsafe previous
    }

}

struct FrameClock {
    var started: Bool = false
    var frame_count: UInt64 = 0
    var last_frame_time_nanos: Int64 = 0

    mutating func frame(_ frameTimeNanos: Int64) {
        frame_count &+= 1
        last_frame_time_nanos = frameTimeNanos
    }
}

struct TouchEvent {
    var action: Int32 = 0
    var pointer_id: Int32 = -1
    var pointer_count: Int32 = 0
    var tool_type: Int32 = 0
    var x: Float = 0
    var y: Float = 0
    var pressure: Float = 0
    var event_time_nanos: Int64 = 0
}

struct KeyEvent {
    var action: Int32 = 0
    var key_code: Int32 = 0
    var repeat_count: Int32 = 0
    var meta_state: Int32 = 0
    var event_time_nanos: Int64 = 0
}

struct InputQueue {
    var attached_to_window: Bool = false
    var has_window_focus: Bool = false
    var view_width: Int32 = 0
    var view_height: Int32 = 0
    var density: Float = 1.0
    var configuration_generation: UInt64 = 0
    var touch_event_count: UInt64 = 0
    var key_event_count: UInt64 = 0
    var ime_active: Bool = false
    var last_touch: TouchEvent = TouchEvent()
    var last_key: KeyEvent = KeyEvent()

    mutating func configureView(_ width: Int32, _ height: Int32, _ density: Float) {
        view_width = width
        view_height = height
        self.density = density
        configuration_generation &+= 1
    }

    mutating func touch(_ event: TouchEvent) {
        last_touch = event
        touch_event_count &+= 1
    }

    mutating func key(_ event: KeyEvent) {
        last_key = event
        key_event_count &+= 1
    }
}

struct RuntimeSlot {
    var host: AndroidRuntimeHost = AndroidRuntimeHost()
    var asset_smoke_value: Int32 = 0
    var asset_smoke_count: UInt64 = 0
}

struct LifecycleStats {
    var start_count: UInt64 = 0
    var stop_count: UInt64 = 0
    var window_attach_count: UInt64 = 0
    var window_detach_count: UInt64 = 0
    var window_focus_count: UInt64 = 0
    var surface_attach_count: UInt64 = 0
    var surface_change_count: UInt64 = 0
    var surface_detach_count: UInt64 = 0
    var ime_change_count: UInt64 = 0
}

package final class AndroidHostCore {
    var platform = PlatformContext()
    var surface = SurfaceState()
    var frame_clock = FrameClock()
    var input = InputQueue()
    var events = AndroidEventQueue()
    var runtime = RuntimeSlot()
    var lifecycle = LifecycleStats()
    var last_error: AndroidErrorCode = .none

    package let renderChannel: AndroidRenderChannel

    package init() {
        renderChannel = runtime.host.renderer.channel
    }

    package func teardown() -> UnsafeMutableRawPointer? {
        runtime.host.renderer.close()
        let window = unsafe surface.detach()
        unsafe runtime.host.updateSurface(nil, 0, 0, 0, surface.generation)
        if runtime.host.started {
            _ = runtime.host.stop()
        }
        if runtime.host.attached {
            _ = runtime.host.detach()
        }
        platform.clear()
        return unsafe window
    }

    package func start() -> Bool {
        frame_clock.started = true
        lifecycle.start_count &+= 1
        events.push(AndroidEvent(kind: .host_start))
        last_error = .none
        return true
    }

    package func stop() -> Bool {
        frame_clock.started = false
        lifecycle.stop_count &+= 1
        events.push(AndroidEvent(kind: .host_stop))
        last_error = .none
        return true
    }

    package func configureContext(
        _ assetManager: UnsafeMutableRawPointer,
        _ density: Float,
        _ sdkInt: Int32,
        _ filesDir: String,
        _ cacheDir: String,
        _ packageName: String
    ) -> Bool {
        if unsafe !platform.configure(
            assetManager,
            density,
            sdkInt,
            filesDir,
            cacheDir,
            packageName)
        {
            last_error = .allocation_failed
            return false
        }
        input.density = density
        last_error = .none
        return true
    }

    package func attachSurface(
        _ window: UnsafeMutableRawPointer,
        _ width: Int32,
        _ height: Int32,
        _ format: Int32
    ) -> UnsafeMutableRawPointer? {
        let previous = unsafe surface.attach(window, width, height, format)
        unsafe runtime.host.updateSurface(
            surface.native_window,
            surface.width,
            surface.height,
            surface.format,
            surface.generation
        )
        events.push(AndroidEvent(kind: .surface_attached, i0: width, i1: height, i2: format))
        lifecycle.surface_attach_count &+= 1
        last_error = .none
        return unsafe previous
    }

    package func updateSurface(_ width: Int32, _ height: Int32, _ format: Int32) -> Bool {
        if !surface.update(width, height, format) {
            last_error = .no_surface
            return false
        }
        unsafe runtime.host.updateSurface(
            surface.native_window,
            surface.width,
            surface.height,
            surface.format,
            surface.generation
        )
        events.push(AndroidEvent(kind: .surface_changed, i0: width, i1: height, i2: format))
        lifecycle.surface_change_count &+= 1
        last_error = .none
        return true
    }

    package func detachSurface() -> UnsafeMutableRawPointer? {
        guard let previous = unsafe surface.detach() else {
            last_error = .no_surface
            return nil
        }
        unsafe runtime.host.updateSurface(
            nil,
            0,
            0,
            0,
            surface.generation)
        events.push(AndroidEvent(kind: .surface_detached))
        lifecycle.surface_detach_count &+= 1
        last_error = .none
        return unsafe previous
    }

    package func frame(_ frameTimeNanos: Int64) -> Bool {
        if !frame_clock.started {
            last_error = .not_started
            return false
        }
        if unsafe surface.native_window == nil {
            last_error = .no_surface
            return false
        }

        frame_clock.frame(frameTimeNanos)
        events.push(AndroidEvent(kind: .frame, time_nanos: frameTimeNanos))
        last_error = .none
        return true
    }

    package func windowAttached() -> Bool {
        input.attached_to_window = true
        lifecycle.window_attach_count &+= 1
        events.push(AndroidEvent(kind: .window_attached))
        last_error = .none
        return true
    }

    package func windowDetached() -> Bool {
        input.attached_to_window = false
        input.has_window_focus = false
        lifecycle.window_detach_count &+= 1
        events.push(AndroidEvent(kind: .window_detached))
        last_error = .none
        return true
    }

    package func windowFocusChanged(_ hasFocus: Bool) -> Bool {
        input.has_window_focus = hasFocus
        lifecycle.window_focus_count &+= 1
        events.push(AndroidEvent(kind: .window_focus, flag: hasFocus))
        last_error = .none
        return true
    }

    package func windowInsets(
        _ bars: (Int32, Int32, Int32, Int32),
        _ cutout: (Int32, Int32, Int32, Int32),
        _ keyboard: (Int32, Int32, Int32, Int32)
    ) {
        runtime.host.renderer.edges = (bars, cutout, keyboard)
    }

    package func configurationChanged(_ width: Int32, _ height: Int32, _ density: Float) -> Bool {
        input.configureView(width, height, density)
        platform.density = density
        runtime.host.renderer.configureDensity(density)
        events.push(AndroidEvent(kind: .configuration, i0: width, i1: height, f0: density))
        last_error = .none
        return true
    }

    package func trimMemory() {
        runtime.host.renderer.trimMemory()
    }

    package func touchEvent(
        _ action: Int32,
        _ pointerId: Int32,
        _ pointerCount: Int32,
        _ toolType: Int32,
        _ x: Float,
        _ y: Float,
        _ pressure: Float,
        _ eventTimeNanos: Int64
    ) -> Bool {
        let event = TouchEvent(
            action: action,
            pointer_id: pointerId,
            pointer_count: pointerCount,
            tool_type: toolType,
            x: x,
            y: y,
            pressure: pressure,
            event_time_nanos: eventTimeNanos
        )
        input.touch(event)
        runtime.host.renderer.receiveTouch(event)
        events.push(
            AndroidEvent(
                kind: .touch,
                i0: action,
                i1: pointerId,
                i2: pointerCount,
                f0: x,
                f1: y,
                f2: pressure,
                time_nanos: eventTimeNanos
            ))
        last_error = .none
        return true
    }

    package func keyEvent(
        _ action: Int32,
        _ keyCode: Int32,
        _ repeatCount: Int32,
        _ metaState: Int32,
        _ unicode: Int32,
        _ eventTimeNanos: Int64
    ) -> Bool {
        runtime.host.renderer.key(action, keyCode, repeatCount, metaState, unicode, eventTimeNanos)
        input.key(
            KeyEvent(
                action: action,
                key_code: keyCode,
                repeat_count: repeatCount,
                meta_state: metaState,
                event_time_nanos: eventTimeNanos
            ))
        events.push(
            AndroidEvent(
                kind: .key,
                i0: action,
                i1: keyCode,
                i2: repeatCount,
                i3: metaState,
                time_nanos: eventTimeNanos
            ))
        last_error = .none
        return true
    }

    package var editorID: Int64 { runtime.host.renderer.editorID }

    package func editText(_ editor: Int64, _ text: String, _ composing: Bool) -> Bool {
        runtime.host.renderer.editText(editor, text, composing)
    }

    package func imeStateChanged(_ active: Bool) -> Bool {
        input.ime_active = active
        lifecycle.ime_change_count &+= 1
        events.push(AndroidEvent(kind: .ime, flag: active))
        last_error = .none
        return true
    }

    package func runtimeAttach() -> Bool {
        runtime.host.renderer.configureDensity(platform.density)
        let attached = unsafe runtime.host.attach(
            AttachSnapshot(
                platform_configured: platform.configured,
                asset_provider_available: platform.asset_manager != nil,
                surface_window: surface.native_window,
                surface_width: surface.width,
                surface_height: surface.height,
                surface_format: surface.format,
                surface_generation: surface.generation,
                density: platform.density,
                sdk_int: platform.sdk_int,
                queued_events: events.queuedCount(),
                cache_dir: platform.cache_dir
            ))
        if !attached {
            last_error = .runtime_not_attached
            return false
        }
        events.push(AndroidEvent(kind: .runtime_attach))
        last_error = .none
        return true
    }

    package func runtimeStart() -> Bool {
        // Enter user code without a mutable access to the runtime. A callback
        // can close this host or try to start it again.
        if runtime.host.attached
            && !runtime.host.renderer.startApplication(filesDirectory: platform.files_dir)
        {
            last_error = .application_launch_failed
            return false
        }
        if !runtime.host.start() {
            last_error = .runtime_not_attached
            return false
        }
        events.push(AndroidEvent(kind: .runtime_start))
        last_error = .none
        return true
    }

    /// Render the frame a vsync callback targets: it presents at
    /// `presentationNanos`, and animations sample that time. A refresh
    /// interval of zero is unknown.
    package func runtimeFrame(
        _ presentationNanos: Int64, _ deadlineNanos: Int64, _ refreshIntervalNanos: Int64
    ) -> Bool {
        let target = FrameTarget(
            presentationNanoseconds: UInt64(clamping: presentationNanos),
            deadlineNanoseconds: UInt64(clamping: deadlineNanos),
            refreshIntervalNanoseconds: refreshIntervalNanos > 0
                ? UInt64(refreshIntervalNanos) : nil, hostSupplied: presentationNanos > 0)
        let drainedEvents = events.drainStats()
        if !runtime.host.frame(target, drainedEvents) {
            last_error = .render_not_started
            return false
        }
        events.push(
            AndroidEvent(
                kind: .runtime_frame,
                time_nanos: Int64(clamping: target.presentationNanoseconds)))
        last_error = .none
        return true
    }

    package func runtimeStop() -> Bool {
        if !runtime.host.stop() {
            last_error = .runtime_not_attached
            return false
        }
        events.push(AndroidEvent(kind: .runtime_stop))
        last_error = .none
        return true
    }

    package func runtimeDetach() -> Bool {
        if !runtime.host.detach() {
            last_error = .runtime_not_attached
            return false
        }
        events.push(AndroidEvent(kind: .runtime_detach))
        last_error = .none
        return true
    }

    package func renderStatusCode() -> Int32 {
        last_error = .none
        return runtime.host.renderStatusCode()
    }

    package func setError(_ code: AndroidErrorCode) {
        last_error = code
    }

    package func lastErrorCode() -> Int32 {
        return last_error.rawValue
    }

}
