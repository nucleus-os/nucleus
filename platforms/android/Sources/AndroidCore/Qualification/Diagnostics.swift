internal import BitmeadowPresentation
internal import AndroidPresentation

// Diagnostic code constants (1..65), matching Host.Diagnostic.
enum Diagnostic {
    static let platform_configured: Int32 = 1
    static let host_started: Int32 = 2
    static let window_attached: Int32 = 3
    static let window_focused: Int32 = 4
    static let surface_attached: Int32 = 5
    static let surface_width: Int32 = 6
    static let surface_height: Int32 = 7
    static let surface_format: Int32 = 8
    static let surface_generation: Int32 = 9
    static let host_frame_count: Int32 = 10
    static let host_last_frame_time_nanos: Int32 = 11
    static let view_width: Int32 = 12
    static let view_height: Int32 = 13
    static let density_milli: Int32 = 14
    static let configuration_generation: Int32 = 15
    static let touch_event_count: Int32 = 16
    static let last_touch_action: Int32 = 17
    static let last_touch_pointer_id: Int32 = 18
    static let last_touch_pointer_count: Int32 = 19
    static let last_touch_x_milli: Int32 = 20
    static let last_touch_y_milli: Int32 = 21
    static let last_touch_pressure_milli: Int32 = 22
    static let last_touch_time_nanos: Int32 = 23
    static let key_event_count: Int32 = 24
    static let last_key_action: Int32 = 25
    static let last_key_code: Int32 = 26
    static let last_key_repeat_count: Int32 = 27
    static let last_key_meta_state: Int32 = 28
    static let last_key_time_nanos: Int32 = 29
    static let ime_active: Int32 = 30
    static let queued_event_count: Int32 = 31
    static let dropped_event_count: Int32 = 32
    static let host_start_count: Int32 = 33
    static let host_stop_count: Int32 = 34
    static let window_attach_count: Int32 = 35
    static let window_detach_count: Int32 = 36
    static let window_focus_count: Int32 = 37
    static let surface_attach_count: Int32 = 38
    static let surface_change_count: Int32 = 39
    static let surface_detach_count: Int32 = 40
    static let ime_change_count: Int32 = 41
    static let asset_smoke_value: Int32 = 42
    static let asset_smoke_count: Int32 = 43
    static let runtime_attached: Int32 = 44
    static let runtime_started: Int32 = 45
    static let runtime_attach_count: Int32 = 46
    static let runtime_start_count: Int32 = 47
    static let runtime_frame_count: Int32 = 48
    static let runtime_drained_event_count: Int32 = 49
    static let runtime_stop_count: Int32 = 50
    static let runtime_detach_count: Int32 = 51
    static let runtime_last_frame_time_nanos: Int32 = 52
    static let runtime_last_event_hash: Int32 = 53
    static let render_attached: Int32 = 54
    static let render_started: Int32 = 55
    static let render_attempt_count: Int32 = 56
    static let timeline_matched: Int32 = 66
    static let published: Int32 = 69
    static let samples: Int32 = 70
    static let heldRevision: Int32 = 71
    static let heldSlots: Int32 = 72
    static let replacements: Int32 = 73
    static let frozen: Int32 = 74
    static let recovered: Int32 = 75
    static let completions: Int32 = 76
    static let reference_input: Int32 = 68
    static let settled_revision: Int32 = 67
    static let render_post_count: Int32 = 57
    static let render_failure_count: Int32 = 58
    static let render_status_code: Int32 = 59
    static let render_last_buffer_width: Int32 = 60
    static let render_last_buffer_height: Int32 = 61
    static let render_last_buffer_stride: Int32 = 62
    static let render_last_buffer_format: Int32 = 63
    static let render_last_lock_result: Int32 = 64
    static let render_last_post_result: Int32 = 65
}

extension AndroidHostCore {
    package func assetManager() -> UnsafeMutableRawPointer? {
        if !platform.configured {
            last_error = .context_null
            return nil
        }
        guard let manager = unsafe platform.asset_manager else {
            last_error = .asset_manager_failed
            return nil
        }
        last_error = .none
        return unsafe manager
    }

    @discardableResult
    package func recordAssetSmoke(_ value: Int32) -> Bool {
        runtime.asset_smoke_value = value
        runtime.asset_smoke_count &+= 1
        last_error = .none
        return true
    }

    package func drainEventQueueSmokeValue() -> Int32 {
        let value = events.drainSmokeValue()
        last_error = .none
        return value
    }

    package func runtimeSmokeValue() -> Int32 {
        last_error = .none
        return runtime.host.smokeValue()
    }

    package func runtimeVerificationValue() -> Int32 {
        last_error = .none
        return runtime.host.verificationValue()
    }

    package func renderSmokeValue() -> Int32 {
        last_error = .none
        return runtime.host.renderSmokeValue()
    }

    package func diagnosticValue(_ code: Int32) -> Int64 {
        last_error = .none
        let renderer = runtime.host.renderer
        switch code {
        case Diagnostic.platform_configured: return boolValue(platform.configured)
        case Diagnostic.host_started: return boolValue(frame_clock.started)
        case Diagnostic.window_attached: return boolValue(input.attached_to_window)
        case Diagnostic.window_focused: return boolValue(input.has_window_focus)
        case Diagnostic.surface_attached:
            return boolValue(unsafe surface.native_window != nil)
        case Diagnostic.surface_width: return intValue(surface.width)
        case Diagnostic.surface_height: return intValue(surface.height)
        case Diagnostic.surface_format: return intValue(surface.format)
        case Diagnostic.surface_generation: return u64Value(surface.generation)
        case Diagnostic.host_frame_count: return u64Value(frame_clock.frame_count)
        case Diagnostic.host_last_frame_time_nanos: return frame_clock.last_frame_time_nanos
        case Diagnostic.view_width: return intValue(input.view_width)
        case Diagnostic.view_height: return intValue(input.view_height)
        case Diagnostic.density_milli: return intValue(scaleMilli(input.density))
        case Diagnostic.configuration_generation: return u64Value(input.configuration_generation)
        case Diagnostic.touch_event_count: return u64Value(input.touch_event_count)
        case Diagnostic.last_touch_action: return intValue(input.last_touch.action)
        case Diagnostic.last_touch_pointer_id: return intValue(input.last_touch.pointer_id)
        case Diagnostic.last_touch_pointer_count: return intValue(input.last_touch.pointer_count)
        case Diagnostic.last_touch_x_milli: return intValue(scaleMilli(input.last_touch.x))
        case Diagnostic.last_touch_y_milli: return intValue(scaleMilli(input.last_touch.y))
        case Diagnostic.last_touch_pressure_milli:
            return intValue(scaleMilli(input.last_touch.pressure))
        case Diagnostic.last_touch_time_nanos: return input.last_touch.event_time_nanos
        case Diagnostic.key_event_count: return u64Value(input.key_event_count)
        case Diagnostic.last_key_action: return intValue(input.last_key.action)
        case Diagnostic.last_key_code: return intValue(input.last_key.key_code)
        case Diagnostic.last_key_repeat_count: return intValue(input.last_key.repeat_count)
        case Diagnostic.last_key_meta_state: return intValue(input.last_key.meta_state)
        case Diagnostic.last_key_time_nanos: return input.last_key.event_time_nanos
        case Diagnostic.ime_active: return boolValue(input.ime_active)
        case Diagnostic.queued_event_count: return intValue(Int32(events.queuedCount()))
        case Diagnostic.dropped_event_count: return u64Value(events.droppedCount())
        case Diagnostic.host_start_count: return u64Value(lifecycle.start_count)
        case Diagnostic.host_stop_count: return u64Value(lifecycle.stop_count)
        case Diagnostic.window_attach_count: return u64Value(lifecycle.window_attach_count)
        case Diagnostic.window_detach_count: return u64Value(lifecycle.window_detach_count)
        case Diagnostic.window_focus_count: return u64Value(lifecycle.window_focus_count)
        case Diagnostic.surface_attach_count: return u64Value(lifecycle.surface_attach_count)
        case Diagnostic.surface_change_count: return u64Value(lifecycle.surface_change_count)
        case Diagnostic.surface_detach_count: return u64Value(lifecycle.surface_detach_count)
        case Diagnostic.ime_change_count: return u64Value(lifecycle.ime_change_count)
        case Diagnostic.asset_smoke_value: return intValue(runtime.asset_smoke_value)
        case Diagnostic.asset_smoke_count: return u64Value(runtime.asset_smoke_count)
        case Diagnostic.runtime_attached: return boolValue(runtime.host.attached)
        case Diagnostic.runtime_started: return boolValue(runtime.host.started)
        case Diagnostic.runtime_attach_count: return u64Value(runtime.host.attach_count)
        case Diagnostic.runtime_start_count: return u64Value(runtime.host.start_count)
        case Diagnostic.runtime_frame_count: return u64Value(runtime.host.frame_count)
        case Diagnostic.runtime_drained_event_count:
            return u64Value(runtime.host.drained_event_count)
        case Diagnostic.runtime_stop_count: return u64Value(runtime.host.stop_count)
        case Diagnostic.runtime_detach_count: return u64Value(runtime.host.detach_count)
        case Diagnostic.runtime_last_frame_time_nanos: return runtime.host.last_frame_time_nanos
        case Diagnostic.runtime_last_event_hash:
            return intValue(Int32(bitPattern: runtime.host.last_event_hash))
        case Diagnostic.render_attached: return boolValue(renderer.attached)
        case Diagnostic.render_started: return boolValue(renderer.started)
        case Diagnostic.render_attempt_count: return u64Value(renderer.render_attempt_count)
        case Diagnostic.timeline_matched: return renderer.channel.report.matched ? 1 : 0
        case Diagnostic.published: return u64Value(renderer.channel.report.published)
        case Diagnostic.samples: return u64Value(renderer.channel.report.samples)
        case Diagnostic.heldRevision: return u64Value(renderer.channel.report.heldRevision)
        case Diagnostic.heldSlots: return Int64(renderer.channel.report.heldSlots)
        case Diagnostic.replacements: return u64Value(renderer.channel.report.replacements)
        case Diagnostic.frozen: return boolValue(renderer.channel.report.frozen)
        case Diagnostic.recovered: return u64Value(renderer.channel.report.recovered)
        case Diagnostic.completions: return u64Value(renderer.referenceCompletions)
        case Diagnostic.reference_input: return renderer.referenceInput
        case Diagnostic.settled_revision: return u64Value(renderer.channel.report.settled ?? 0)
        case Diagnostic.render_post_count: return u64Value(renderer.render_post_count)
        case Diagnostic.render_failure_count: return u64Value(renderer.render_failure_count)
        case Diagnostic.render_status_code: return intValue(renderer.last_render_status.rawValue)
        case Diagnostic.render_last_buffer_width: return intValue(renderer.last_buffer_width)
        case Diagnostic.render_last_buffer_height: return intValue(renderer.last_buffer_height)
        case Diagnostic.render_last_buffer_stride: return intValue(renderer.last_buffer_stride)
        case Diagnostic.render_last_buffer_format: return intValue(renderer.last_buffer_format)
        case Diagnostic.render_last_lock_result: return intValue(renderer.last_lock_result)
        case Diagnostic.render_last_post_result: return intValue(renderer.last_post_result)
        default: return -1
        }
    }

    // MARK: - Diagnostic value coercions

    private func boolValue(_ value: Bool) -> Int64 { value ? 1 : 0 }
    private func intValue(_ value: Int32) -> Int64 { Int64(value) }
    private func u64Value(_ value: UInt64) -> Int64 { Int64(bitPattern: value) }
    private func scaleMilli(_ value: Float) -> Int32 { Int32(value * 1000.0) }
}

extension AndroidRuntimeHost {
    func smokeValue() -> Int32 {
        var hash: UInt32 = 2_166_136_261
        hash = nucMix(hash, attached ? 1 : 0)
        hash = nucMix(hash, started ? 1 : 0)
        hash = nucMixU64(hash, attach_count)
        hash = nucMixU64(hash, start_count)
        hash = nucMixU64(hash, frame_count)
        hash = nucMixU64(hash, drained_event_count)
        hash = nucMixU64(hash, stop_count)
        hash = nucMixU64(hash, detach_count)
        hash = nucMixU64(hash, snapshot.surface_generation)
        hash = nucMix(hash, snapshot.queued_events)
        hash = nucMix(hash, last_event_hash)
        hash = nucMix(hash, UInt32(bitPattern: renderer.smokeValue()))
        return Int32(hash & 0x7fff_ffff)
    }

    func verificationValue() -> Int32 {
        var hash: UInt32 = 2_166_136_261
        hash = nucMix(hash, snapshot.platform_configured ? 1 : 0)
        hash = nucMix(hash, snapshot.asset_provider_available ? 1 : 0)
        hash = nucMix(hash, renderer.surface_available_at_attach ? 1 : 0)
        hash = nucMixU64(hash, attach_count)
        hash = nucMixU64(hash, frame_count)
        hash = nucMixU64(hash, drained_event_count)
        hash = nucMix(hash, last_event_hash)
        hash = nucMix(hash, UInt32(bitPattern: renderer.smokeValue()))
        return Int32(hash & 0x7fff_ffff)
    }

    func renderSmokeValue() -> Int32 {
        return renderer.smokeValue()
    }
}

extension AndroidRenderer {
    func smokeValue() -> Int32 {
        var hash: UInt32 = 2_166_136_261
        hash = nucMix(hash, attached ? 1 : 0)
        hash = nucMix(hash, started ? 1 : 0)
        hash = nucMix(hash, surface_available_at_attach ? 1 : 0)
        hash = nucMix(hash, asset_provider_available_at_attach ? 1 : 0)
        hash = nucMix(hash, UInt32(bitPattern: surface.width))
        hash = nucMix(hash, UInt32(bitPattern: surface.height))
        hash = nucMixU64(hash, surface.generation)
        hash = nucMixU64(hash, frame_count)
        hash = nucMixU64(hash, drained_event_count)
        hash = nucMix(hash, last_event_hash)
        hash = nucMixU64(hash, render_attempt_count)
        hash = nucMixU64(hash, render_post_count)
        hash = nucMixU64(hash, render_failure_count)
        hash = nucMix(hash, UInt32(bitPattern: last_render_status.rawValue))
        hash = nucMix(hash, UInt32(bitPattern: last_buffer_width))
        hash = nucMix(hash, UInt32(bitPattern: last_buffer_height))
        return Int32(hash & 0x7fff_ffff)
    }
}

extension DrainStats {
    func smokeValue() -> Int32 {
        var value = nucMix(hash, count)
        value = nucMixU64(value, dropped_count)
        return Int32(value & 0x7fff_ffff)
    }
}

extension AndroidEventQueue {
    mutating func drainSmokeValue() -> Int32 {
        return drainStats().smokeValue()
    }
}
