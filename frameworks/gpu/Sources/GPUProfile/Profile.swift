// Profiling through Tracy. Every call reaches the Tracy bridge the rest of
// Bitmeadow traces through; the bridge compiles to empty functions unless the
// build defines TRACY_ENABLE (`-Xcc -DTRACY_ENABLE`), so profiling costs one
// call per event when it is off.
//
// - CPU zones: `Profile.zone("name") { … }`, or a `Profile.Zone` that ends when consumed.
// - Frame marks: `Profile.frameMark()` once per presented frame.
// - Plots: `Profile.plot("name", value)`; integer plots also reach system traces.
// - GPU zones: `GPUProfiler.submit` turns a backend's timestamps into Tracy GPU zones (GPU.swift).
//
// Connect the Tracy profiler (`tracy-profiler`, or `tracy-capture` to record headless).

internal import TracyBridge

public enum Profile {
    /// Whether this build carries the Tracy client.
    public static var isEnabled: Bool { swift_tracy_enabled() }

    /// A CPU zone: begins when created and ends when consumed (`end()`) or destroyed, so a zone
    /// left by a throw or an early return still closes.
    public struct Zone: ~Copyable {
        private let id: UInt32
        private let active: Int32

        public init(
            _ name: StaticString, function: StaticString = #function, file: StaticString = #fileID,
            line: UInt32 = #line
        ) {
            let context = unsafe withBytes(name) { n, nCount in
                unsafe withBytes(function) { f, fCount in
                    unsafe withBytes(file) { s, sCount in
                        unsafe swift_tracy_begin_zone(n, nCount, f, fCount, s, sCount, line, 0)
                    }
                }
            }
            (id, active) = (context.id, context.active)
        }

        /// Ends the zone now.
        public consuming func end() {}

        deinit {
            swift_tracy_end_zone(SwiftTracyZoneContext(id: id, active: active))
        }
    }

    /// Runs `body` inside a CPU zone named `name`.
    @inlinable @inline(__always)
    public static func zone<Result: ~Copyable, Failure: Error>(
        _ name: StaticString, function: StaticString = #function, file: StaticString = #fileID,
        line: UInt32 = #line, _ body: () throws(Failure) -> Result
    ) throws(Failure) -> Result {
        let zone = Zone(name, function: function, file: file, line: line)
        let result = try body()
        zone.end()
        return result
    }

    /// Marks the end of a presented frame.
    public static func frameMark() {
        swift_tracy_frame_mark()
    }

    /// Adds a real-valued sample to the plot `name` in Tracy. Tracy identifies a plot by its
    /// name's address, so the name is a static string. System traces carry integer counters
    /// only, so a real-valued plot reaches Tracy alone; plot a count or a duration in integer
    /// nanoseconds with ``plot(_:_:)-(_,Int64)`` to see it in a system trace too.
    public static func plot(_ name: StaticString, _ value: Double) {
        precondition(name.hasPointerRepresentation, "a plot name must be a string literal")
        // A string literal is immortal and NUL-terminated.
        unsafe swift_tracy_plot(
            UnsafeRawPointer(name.utf8Start).assumingMemoryBound(to: CChar.self), value)
    }

    /// Adds an integer sample to the plot `name`, in Tracy and, when the process records
    /// system-trace markers, as a counter in the system trace. The name is a static string.
    public static func plot(_ name: StaticString, _ value: Int64) {
        precondition(name.hasPointerRepresentation, "a plot name must be a string literal")
        // A string literal is immortal and NUL-terminated.
        unsafe swift_tracy_plot_int(
            UnsafeRawPointer(name.utf8Start).assumingMemoryBound(to: CChar.self), value)
    }

    /// Names the calling thread in the profiler.
    public static func setThreadName(_ name: String) {
        name.withCString { unsafe swift_tracy_set_thread_name($0, name.utf8.count) }
    }
}

/// A static string's immortal UTF-8 bytes, for the duration of `body`.
@unsafe private func withBytes<Result>(
    _ string: StaticString, _ body: (UnsafePointer<CChar>?, Int) -> Result
) -> Result {
    string.withUTF8Buffer { bytes in
        unsafe body(
            UnsafeRawPointer(bytes.baseAddress)?.assumingMemoryBound(to: CChar.self), bytes.count)
    }
}
