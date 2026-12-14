package dev.nucleus.android

import android.content.Context
import android.content.res.Configuration
import android.util.AttributeSet
import android.os.Looper
import android.os.MessageQueue
import android.os.ParcelFileDescriptor
import android.system.Os
import android.view.Choreographer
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
    private val frameLoop =
        AndroidFrameLoop(ChoreographerFrameScheduler(Choreographer.getInstance()), ::doFrame)

    private var closed = false
    private var started = false
    private var windowAttached = false
    private var surfaceAttached = false
    private var runtimeAttached = false
    private var runtimeStarted = false
    private var runtimeWake: ParcelFileDescriptor? = null
    private val wakeBuffer = ByteArray(8)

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
        frameLoop.setEligible(false)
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
        frameLoop.setEligible(false)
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
            frameLoop.setEligible(false)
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
            frameLoop.setEligible(false)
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
            frameLoop.requestFrame()
        }
    }

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        if (closed || !surfaceAttached) {
            return
        }
        frameLoop.setEligible(false)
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

    private fun doFrame(target: AndroidFrameTarget): Boolean {
        if (closed || !started || !surfaceAttached) {
            return false
        }
        host.frame(target.vsyncNanos)
        return host.runtimeFrame(target.presentationNanos, target.deadlineNanos, target.refreshIntervalNanos)
    }

    /** Arm a frame whenever render work finishes off the main thread. */
    private fun watchRuntimeWake() {
        if (runtimeWake != null) {
            return
        }
        val wake = host.runtimeWakeDescriptor()
        runtimeWake = wake
        Looper.getMainLooper().queue.addOnFileDescriptorEventListener(
            wake.fileDescriptor,
            MessageQueue.OnFileDescriptorEventListener.EVENT_INPUT,
        ) { descriptor, _ ->
            // Reading an eventfd resets its count.
            Os.read(descriptor, wakeBuffer, 0, wakeBuffer.size)
            frameLoop.requestFrame()
            MessageQueue.OnFileDescriptorEventListener.EVENT_INPUT
        }
    }

    private fun unwatchRuntimeWake() {
        val wake = runtimeWake ?: return
        runtimeWake = null
        Looper.getMainLooper().queue.removeOnFileDescriptorEventListener(wake.fileDescriptor)
        wake.close()
    }

    private fun updateFrameLoop() {
        frameLoop.setEligible(!closed && started && surfaceAttached && runtimeStarted)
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
        watchRuntimeWake()
        updateFrameLoop()
    }

    private fun stopRuntime() {
        unwatchRuntimeWake()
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
