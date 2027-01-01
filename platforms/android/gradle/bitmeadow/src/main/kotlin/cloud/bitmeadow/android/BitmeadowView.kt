package cloud.bitmeadow.android

import android.content.ComponentCallbacks2
import android.content.Context
import android.content.res.Configuration
import android.util.AttributeSet
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.WindowInsets
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection

/** A surface and its application host. Close the view when its window is retired. */
open class BitmeadowView internal constructor(
    context: Context,
    attrs: AttributeSet?,
    defStyleAttr: Int,
    private val host: BitmeadowHost,
) : SurfaceView(context, attrs, defStyleAttr),
    SurfaceHolder.Callback2,
    AutoCloseable {
    /** Create a view with its own application and render looper. */
    @JvmOverloads
    constructor(context: Context, attrs: AttributeSet? = null, defStyleAttr: Int = 0) :
        this(context, attrs, defStyleAttr, BitmeadowHost(context))

    internal val frameLoop = AndroidRenderLoop(host.hostId, ::doFrame)

    private val editor = AndroidEditor(this, frameLoop::requestFrame)
    private val memoryCallbacks = object : ComponentCallbacks2 {
        override fun onTrimMemory(level: Int) {
            if (!closed) {
                host.trimMemory()
                frameLoop.requestFrame()
            }
        }

        override fun onConfigurationChanged(newConfig: Configuration) {}

        @Deprecated("Required by ComponentCallbacks and replaced by onTrimMemory")
        override fun onLowMemory() {}
    }
    private var closed = false
    private var started = false
    private var windowAttached = false
    private var surfaceAttached = false
    private var runtimeAttached = false
    private var runtimeStarted = false

    init {
        holder.addCallback(this)
        isFocusable = true
        // Bitmeadow paints focus on the active control. Android's default
        // non-touch highlight would tint the entire surface on refocus.
        setDefaultFocusHighlightEnabled(false)
        isFocusableInTouchMode = true
    }

    /** The host retained across surface replacement for this view. */
    open fun host(): BitmeadowHost = host

    fun isClosed(): Boolean = closed

    fun isStarted(): Boolean = started

    fun isSurfaceAttached(): Boolean = surfaceAttached

    fun isRuntimeStarted(): Boolean = runtimeStarted

    fun start() {
        checkOpen()
        if (started) {
            return
        }
        requestFocus()
        host.start()
        started = true
        maybeStartRuntime()
        updateFrameLoop()
    }

    fun stop() {
        if (closed || !started) {
            return
        }
        frameLoop.configure(0)
        stopRuntime()
        started = false
        host.stop()
    }

    override fun onCheckIsTextEditor(): Boolean = editor.active

    override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection? = editor.connect(outAttrs)

    override fun close() = close {}

    /** Close once and notify the UI looper after the render arena retires its last device. */
    fun close(onRetired: () -> Unit) {
        if (closed) {
            return
        }
        frameLoop.configure(0)
        stopRuntime()
        if (surfaceAttached) {
            surfaceAttached = false
            host.surfaceDestroyed()
        }
        if (started) {
            started = false
            host.stop()
        }
        if (windowAttached) {
            windowAttached = false
            host.windowDetached()
        }
        closed = true
        holder.removeCallback(this)
        frameLoop.close(onRetired)
        host.close()
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        if (closed) {
            return
        }
        windowAttached = true
        host.windowAttached()
        context.registerComponentCallbacks(memoryCallbacks)
        requestApplyInsets()
        if (hasWindowFocus()) host.windowFocusChanged(true)
        notifyConfiguration()
        updateFrameLoop()
    }

    override fun onDetachedFromWindow() {
        context.unregisterComponentCallbacks(memoryCallbacks)
        if (!closed && windowAttached) {
            frameLoop.configure(0)
            windowAttached = false
            editor.detach()
            host.windowDetached()
        }
        super.onDetachedFromWindow()
    }

    override fun onWindowFocusChanged(hasWindowFocus: Boolean) {
        super.onWindowFocusChanged(hasWindowFocus)
        if (!closed) {
            host.windowFocusChanged(hasWindowFocus)
        }
    }

    override fun onApplyWindowInsets(insets: WindowInsets): WindowInsets {
        if (!closed) {
            host.windowInsets(insets)
            frameLoop.requestFrame()
        }
        return super.onApplyWindowInsets(insets)
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        if (!closed) {
            requestApplyInsets()
            notifyConfiguration()
            updateFrameLoop()
        }
    }

    override fun onSizeChanged(width: Int, height: Int, oldWidth: Int, oldHeight: Int) {
        super.onSizeChanged(width, height, oldWidth, oldHeight)
        if (!closed) {
            notifyConfiguration()
        }
    }

    override fun surfaceCreated(holder: SurfaceHolder) {
        if (closed) return
        if (surfaceAttached) {
            frameLoop.configure(0)
            stopRuntime()
            host.surfaceDestroyed()
            surfaceAttached = false
        }
        host.surfaceCreated(holder.surface)
        surfaceAttached = true
        maybeStartRuntime()
        updateFrameLoop()
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
        if (closed) return
        if (surfaceAttached) {
            host.surfaceChanged(format, width, height)
            host.configurationChanged(width, height, resources.displayMetrics.density)
            updateFrameLoop()
            frameLoop.requestFrame()
        }
    }

    /** Request a frame for callers using the synchronous holder interface. */
    override fun surfaceRedrawNeeded(holder: SurfaceHolder) {
        if (!closed) frameLoop.requestFrame()
    }

    /** Keep Android's resize transaction open until the render owner finishes this generation. */
    override fun surfaceRedrawNeededAsync(holder: SurfaceHolder, drawingFinished: Runnable) {
        frameLoop.redraw(drawingFinished)
    }

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        if (closed || !surfaceAttached) {
            return
        }
        frameLoop.configure(0)
        stopRuntime()
        surfaceAttached = false
        host.surfaceDestroyed()
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (closed || !runtimeStarted) return false
        requestFocus()
        host.touchEvent(event)
        editor.refresh()
        frameLoop.requestFrame()
        return true
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        if (closed || !runtimeStarted) return false
        host.keyEvent(event)
        frameLoop.requestFrame()
        return true
    }

    override fun onKeyUp(keyCode: Int, event: KeyEvent): Boolean {
        if (closed || !runtimeStarted) return false
        host.keyEvent(event)
        frameLoop.requestFrame()
        return true
    }

    internal open fun afterFrame() {}

    private fun doFrame(target: AndroidFrameTarget) {
        if (closed || !runtimeStarted) return
        host.frame(target.vsyncNanos)
        host.runtimeFrame(target.presentationNanos, target.deadlineNanos, target.refreshIntervalNanos)
        afterFrame()
        editor.refresh()
    }

    private fun updateFrameLoop() {
        val active = !closed && started && surfaceAttached && runtimeStarted && windowAttached
        frameLoop.configure(if (active) host.renderGeneration() else 0L)
    }

    private fun maybeStartRuntime() {
        if (closed || !started || !surfaceAttached || runtimeStarted) {
            return
        }
        if (!runtimeAttached) {
            host.runtimeAttach()
            runtimeAttached = true
        }
        host.runtimeStart()
        runtimeStarted = true
        updateFrameLoop()
    }

    private fun stopRuntime() {
        if (runtimeStarted) {
            runtimeStarted = false
            editor.detach()
            host.runtimeStop()
        }
        if (runtimeAttached) {
            runtimeAttached = false
            host.runtimeDetach()
        }
    }

    private fun notifyConfiguration() {
        host.configurationChanged(width, height, resources.displayMetrics.density)
    }

    private fun checkOpen() {
        check(!closed) { "BitmeadowView is closed" }
    }
}
