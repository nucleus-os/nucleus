package cloud.bitmeadow.android

import android.content.Context
import android.os.Build
import android.os.Looper
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.Surface
import java.io.File
import org.swift.swiftkit.core.ClosableSwiftArena
import org.swift.swiftkit.core.SwiftArena

/**
 * Lifecycle-owning wrapper over the native host.
 *
 * The host itself is the swift-java-generated [AndroidHost]; its native memory is
 * owned by a confined [SwiftArena] tied to this object and freed in [close] (which
 * runs the Swift `deinit`). The NDK-handle entry points (Surface / AssetManager)
 * go through [BitmeadowNative] using a monotonic opaque host ID. Only the ID crosses to
 * the render looper, which owns a separate arena.
 */
open class BitmeadowHost() : AutoCloseable {
    private val arena: ClosableSwiftArena
    internal val host: AndroidHost
    internal val hostId: Long
    private var closed = false

    init {
        checkOwnerThread()
        // Load libc++_shared / libbitmeadow-android (and, transitively, libSwiftJava)
        // before the first native call. The libraries share the Swift runtime.
        Bitmeadow.ensureLoaded()
        arena = SwiftArena.ofConfined()
        host = AndroidHost.init(arena)
        hostId = host.hostID()
        check(hostId != 0L) { "native host registration failed" }
    }

    constructor(context: Context) : this() {
        configure(context)
    }

    fun isClosed(): Boolean = closed

    fun start() {
        checkOpen()
        requireNative(host.start(), "native host start")
    }

    fun stop() {
        checkOpen()
        requireNative(host.stop(), "native host stop")
    }

    fun windowAttached() {
        checkOpen()
        requireNative(host.windowAttached(), "native window attach")
    }

    fun windowDetached() {
        checkOpen()
        requireNative(host.windowDetached(), "native window detach")
    }

    fun windowFocusChanged(hasFocus: Boolean) {
        checkOpen()
        requireNative(host.windowFocusChanged(hasFocus), "native window focus")
    }

    fun configure(context: Context) {
        checkOpen()
        val appContext = context.applicationContext ?: context
        val density = context.resources.displayMetrics.density
        requireNative(
            BitmeadowNative.configureHost(
                hostId,
                appContext.assets,
                pathOrEmpty(appContext.filesDir),
                pathOrEmpty(appContext.cacheDir),
                appContext.packageName,
                density,
                Build.VERSION.SDK_INT,
            ),
            "native host configure",
        )
    }

    internal fun windowInsets(insets: android.view.WindowInsets) {
        checkOpen()
        val bars = insets.getInsets(android.view.WindowInsets.Type.systemBars())
        val cutout = insets.getInsets(android.view.WindowInsets.Type.displayCutout())
        val ime = insets.getInsets(android.view.WindowInsets.Type.ime())
        requireNative(host.windowInsets(
            bars.top, bars.left, bars.bottom, bars.right,
            cutout.top, cutout.left, cutout.bottom, cutout.right,
            ime.top, ime.left, ime.bottom, ime.right,
        ), "native window insets")
    }

    fun configurationChanged(width: Int, height: Int, density: Float) {
        checkOpen()
        requireNative(host.configurationChanged(width, height, density), "native configuration change")
    }

    fun surfaceCreated(surface: Surface) {
        checkOpen()
        requireNative(BitmeadowNative.surfaceCreated(hostId, surface), "native surface attach")
    }

    fun surfaceChanged(format: Int, width: Int, height: Int) {
        checkOpen()
        requireNative(BitmeadowNative.surfaceChanged(hostId, format, width, height), "native surface change")
    }

    fun surfaceDestroyed() {
        checkOpen()
        requireNative(BitmeadowNative.surfaceDestroyed(hostId), "native surface detach")
    }

    fun frame(vsyncNanos: Long) {
        checkOpen()
        requireNative(host.frame(vsyncNanos), "native frame")
    }

    /** Release prepared content and decoded images that the application can make again. */
    fun trimMemory() {
        checkOpen()
        requireNative(host.trimMemory(), "native memory trim")
    }

    fun touchEvent(event: MotionEvent) {
        checkOpen()
        when (event.actionMasked) {
            MotionEvent.ACTION_MOVE -> {
                // Android batches the samples since the last frame. A flick's
                // speed is known only between them.
                for (sample in 0 until event.historySize) {
                    for (index in 0 until event.pointerCount) {
                        touchSample(
                            event, index,
                            event.getHistoricalX(index, sample), event.getHistoricalY(index, sample),
                            event.getHistoricalPressure(index, sample),
                            event.getHistoricalEventTime(sample),
                        )
                    }
                }
                touchAll(event)
            }
            MotionEvent.ACTION_CANCEL -> touchAll(event)
            else -> touchNow(event, event.actionIndex.coerceIn(0, event.pointerCount - 1))
        }
    }

    private fun touchAll(event: MotionEvent) {
        for (index in 0 until event.pointerCount) touchNow(event, index)
    }

    private fun touchNow(event: MotionEvent, index: Int) =
        touchSample(
            event, index, event.getX(index), event.getY(index), event.getPressure(index),
            event.eventTime,
        )

    private fun touchSample(
        event: MotionEvent, index: Int, x: Float, y: Float, pressure: Float, timeMillis: Long,
    ) {
        requireNative(
            host.touchEvent(
                event.actionMasked,
                event.getPointerId(index),
                event.pointerCount,
                event.getToolType(index),
                x,
                y,
                pressure,
                timeMillis * 1_000_000L,
            ),
            "native touch event",
        )
    }

    fun keyEvent(event: KeyEvent) {
        checkOpen()
        requireNative(
            host.keyEvent(
                event.action,
                event.keyCode,
                event.repeatCount,
                event.metaState,
                event.unicodeChar,
                event.eventTime * 1_000_000L,
            ),
            "native key event",
        )
    }

    internal fun editorID(): Long = if (closed) 0 else host.editorID()

    internal fun editText(editor: Long, text: String, composing: Boolean): Boolean =
        !closed && host.editText(editor, text, composing)

    fun imeStateChanged(active: Boolean) {
        checkOpen()
        requireNative(host.imeStateChanged(active), "native IME state")
    }

    fun runtimeAttach() {
        checkOpen()
        requireNative(host.runtimeAttach(), "native runtime attach")
    }

    fun runtimeStart() {
        checkOpen()
        requireNative(host.runtimeStart(), "native runtime start")
    }

    /** Deliver the UI half of a preferred frame timeline. */
    fun runtimeFrame(presentationNanos: Long, deadlineNanos: Long, refreshIntervalNanos: Long) {
        checkOpen()
        requireNative(
            host.runtimeFrame(presentationNanos, deadlineNanos, refreshIntervalNanos),
            "native runtime frame",
        )
    }

    internal fun renderGeneration(): Long {
        checkOpen()
        return host.renderGeneration()
    }

    /** Identify the live SurfaceView submission. Display confirmation requires a separate observation. */
    fun postedSurface(): String? {
        checkOpen()
        val generation = host.postedGeneration()
        return if (generation > 0) "$hostId/$generation" else null
    }

    fun runtimeStop() {
        checkOpen()
        requireNative(host.runtimeStop(), "native runtime stop")
    }

    fun runtimeDetach() {
        checkOpen()
        requireNative(host.runtimeDetach(), "native runtime detach")
    }

    fun renderStatusCode(): Int {
        checkOpen()
        val value = host.renderStatusCode()
        if (value < 0) {
            throw BitmeadowException("native render status", host.lastErrorCode())
        }
        return value
    }

    override fun close() {
        checkOwnerThread()
        if (closed) return
        requireNative(host.close(), "native host close")
        closed = true
        // Native close detaches renderer/surface state and unregisters the opaque
        // ID before arena finalization releases the Swift object.
        arena.close()
    }

    internal fun checkOpen() {
        checkOwnerThread()
        check(!closed) { "BitmeadowHost is closed" }
    }

    internal fun checkOwnerThread() {
        check(Looper.myLooper() === Looper.getMainLooper()) {
            "BitmeadowHost native calls require the Android main looper"
        }
    }

    internal fun requireNative(ok: Boolean, operation: String) {
        if (!ok) {
            throw BitmeadowException(operation, host.lastErrorCode())
        }
    }

    private fun pathOrEmpty(dir: File?): String = dir?.absolutePath ?: ""
}
