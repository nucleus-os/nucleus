package cloud.bitmeadow.android

import android.view.Choreographer
import java.util.IdentityHashMap

/**
 * The presentation a frame targets, on the `CLOCK_MONOTONIC` base: the vsync
 * callback's preferred frame timeline. [refreshIntervalNanos] is zero when the
 * callback offered a single timeline.
 */
internal data class AndroidFrameTarget(
    val vsyncNanos: Long,
    val presentationNanos: Long,
    val deadlineNanos: Long,
    val refreshIntervalNanos: Long,
)

internal fun interface AndroidFrameCallback {
    fun doFrame(target: AndroidFrameTarget)
}

internal interface AndroidFrameScheduler {
    fun post(callback: AndroidFrameCallback)

    fun remove(callback: AndroidFrameCallback)
}

/** Posts vsync callbacks, which carry each frame's expected presentation and deadline. */
internal class ChoreographerFrameScheduler(
    private val choreographer: Choreographer,
) : AndroidFrameScheduler {
    private val frameworkCallbacks =
        IdentityHashMap<AndroidFrameCallback, Choreographer.VsyncCallback>()

    override fun post(callback: AndroidFrameCallback) {
        check(frameworkCallbacks[callback] == null) { "frame callback already posted" }
        val frameworkCallback =
            Choreographer.VsyncCallback { frameData ->
                frameworkCallbacks.remove(callback)
                callback.doFrame(target(frameData))
            }
        frameworkCallbacks[callback] = frameworkCallback
        choreographer.postVsyncCallback(frameworkCallback)
    }

    override fun remove(callback: AndroidFrameCallback) {
        val frameworkCallback = frameworkCallbacks.remove(callback) ?: return
        choreographer.removeVsyncCallback(frameworkCallback)
    }

    private fun target(frameData: Choreographer.FrameData): AndroidFrameTarget {
        val timelines = frameData.frameTimelines
        val preferred = frameData.preferredFrameTimeline
        // Consecutive timelines are one refresh apart.
        val refresh =
            if (timelines.size >= 2) {
                timelines[1].expectedPresentationTimeNanos - timelines[0].expectedPresentationTimeNanos
            } else {
                0L
            }
        return AndroidFrameTarget(
            vsyncNanos = frameData.frameTimeNanos,
            presentationNanos = preferred.expectedPresentationTimeNanos,
            deadlineNanos = preferred.deadlineNanos,
            refreshIntervalNanos = maxOf(refresh, 0L),
        )
    }
}

/**
 * Owns the one framework callback used by an Android presentation surface.
 *
 * Eligibility is the conjunction of host start, a live surface, and runtime
 * start. A callback is posted only while the surface is eligible and armed:
 * becoming eligible arms it and [requestFrame] arms it. Continuous frames
 * reserve the following vsync before rendering. Repeated requests cannot
 * post duplicates. The looper cancels the callback before it
 * retires the device. The UI independently revokes the surface generation.
 */
internal class AndroidFrameLoop(
    private val scheduler: AndroidFrameScheduler,
    private val deliver: (AndroidFrameTarget) -> Boolean,
) {
    private var eligible = false
    private var pending: AndroidFrameCallback? = null
    private var reserved: AndroidFrameCallback? = null

    fun setEligible(eligible: Boolean) {
        val becameEligible = eligible && !this.eligible
        this.eligible = eligible
        if (becameEligible) {
            postIfNeeded()
        } else if (!eligible) {
            removeIfPosted()
        }
    }

    /** Arm a frame at the next vsync. */
    fun requestFrame() {
        reserved = null
        postIfNeeded()
    }

    private fun postIfNeeded(continuing: Boolean = false) {
        if (!eligible || pending != null) return
        val callback = object : AndroidFrameCallback {
            override fun doFrame(target: AndroidFrameTarget) {
                if (pending !== this) return
                pending = null
                if (!eligible) return
                // A late registration after queuePresent can miss a whole
                // refresh. Reserve one callback during continuous work.
                if (continuing) {
                    postIfNeeded(continuing = true)
                    reserved = pending
                }
                val more = deliver(target)
                if (more) {
                    postIfNeeded(continuing = true)
                } else if (reserved != null && reserved === pending) {
                    removeIfPosted()
                }
                reserved = null
            }
        }
        pending = callback
        scheduler.post(callback)
    }

    private fun removeIfPosted() {
        reserved = null
        val callback = pending ?: return
        pending = null
        scheduler.remove(callback)
    }
}

/** The caller serializes offers, revocation and delivery with its generation lock. */
internal class PendingUIFrame {
    private var latest: AndroidFrameTarget? = null
    private var scheduled = false
    private var suspended = false

    /** Only the first offer needs to enqueue a message. */
    fun offer(target: AndroidFrameTarget): Boolean {
        latest = target
        return schedule()
    }

    fun suspendDelivery(value: Boolean): Boolean {
        suspended = value
        return schedule()
    }

    private fun schedule(): Boolean {
        if (scheduled || suspended || latest == null) return false
        scheduled = true
        return true
    }

    fun revoke() {
        suspended = false
        latest = null
    }

    fun take(): AndroidFrameTarget? {
        scheduled = false
        if (suspended) return null
        return latest.also { latest = null }
    }
}
