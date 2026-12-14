package dev.nucleus.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AndroidFrameLoopTest {
    private fun target(presentation: Long) =
        AndroidFrameTarget(
            vsyncNanos = presentation - 16_666_667L,
            presentationNanos = presentation,
            deadlineNanos = presentation - 16_666_667L,
            refreshIntervalNanos = 16_666_667L,
        )

    @Test
    fun becomingEligiblePostsOneCallback() {
        val scheduler = RecordingFrameScheduler()
        val loop = AndroidFrameLoop(scheduler) { false }

        loop.setEligible(true)
        loop.setEligible(true)
        loop.requestFrame()

        assertEquals(1, scheduler.postCount)
        assertEquals(1, scheduler.callbacks.size)
    }

    @Test
    fun aFrameDeliversItsTargetAndRearmsOnlyWithMoreWork() {
        val scheduler = RecordingFrameScheduler()
        val delivered = mutableListOf<AndroidFrameTarget>()
        var moreWork = true
        val loop = AndroidFrameLoop(scheduler) {
            delivered += it
            moreWork
        }
        loop.setEligible(true)

        scheduler.fire(target(100L))
        assertEquals(listOf(target(100L)), delivered)
        assertEquals(1, scheduler.callbacks.size)

        moreWork = false
        scheduler.fire(target(200L))
        assertEquals(2, delivered.size)
        assertTrue(scheduler.callbacks.isEmpty())
    }

    @Test
    fun anIdleLoopPostsAgainOnRequest() {
        val scheduler = RecordingFrameScheduler()
        val loop = AndroidFrameLoop(scheduler) { false }
        loop.setEligible(true)
        scheduler.fire(target(100L))
        assertTrue(scheduler.callbacks.isEmpty())

        loop.requestFrame()

        assertEquals(1, scheduler.callbacks.size)
        assertEquals(2, scheduler.postCount)
    }

    @Test
    fun anIneligibleLoopIgnoresRequests() {
        val scheduler = RecordingFrameScheduler()
        val loop = AndroidFrameLoop(scheduler) { true }

        loop.requestFrame()

        assertEquals(0, scheduler.postCount)
    }

    @Test
    fun stopRemovesTheRetainedCallback() {
        val scheduler = RecordingFrameScheduler()
        var delivered = false
        val loop = AndroidFrameLoop(scheduler) {
            delivered = true
            true
        }
        loop.setEligible(true)

        loop.setEligible(false)

        assertEquals(1, scheduler.removeCount)
        assertTrue(scheduler.callbacks.isEmpty())
        assertFalse(delivered)
    }

    @Test
    fun surfaceReplacementDoesNotDuplicateTheCallback() {
        val scheduler = RecordingFrameScheduler()
        val loop = AndroidFrameLoop(scheduler) { true }
        loop.setEligible(true)

        loop.setEligible(false)
        loop.setEligible(true)
        loop.setEligible(true)

        assertEquals(2, scheduler.postCount)
        assertEquals(1, scheduler.removeCount)
        assertEquals(1, scheduler.callbacks.size)
    }
}

private class RecordingFrameScheduler : AndroidFrameScheduler {
    val callbacks = mutableListOf<AndroidFrameCallback>()
    var postCount = 0
    var removeCount = 0

    override fun post(callback: AndroidFrameCallback) {
        postCount += 1
        callbacks += callback
    }

    override fun remove(callback: AndroidFrameCallback) {
        removeCount += 1
        callbacks.removeAll { it === callback }
    }

    fun fire(target: AndroidFrameTarget) {
        val callback = callbacks.removeAt(0)
        callback.doFrame(target)
    }
}
