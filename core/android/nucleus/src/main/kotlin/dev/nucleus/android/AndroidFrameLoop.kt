package dev.nucleus.android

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
 * becoming eligible arms it, [requestFrame] arms it, and a delivered frame
 * re-arms it only when [deliver] reports more work. Repeated requests cannot
 * post duplicates. Losing eligibility removes the callback before native
 * runtime or surface teardown.
 */
internal class AndroidFrameLoop(
    private val scheduler: AndroidFrameScheduler,
    private val deliver: (AndroidFrameTarget) -> Boolean,
) {
    private var eligible = false
    private var posted = false
    private val callback = AndroidFrameCallback(::onFrame)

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
        postIfNeeded()
    }

    private fun onFrame(target: AndroidFrameTarget) {
        if (!posted) {
            return
        }
        posted = false
        if (!eligible) {
            return
        }
        if (deliver(target)) {
            postIfNeeded()
        }
    }

    private fun postIfNeeded() {
        if (!eligible || posted) {
            return
        }
        posted = true
        scheduler.post(callback)
    }

    private fun removeIfPosted() {
        if (!posted) {
            return
        }
        posted = false
        scheduler.remove(callback)
    }
}
