package cloud.bitmeadow.android

import android.content.Context
import android.os.Looper
import android.os.MessageQueue
import android.os.ParcelFileDescriptor
import android.system.Os
import android.view.KeyEvent

private object Codes {
    const val DIAGNOSTIC_PLATFORM_CONFIGURED: Int = 1
    const val DIAGNOSTIC_HOST_STARTED: Int = 2
    const val DIAGNOSTIC_WINDOW_ATTACHED: Int = 3
    const val DIAGNOSTIC_WINDOW_FOCUSED: Int = 4
    const val DIAGNOSTIC_SURFACE_ATTACHED: Int = 5
    const val DIAGNOSTIC_SURFACE_WIDTH: Int = 6
    const val DIAGNOSTIC_SURFACE_HEIGHT: Int = 7
    const val DIAGNOSTIC_SURFACE_FORMAT: Int = 8
    const val DIAGNOSTIC_SURFACE_GENERATION: Int = 9
    const val DIAGNOSTIC_HOST_FRAME_COUNT: Int = 10
    const val DIAGNOSTIC_HOST_LAST_FRAME_TIME_NANOS: Int = 11
    const val DIAGNOSTIC_VIEW_WIDTH: Int = 12
    const val DIAGNOSTIC_VIEW_HEIGHT: Int = 13
    const val DIAGNOSTIC_DENSITY_MILLI: Int = 14
    const val DIAGNOSTIC_CONFIGURATION_GENERATION: Int = 15
    const val DIAGNOSTIC_TOUCH_EVENT_COUNT: Int = 16
    const val DIAGNOSTIC_LAST_TOUCH_ACTION: Int = 17
    const val DIAGNOSTIC_LAST_TOUCH_POINTER_ID: Int = 18
    const val DIAGNOSTIC_LAST_TOUCH_POINTER_COUNT: Int = 19
    const val DIAGNOSTIC_LAST_TOUCH_X_MILLI: Int = 20
    const val DIAGNOSTIC_LAST_TOUCH_Y_MILLI: Int = 21
    const val DIAGNOSTIC_LAST_TOUCH_PRESSURE_MILLI: Int = 22
    const val DIAGNOSTIC_LAST_TOUCH_TIME_NANOS: Int = 23
    const val DIAGNOSTIC_KEY_EVENT_COUNT: Int = 24
    const val DIAGNOSTIC_LAST_KEY_ACTION: Int = 25
    const val DIAGNOSTIC_LAST_KEY_CODE: Int = 26
    const val DIAGNOSTIC_LAST_KEY_REPEAT_COUNT: Int = 27
    const val DIAGNOSTIC_LAST_KEY_META_STATE: Int = 28
    const val DIAGNOSTIC_LAST_KEY_TIME_NANOS: Int = 29
    const val DIAGNOSTIC_IME_ACTIVE: Int = 30
    const val DIAGNOSTIC_QUEUED_EVENT_COUNT: Int = 31
    const val DIAGNOSTIC_DROPPED_EVENT_COUNT: Int = 32
    const val DIAGNOSTIC_HOST_START_COUNT: Int = 33
    const val DIAGNOSTIC_HOST_STOP_COUNT: Int = 34
    const val DIAGNOSTIC_WINDOW_ATTACH_COUNT: Int = 35
    const val DIAGNOSTIC_WINDOW_DETACH_COUNT: Int = 36
    const val DIAGNOSTIC_WINDOW_FOCUS_COUNT: Int = 37
    const val DIAGNOSTIC_SURFACE_ATTACH_COUNT: Int = 38
    const val DIAGNOSTIC_SURFACE_CHANGE_COUNT: Int = 39
    const val DIAGNOSTIC_SURFACE_DETACH_COUNT: Int = 40
    const val DIAGNOSTIC_IME_CHANGE_COUNT: Int = 41
    const val DIAGNOSTIC_ASSET_SMOKE_VALUE: Int = 42
    const val DIAGNOSTIC_ASSET_SMOKE_COUNT: Int = 43
    const val DIAGNOSTIC_RUNTIME_ATTACHED: Int = 44
    const val DIAGNOSTIC_RUNTIME_STARTED: Int = 45
    const val DIAGNOSTIC_RUNTIME_ATTACH_COUNT: Int = 46
    const val DIAGNOSTIC_RUNTIME_START_COUNT: Int = 47
    const val DIAGNOSTIC_RUNTIME_FRAME_COUNT: Int = 48
    const val DIAGNOSTIC_RUNTIME_DRAINED_EVENT_COUNT: Int = 49
    const val DIAGNOSTIC_RUNTIME_STOP_COUNT: Int = 50
    const val DIAGNOSTIC_RUNTIME_DETACH_COUNT: Int = 51
    const val DIAGNOSTIC_RUNTIME_LAST_FRAME_TIME_NANOS: Int = 52
    const val DIAGNOSTIC_RUNTIME_LAST_EVENT_HASH: Int = 53
    const val DIAGNOSTIC_RENDER_ATTACHED: Int = 54
    const val DIAGNOSTIC_RENDER_STARTED: Int = 55
    const val DIAGNOSTIC_RENDER_ATTEMPT_COUNT: Int = 56
    const val DIAGNOSTIC_RENDER_POST_COUNT: Int = 57
    const val DIAGNOSTIC_RENDER_FAILURE_COUNT: Int = 58
    const val DIAGNOSTIC_RENDER_STATUS_CODE: Int = 59
    const val DIAGNOSTIC_RENDER_LAST_BUFFER_WIDTH: Int = 60
    const val DIAGNOSTIC_RENDER_LAST_BUFFER_HEIGHT: Int = 61
    const val DIAGNOSTIC_RENDER_LAST_BUFFER_STRIDE: Int = 62
    const val DIAGNOSTIC_RENDER_LAST_BUFFER_FORMAT: Int = 63
    const val DIAGNOSTIC_RENDER_LAST_LOCK_RESULT: Int = 64
    /** The UI and renderer consumed the same preferred frame timeline. */
    const val DIAGNOSTIC_TIMELINE_MATCHED: Int = 66
    internal const val DIAGNOSTIC_PUBLISHED: Int = 69
    internal const val DIAGNOSTIC_SAMPLES: Int = 70
    internal const val DIAGNOSTIC_HELD_REVISION: Int = 71
    internal const val DIAGNOSTIC_HELD_SLOTS: Int = 72
    internal const val DIAGNOSTIC_REPLACEMENTS: Int = 73
    internal const val DIAGNOSTIC_FROZEN: Int = 74
    internal const val DIAGNOSTIC_RECOVERED: Int = 75
    internal const val DIAGNOSTIC_COMPLETIONS: Int = 76
    internal const val DIAGNOSTIC_REFERENCE_INPUT: Int = 68
    internal const val DIAGNOSTIC_SETTLED_REVISION: Int = 67
    const val DIAGNOSTIC_RENDER_LAST_POST_RESULT: Int = 65
}

/** Controls used only by the two-app qualification assembly. */
class QualificationHost(context: Context) : BitmeadowHost(context) {
    private var referenceSignal: ParcelFileDescriptor? = null

    override fun close() {
        checkOwnerThread()
        if (isClosed()) return
        referenceSignal?.let {
            Looper.getMainLooper().queue.removeOnFileDescriptorEventListener(it.fileDescriptor)
            it.close()
        }
        referenceSignal = null
        onSurfaceLoss = null
        super.close()
    }

    fun assetSmokeValue(assetPath: String): Int {
        checkOpen()
        val value = host.assetSmokeValue(assetPath)
        if (value < 0) {
            throw BitmeadowException("native asset smoke", host.lastErrorCode())
        }
        return value
    }

    fun eventQueueSmokeValue(): Int {
        checkOpen()
        val value = host.eventQueueSmokeValue()
        if (value < 0) {
            throw BitmeadowException("native event queue smoke", host.lastErrorCode())
        }
        return value
    }

    /** The independent qualification barriers. Release with NONE. */
    enum class Stall(internal val code: Int) {
        /** Allow all owners to proceed. */
        NONE(0),
        /** Withhold UI delivery after publication of the sky transition. */
        UI(1),
        /** Keep the selected revision before recording. */
        RECORDING(2),
        /** Keep new submissions in their frame slots. */
        RETIREMENT(3),
    }

    private var testingUI = false
    internal fun withholdingUI() = testingUI && diagnosticBoolean(Codes.DIAGNOSTIC_FROZEN)

    internal fun referenceStall(stage: Stall) {
        checkOpen()
        requireNative(host.referenceStall(stage.code), "reference stall")
        testingUI = stage == Stall.UI
    }

    private var onSurfaceLoss: (() -> Unit)? = null

    /** Stages of the reference frame that can be interrupted by surface loss. */
    enum class ReferenceHold(internal val code: Int) {
        /** The owner has taken the immutable frame request. */
        QUEUED(0),
        /** The acquire wait and submission fence are registered. */
        SUBMITTED(1),
        /** The presentation has been offered and the device still owns its retirement. */
        PRESENTED(2),
    }

    /** Revoke the reference surface while its render owner holds the next draw. */
    fun armSurfaceLoss(stage: ReferenceHold, revoke: () -> Unit) {
        checkOpen()
        check(onSurfaceLoss == null && host.armSurfaceLoss(stage.code))
        onSurfaceLoss = revoke
    }

    /** Select a linked application once before attaching a surface, optionally requiring the packaged Vulkan validation layer. */
    fun selectApplication(name: String, validation: Boolean) {
        checkOpen()
        val source = host.selectApplication(name, validation)
        check(source >= 0) { "Unknown, duplicate or late application selection: $name" }
        val signal = ParcelFileDescriptor.fromFd(source)
        referenceSignal = signal
        val input = MessageQueue.OnFileDescriptorEventListener.EVENT_INPUT
        Looper.getMainLooper().queue.addOnFileDescriptorEventListener(signal.fileDescriptor, input) { fd, events ->
            if (isClosed() || events and input == 0) return@addOnFileDescriptorEventListener 0
            Os.read(fd, ByteArray(8), 0, 8)
            if (host.referenceHeld()) {
                val revoke = onSurfaceLoss
                if (revoke != null) {
                    onSurfaceLoss = null
                    revoke()
                    return@addOnFileDescriptorEventListener if (isClosed()) 0 else input
                }
                val before = diagnostics().keyEventCount
                keyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_A))
                keyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_A))
                check(diagnostics().keyEventCount == before + 2)
                requireNative(host.releaseReferenceFrame(), "release reference frame")
            }
            input
        }
    }

    fun runtimeSmokeValue(): Int {
        checkOpen()
        val value = host.runtimeSmokeValue()
        if (value < 0) {
            throw BitmeadowException("native runtime smoke", host.lastErrorCode())
        }
        return value
    }

    fun runtimeVerificationValue(): Int {
        checkOpen()
        val value = host.runtimeVerificationValue()
        if (value < 0) {
            throw BitmeadowException("native runtime verification", host.lastErrorCode())
        }
        return value
    }

    fun renderSmokeValue(): Int {
        checkOpen()
        val value = host.renderSmokeValue()
        if (value < 0) {
            throw BitmeadowException("native render smoke", host.lastErrorCode())
        }
        return value
    }

    fun diagnostics(): Diagnostics {
        checkOpen()
        return Diagnostics.from(this)
    }

    private fun diagnosticValue(code: Int): Long {
        checkOpen()
        return host.diagnosticValue(code)
    }

    private fun diagnosticBoolean(code: Int): Boolean = diagnosticValue(code) != 0L

    private fun diagnosticInt(code: Int): Int = diagnosticValue(code).toInt()

    class Diagnostics private constructor(host: QualificationHost) {
        @JvmField val platformConfigured: Boolean = host.diagnosticBoolean(Codes.DIAGNOSTIC_PLATFORM_CONFIGURED)
        @JvmField val hostStarted: Boolean = host.diagnosticBoolean(Codes.DIAGNOSTIC_HOST_STARTED)
        @JvmField val windowAttached: Boolean = host.diagnosticBoolean(Codes.DIAGNOSTIC_WINDOW_ATTACHED)
        @JvmField val windowFocused: Boolean = host.diagnosticBoolean(Codes.DIAGNOSTIC_WINDOW_FOCUSED)
        @JvmField val surfaceAttached: Boolean = host.diagnosticBoolean(Codes.DIAGNOSTIC_SURFACE_ATTACHED)
        @JvmField val surfaceWidth: Int = host.diagnosticInt(Codes.DIAGNOSTIC_SURFACE_WIDTH)
        @JvmField val surfaceHeight: Int = host.diagnosticInt(Codes.DIAGNOSTIC_SURFACE_HEIGHT)
        @JvmField val surfaceFormat: Int = host.diagnosticInt(Codes.DIAGNOSTIC_SURFACE_FORMAT)
        @JvmField val surfaceGeneration: Long = host.diagnosticValue(Codes.DIAGNOSTIC_SURFACE_GENERATION)
        @JvmField val hostFrameCount: Long = host.diagnosticValue(Codes.DIAGNOSTIC_HOST_FRAME_COUNT)
        @JvmField val hostLastFrameTimeNanos: Long = host.diagnosticValue(Codes.DIAGNOSTIC_HOST_LAST_FRAME_TIME_NANOS)
        @JvmField val viewWidth: Int = host.diagnosticInt(Codes.DIAGNOSTIC_VIEW_WIDTH)
        @JvmField val viewHeight: Int = host.diagnosticInt(Codes.DIAGNOSTIC_VIEW_HEIGHT)
        @JvmField val densityMilli: Int = host.diagnosticInt(Codes.DIAGNOSTIC_DENSITY_MILLI)
        @JvmField val configurationGeneration: Long = host.diagnosticValue(Codes.DIAGNOSTIC_CONFIGURATION_GENERATION)
        @JvmField val touchEventCount: Long = host.diagnosticValue(Codes.DIAGNOSTIC_TOUCH_EVENT_COUNT)
        @JvmField val lastTouchAction: Int = host.diagnosticInt(Codes.DIAGNOSTIC_LAST_TOUCH_ACTION)
        @JvmField val lastTouchPointerId: Int = host.diagnosticInt(Codes.DIAGNOSTIC_LAST_TOUCH_POINTER_ID)
        @JvmField val lastTouchPointerCount: Int = host.diagnosticInt(Codes.DIAGNOSTIC_LAST_TOUCH_POINTER_COUNT)
        @JvmField val lastTouchXMilli: Int = host.diagnosticInt(Codes.DIAGNOSTIC_LAST_TOUCH_X_MILLI)
        @JvmField val lastTouchYMilli: Int = host.diagnosticInt(Codes.DIAGNOSTIC_LAST_TOUCH_Y_MILLI)
        @JvmField val lastTouchPressureMilli: Int = host.diagnosticInt(Codes.DIAGNOSTIC_LAST_TOUCH_PRESSURE_MILLI)
        @JvmField val lastTouchTimeNanos: Long = host.diagnosticValue(Codes.DIAGNOSTIC_LAST_TOUCH_TIME_NANOS)
        @JvmField val keyEventCount: Long = host.diagnosticValue(Codes.DIAGNOSTIC_KEY_EVENT_COUNT)
        @JvmField val lastKeyAction: Int = host.diagnosticInt(Codes.DIAGNOSTIC_LAST_KEY_ACTION)
        @JvmField val lastKeyCode: Int = host.diagnosticInt(Codes.DIAGNOSTIC_LAST_KEY_CODE)
        @JvmField val lastKeyRepeatCount: Int = host.diagnosticInt(Codes.DIAGNOSTIC_LAST_KEY_REPEAT_COUNT)
        @JvmField val lastKeyMetaState: Int = host.diagnosticInt(Codes.DIAGNOSTIC_LAST_KEY_META_STATE)
        @JvmField val lastKeyTimeNanos: Long = host.diagnosticValue(Codes.DIAGNOSTIC_LAST_KEY_TIME_NANOS)
        @JvmField val imeActive: Boolean = host.diagnosticBoolean(Codes.DIAGNOSTIC_IME_ACTIVE)
        @JvmField val queuedEventCount: Int = host.diagnosticInt(Codes.DIAGNOSTIC_QUEUED_EVENT_COUNT)
        @JvmField val droppedEventCount: Long = host.diagnosticValue(Codes.DIAGNOSTIC_DROPPED_EVENT_COUNT)
        @JvmField val hostStartCount: Long = host.diagnosticValue(Codes.DIAGNOSTIC_HOST_START_COUNT)
        @JvmField val hostStopCount: Long = host.diagnosticValue(Codes.DIAGNOSTIC_HOST_STOP_COUNT)
        @JvmField val windowAttachCount: Long = host.diagnosticValue(Codes.DIAGNOSTIC_WINDOW_ATTACH_COUNT)
        @JvmField val windowDetachCount: Long = host.diagnosticValue(Codes.DIAGNOSTIC_WINDOW_DETACH_COUNT)
        @JvmField val windowFocusCount: Long = host.diagnosticValue(Codes.DIAGNOSTIC_WINDOW_FOCUS_COUNT)
        @JvmField val surfaceAttachCount: Long = host.diagnosticValue(Codes.DIAGNOSTIC_SURFACE_ATTACH_COUNT)
        @JvmField val surfaceChangeCount: Long = host.diagnosticValue(Codes.DIAGNOSTIC_SURFACE_CHANGE_COUNT)
        @JvmField val surfaceDetachCount: Long = host.diagnosticValue(Codes.DIAGNOSTIC_SURFACE_DETACH_COUNT)
        @JvmField val imeChangeCount: Long = host.diagnosticValue(Codes.DIAGNOSTIC_IME_CHANGE_COUNT)
        @JvmField val assetSmokeValue: Int = host.diagnosticInt(Codes.DIAGNOSTIC_ASSET_SMOKE_VALUE)
        @JvmField val assetSmokeCount: Long = host.diagnosticValue(Codes.DIAGNOSTIC_ASSET_SMOKE_COUNT)
        @JvmField val runtimeAttached: Boolean = host.diagnosticBoolean(Codes.DIAGNOSTIC_RUNTIME_ATTACHED)
        @JvmField val runtimeStarted: Boolean = host.diagnosticBoolean(Codes.DIAGNOSTIC_RUNTIME_STARTED)
        @JvmField val runtimeAttachCount: Long = host.diagnosticValue(Codes.DIAGNOSTIC_RUNTIME_ATTACH_COUNT)
        @JvmField val runtimeStartCount: Long = host.diagnosticValue(Codes.DIAGNOSTIC_RUNTIME_START_COUNT)
        @JvmField val runtimeFrameCount: Long = host.diagnosticValue(Codes.DIAGNOSTIC_RUNTIME_FRAME_COUNT)
        @JvmField val runtimeDrainedEventCount: Long = host.diagnosticValue(Codes.DIAGNOSTIC_RUNTIME_DRAINED_EVENT_COUNT)
        @JvmField val runtimeStopCount: Long = host.diagnosticValue(Codes.DIAGNOSTIC_RUNTIME_STOP_COUNT)
        @JvmField val runtimeDetachCount: Long = host.diagnosticValue(Codes.DIAGNOSTIC_RUNTIME_DETACH_COUNT)
        @JvmField val runtimeLastFrameTimeNanos: Long = host.diagnosticValue(Codes.DIAGNOSTIC_RUNTIME_LAST_FRAME_TIME_NANOS)
        @JvmField val runtimeLastEventHash: Int = host.diagnosticInt(Codes.DIAGNOSTIC_RUNTIME_LAST_EVENT_HASH)
        @JvmField val renderAttached: Boolean = host.diagnosticBoolean(Codes.DIAGNOSTIC_RENDER_ATTACHED)
        @JvmField val renderStarted: Boolean = host.diagnosticBoolean(Codes.DIAGNOSTIC_RENDER_STARTED)
        @JvmField val renderAttemptCount: Long = host.diagnosticValue(Codes.DIAGNOSTIC_RENDER_ATTEMPT_COUNT)
        /** Both owners received identical presentation, deadline and interval values. */
        @JvmField val timelineMatched = host.diagnosticBoolean(Codes.DIAGNOSTIC_TIMELINE_MATCHED)
        @JvmField val renderPostCount: Long = host.diagnosticValue(Codes.DIAGNOSTIC_RENDER_POST_COUNT)
        @JvmField val renderFailureCount: Long = host.diagnosticValue(Codes.DIAGNOSTIC_RENDER_FAILURE_COUNT)
        private val published = host.diagnosticValue(Codes.DIAGNOSTIC_PUBLISHED)
        private val samples = host.diagnosticValue(Codes.DIAGNOSTIC_SAMPLES)
        private val heldRevision = host.diagnosticValue(Codes.DIAGNOSTIC_HELD_REVISION)
        private val heldSlots = host.diagnosticValue(Codes.DIAGNOSTIC_HELD_SLOTS)
        private val replacements = host.diagnosticValue(Codes.DIAGNOSTIC_REPLACEMENTS)
        private val frozen = host.diagnosticValue(Codes.DIAGNOSTIC_FROZEN)
        private val recovered = host.diagnosticValue(Codes.DIAGNOSTIC_RECOVERED)
        private val completions = host.diagnosticValue(Codes.DIAGNOSTIC_COMPLETIONS)
        private val referenceInput = host.diagnosticValue(Codes.DIAGNOSTIC_REFERENCE_INPUT)
        private val settledRevision = host.diagnosticValue(Codes.DIAGNOSTIC_SETTLED_REVISION)
        @JvmField val renderStatusCode: Int = host.diagnosticInt(Codes.DIAGNOSTIC_RENDER_STATUS_CODE)
        @JvmField val renderLastBufferWidth: Int = host.diagnosticInt(Codes.DIAGNOSTIC_RENDER_LAST_BUFFER_WIDTH)
        @JvmField val renderLastBufferHeight: Int = host.diagnosticInt(Codes.DIAGNOSTIC_RENDER_LAST_BUFFER_HEIGHT)
        @JvmField val renderLastBufferStride: Int = host.diagnosticInt(Codes.DIAGNOSTIC_RENDER_LAST_BUFFER_STRIDE)
        @JvmField val renderLastBufferFormat: Int = host.diagnosticInt(Codes.DIAGNOSTIC_RENDER_LAST_BUFFER_FORMAT)
        @JvmField val renderLastLockResult: Int = host.diagnosticInt(Codes.DIAGNOSTIC_RENDER_LAST_LOCK_RESULT)
        @JvmField val renderLastPostResult: Int = host.diagnosticInt(Codes.DIAGNOSTIC_RENDER_LAST_POST_RESULT)

        fun density(): Float = densityMilli / 1000.0f

        override fun toString(): String =
            "host{configured=$platformConfigured" +
                ",started=$hostStarted" +
                ",starts=$hostStartCount" +
                ",stops=$hostStopCount" +
                ",frames=$hostFrameCount" +
                "} window{attached=$windowAttached" +
                ",focus=$windowFocused" +
                ",attach=$windowAttachCount" +
                ",detach=$windowDetachCount" +
                ",focusChanges=$windowFocusCount" +
                "} surface{attached=$surfaceAttached" +
                ",size=${surfaceWidth}x$surfaceHeight" +
                ",format=$surfaceFormat" +
                ",generation=$surfaceGeneration" +
                ",attach=$surfaceAttachCount" +
                ",change=$surfaceChangeCount" +
                ",detach=$surfaceDetachCount" +
                "} config{view=${viewWidth}x$viewHeight" +
                ",density=${density()}" +
                ",generation=$configurationGeneration" +
                "} input{touches=$touchEventCount" +
                ",lastTouch=$lastTouchAction/$lastTouchPointerId" +
                "@$lastTouchXMilli,$lastTouchYMilli" +
                ",keys=$keyEventCount" +
                ",lastKey=$lastKeyAction/$lastKeyCode" +
                ",ime=$imeActive" +
                "} events{queued=$queuedEventCount" +
                ",dropped=$droppedEventCount" +
                "} runtime{attached=$runtimeAttached" +
                ",started=$runtimeStarted" +
                ",attach=$runtimeAttachCount" +
                ",start=$runtimeStartCount" +
                ",frames=$runtimeFrameCount" +
                ",drained=$runtimeDrainedEventCount" +
                ",stop=$runtimeStopCount" +
                ",detach=$runtimeDetachCount" +
                "} render{attached=$renderAttached" +
                ",started=$renderStarted" +
                ",status=$renderStatusCode" +
                ",attempts=$renderAttemptCount" +
                ",matched=$timelineMatched,posted=$renderPostCount" +
                ",failures=$renderFailureCount" +
                ",revision=$settledRevision" +
                ",published=$published,samples=$samples,heldRevision=$heldRevision,heldSlots=$heldSlots" +
                ",superseded=$replacements,frozen=$frozen,recovered=$recovered,completions=$completions" +
                ",referenceInput=$referenceInput" +
                ",buffer=${renderLastBufferWidth}x$renderLastBufferHeight" +
                "/$renderLastBufferStride" +
                ",format=$renderLastBufferFormat" +
                ",lock=$renderLastLockResult" +
                ",post=$renderLastPostResult" +
                "}"

        companion object {
            internal fun from(host: QualificationHost): Diagnostics = Diagnostics(host)
        }
    }
}
