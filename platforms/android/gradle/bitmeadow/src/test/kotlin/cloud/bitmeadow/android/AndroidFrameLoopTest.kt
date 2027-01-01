package cloud.bitmeadow.android

import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AndroidFrameLoopTest {
    @Test
    fun redrawCompletesOnlyForCurrentSurfaceAndDrainsOnceOnStop() {
        val redraw = SurfaceRedraw()
        val results = mutableListOf<Int>()
        redraw.configure(1)
        redraw.request { results.add(1) }
        redraw.configure(2)
        redraw.request {
            results.add(2)
            redraw.request { results.add(4) }
        }
        redraw.request { results.add(3) }
        redraw.finish(1)
        assertTrue(redraw.pending)
        assertEquals(listOf(1), results)
        redraw.finish(2)
        assertEquals(listOf(1, 2, 3), results)
        redraw.configure(0)
        redraw.finish(2)
        redraw.request { results.add(5) }
        assertFalse(redraw.pending)
        assertEquals(listOf(1, 2, 3, 4, 5), results)
    }

    @Test
    fun continuousWorkReservesVsyncAndPreservesReentrantDemand() {
        val scheduler = RecordingFrameScheduler()
        lateinit var loop: AndroidFrameLoop
        var tick = 0
        loop = AndroidFrameLoop(scheduler) {
            tick++
            if (tick > 1) assertEquals(1, scheduler.callbacks.size)
            if (tick == 2) loop.requestFrame()
            tick == 1
        }
        loop.setEligible(true)
        repeat(3) { scheduler.fire(target(it.toLong())) }
        assertTrue(scheduler.callbacks.isEmpty())
        assertEquals(1, scheduler.removeCount)
    }

    @Test
    fun suspendedDeliveryCoalescesEvenWhenTheCallbackIsAlreadyQueued() {
        val ui = ArrayDeque<() -> Unit>()
        val delivered = mutableListOf<AndroidFrameTarget>()
        val mailbox = RenderMailbox({ ui.addLast(it) }) { delivered += it }
        mailbox.configure(1)
        mailbox.publish(1, target(1))
        mailbox.suspendDelivery(true)
        ui.removeFirst().invoke()
        repeat(1000) { mailbox.publish(1, target(it + 2L)) }
        assertTrue(delivered.isEmpty() && ui.isEmpty())
        mailbox.suspendDelivery(false)
        mailbox.suspendDelivery(false)
        ui.removeFirst().invoke()
        assertEquals(listOf(target(1001)), delivered)
        assertTrue(ui.isEmpty())
        mailbox.suspendDelivery(true)
        mailbox.publish(1, target(1002))
        mailbox.configure(2)
        mailbox.publish(2, target(1003))
        ui.removeFirst().invoke()
        assertEquals(listOf(target(1001), target(1003)), delivered)
    }

    @Test
    fun closeBeforeBindingCarriesOneCompletionAndDropsPendingInput() {
        var completions = 0
        var wakes = 0
        val ui = ArrayDeque<() -> Unit>()
        val mailbox = RenderMailbox({ ui.addLast(it) }) { error("late target") }
        mailbox.configure(1)
        assertTrue(mailbox.publish(1, target(1)))
        mailbox.close { completions++ }
        mailbox.close { error("replaced completion") }
        mailbox.bind { wakes++ }
        assertEquals(1, wakes)
        ui.removeFirst().invoke()
        val command = mailbox.take()
        assertTrue(command.close)
        assertEquals(0, completions)
        checkNotNull(command.onRetired).invoke()
        assertEquals(1, completions)
        assertTrue(mailbox.take().onRetired == null)
    }

    @Test
    fun replacementWhileRenderIsBusyRevokesOldDeliveryAndCloseWinsReentrantly() {
        val ui = ArrayDeque<() -> Unit>()
        val delivered = mutableListOf<AndroidFrameTarget>()
        var wakes = 0
        lateinit var mailbox: RenderMailbox
        mailbox = RenderMailbox({ ui.addLast(it) }) {
            delivered += it
            mailbox.requestFrame()
            mailbox.close()
        }
        mailbox.configure(1)
        mailbox.bind { wakes++ }
        val owner = Executors.newSingleThreadExecutor()
        val entered = CountDownLatch(1)
        val resume = CountDownLatch(1)
        try {
            val work = owner.submit {
                val first = mailbox.take()
                assertTrue(mailbox.publish(first.generation, target(1)))
                entered.countDown()
                assertTrue(resume.await(10, TimeUnit.SECONDS))
                assertFalse(mailbox.publish(first.generation, target(2)))
                val latest = mailbox.take()
                assertEquals(RenderMailbox.Command(1001, true, false), latest)
                assertTrue(mailbox.publish(latest.generation, target(1001)))
            }
            assertTrue(entered.await(10, TimeUnit.SECONDS))
            repeat(1000) {
                mailbox.configure(it.toLong() + 2)
                mailbox.requestFrame()
            }
            assertEquals(2, wakes)
            resume.countDown()
            work.get(10, TimeUnit.SECONDS)
            assertEquals(1, ui.size)
            ui.removeFirst().invoke()
            assertEquals(listOf(target(1001)), delivered)
            assertEquals(3, wakes)
            assertEquals(RenderMailbox.Command(0, false, true), mailbox.take())
            mailbox.configure(1002)
            mailbox.requestFrame()
            assertFalse(mailbox.publish(1001, target(1002)))
            assertTrue(ui.isEmpty())
            assertEquals(3, wakes)
        } finally {
            resume.countDown()
            owner.shutdownNow()
        }
    }

    @Test
    fun lateCallbackCannotStealReplacementAndReentrantStopCancelsDemand() {
        val scheduler = RecordingFrameScheduler()
        val delivered = mutableListOf<AndroidFrameTarget>()
        lateinit var loop: AndroidFrameLoop
        loop = AndroidFrameLoop(scheduler) {
            delivered += it
            loop.setEligible(false)
            true
        }
        loop.setEligible(true)
        val stale = scheduler.callbacks.single()
        loop.setEligible(false)
        loop.setEligible(true)
        stale.doFrame(target(100))
        assertTrue(delivered.isEmpty())
        scheduler.fire(target(200))
        assertEquals(listOf(target(200)), delivered)
        assertTrue(scheduler.callbacks.isEmpty())
    }

    @Test
    fun stalledUIReceivesOnlyNewestEligibleTimeline() {
        val pending = PendingUIFrame()
        val scheduler = RecordingFrameScheduler()
        var messages = 0
        var renders = 0
        val loop = AndroidFrameLoop(scheduler) {
            if (pending.offer(it)) messages++
            renders++
            true
        }
        loop.setEligible(true)
        repeat(1000) { scheduler.fire(target(it.toLong())) }
        assertEquals(1000, renders)
        assertEquals(1, messages)
        pending.revoke()
        scheduler.fire(target(1001))
        assertEquals(1, messages)
        assertEquals(target(1001), pending.take())
        scheduler.fire(target(1002))
        assertEquals(2, messages)
        loop.setEligible(false)
        pending.revoke()
        assertEquals(null, pending.take())
    }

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
