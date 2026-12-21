package dev.nucleus.android

import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.MessageQueue
import android.os.ParcelFileDescriptor
import android.system.Os
import android.view.Choreographer
import org.swift.swiftkit.core.SwiftArena

/** One outstanding command and one preferred UI target per view. */
internal class AndroidRenderLoop(
    private val hostId: Long,
    private val deliver: (AndroidFrameTarget) -> Unit,
) : AutoCloseable {
    private val main = Handler(Looper.getMainLooper())
    private val lock = Any()
    private var generation = 0L
    private var requested = false
    private var closed = false
    private var enqueue: (() -> Unit)? = null
    private var queued = false
    private val pending = PendingUIFrame()

    init {
        object : HandlerThread("Nucleus Render") {
            override fun onLooperPrepared() = prepare()
        }.start()
    }

    fun configure(value: Long) = synchronized(lock) {
        if (!closed && generation != value) {
            generation = value
            pending.revoke()
            requested = false
            schedule()
        }
    }

    fun requestFrame() = synchronized(lock) {
        if (generation != 0L) {
            requested = true
            schedule()
        }
    }

    override fun close() = synchronized(lock) {
        closed = true
        generation = 0L
        pending.revoke()
        schedule()
    }

    private fun schedule() {
        val post = enqueue ?: return
        if (!queued) {
            queued = true
            post()
        }
    }

    private fun publish(bound: Long, target: AndroidFrameTarget): Boolean = synchronized(lock) {
        if (bound != generation || closed) return false
        if (pending.offer(target)) {
            main.post {
                synchronized(lock) { pending.take() }?.let(deliver)
            }
        }
        true
    }

    private data class Command(val generation: Long, val request: Boolean, val close: Boolean)

    private fun prepare() {
        val looper = checkNotNull(Looper.myLooper())
        check(looper !== Looper.getMainLooper())
        val handler = Handler(looper)
        val arena = SwiftArena.ofConfined()
        val owner = AndroidRenderHost.init(arena)
        var bound = 0L
        var wake: ParcelFileDescriptor? = null
        val frames = AndroidFrameLoop(ChoreographerFrameScheduler(Choreographer.getInstance())) { target ->
            publish(bound, target) &&
                owner.tick(target.presentationNanos, target.deadlineNanos, target.refreshIntervalNanos)
        }

        fun applyCommand() {
            val command = synchronized(lock) {
                queued = false
                if (closed) enqueue = null
                Command(generation, requested, closed).also { requested = false }
            }
            if (command.generation != bound) {
                frames.setEligible(false)
                wake?.let {
                    looper.queue.removeOnFileDescriptorEventListener(it.fileDescriptor)
                    it.close()
                }
                wake = null
                bound = 0L
                if (owner.configure(hostId, command.generation)) {
                    bound = command.generation
                    val descriptor = ParcelFileDescriptor.fromFd(owner.wakeDescriptor())
                    wake = descriptor
                    val buffer = ByteArray(8)
                    val input = MessageQueue.OnFileDescriptorEventListener.EVENT_INPUT
                    looper.queue.addOnFileDescriptorEventListener(descriptor.fileDescriptor, input) { fd, events ->
                        if (events and input != 0 && wake === descriptor) {
                            Os.read(fd, buffer, 0, buffer.size)
                            frames.requestFrame()
                            input
                        } else {
                            0
                        }
                    }
                    frames.setEligible(true)
                }
            }
            if (command.close) {
                arena.close()
                looper.quitSafely()
            } else if (command.request) {
                frames.requestFrame()
            }
        }

        synchronized(lock) {
            enqueue = { handler.post { applyCommand() } }
            schedule()
        }
    }
}
