package dev.nucleus.android

import android.content.Context
import android.content.res.Configuration
import android.util.AttributeSet
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.SurfaceHolder
import android.view.SurfaceView

class NucleusView @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null,
    defStyleAttr: Int = 0,
) : SurfaceView(context, attrs, defStyleAttr),
    SurfaceHolder.Callback,
    AutoCloseable {
    private val host = NucleusHost(context)
    private val frameLoop = AndroidRenderLoop(host.hostId, ::doFrame)

    private var closed = false
    private var started = false
    private var windowAttached = false
    private var surfaceAttached = false
    private var runtimeAttached = false
    private var runtimeStarted = false

    init {
        holder.addCallback(this)
        isFocusable = true
        isFocusableInTouchMode = true
    }

    fun host(): NucleusHost = host

    fun isClosed(): Boolean = closed

    fun isStarted(): Boolean = started

    fun isSurfaceAttached(): Boolean = surfaceAttached

    fun isRuntimeStarted(): Boolean = runtimeStarted

    fun diagnostics(): NucleusHost.Diagnostics {
        checkOpen()
        return host.diagnostics()
    }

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

    fun setImeActive(active: Boolean) {
        checkOpen()
        host.imeStateChanged(active)
    }

    override fun close() {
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
        frameLoop.close()
        host.close()
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        if (closed) {
            return
        }
        windowAttached = true
        host.windowAttached()
        notifyConfiguration()
        updateFrameLoop()
    }

    override fun onDetachedFromWindow() {
        if (!closed && windowAttached) {
            frameLoop.configure(0)
            windowAttached = false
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

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        if (!closed) {
            notifyConfiguration()
        }
    }

    override fun onSizeChanged(width: Int, height: Int, oldWidth: Int, oldHeight: Int) {
        super.onSizeChanged(width, height, oldWidth, oldHeight)
        if (!closed) {
            notifyConfiguration()
        }
    }

    override fun surfaceCreated(holder: SurfaceHolder) {
        checkOpen()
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
        checkOpen()
        if (surfaceAttached) {
            host.surfaceChanged(format, width, height)
            host.configurationChanged(width, height, resources.displayMetrics.density)
            updateFrameLoop()
            frameLoop.requestFrame()
        }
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
        checkOpen()
        requestFocus()
        host.touchEvent(event)
        frameLoop.requestFrame()
        return true
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        checkOpen()
        host.keyEvent(event)
        frameLoop.requestFrame()
        return true
    }

    override fun onKeyUp(keyCode: Int, event: KeyEvent): Boolean {
        checkOpen()
        host.keyEvent(event)
        frameLoop.requestFrame()
        return true
    }

    private fun doFrame(target: AndroidFrameTarget) {
        if (closed || !runtimeStarted) return
        host.frame(target.vsyncNanos)
        host.runtimeFrame(target.presentationNanos, target.deadlineNanos, target.refreshIntervalNanos)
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
        check(!closed) { "NucleusView is closed" }
    }
}
