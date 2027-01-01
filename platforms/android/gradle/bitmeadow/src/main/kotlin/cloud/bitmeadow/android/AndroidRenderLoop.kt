package cloud.bitmeadow.android

import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.MessageQueue
import android.os.ParcelFileDescriptor
import android.system.Os
import android.view.Choreographer
import org.swift.swiftkit.core.SwiftArena

/** One outstanding command and one preferred UI target per view. */
internal class RenderMailbox(
    private val postUI: (() -> Unit) -> Unit,
    private val deliver: (AndroidFrameTarget) -> Unit,
) : AutoCloseable {
    private val lock = Any()
    private var generation = 0L
    private var requested = false
    private var closed = false
    private var retired: (() -> Unit)? = null
    private var enqueue: (() -> Unit)? = null
    private var queued = false
    private val pending = PendingUIFrame()

    fun bind(post: () -> Unit) = synchronized(lock) {
        check(enqueue == null)
        enqueue = post
        schedule()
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

    override fun close() = close(null)

    fun close(onRetired: (() -> Unit)?) = synchronized(lock) {
        if (closed) return@synchronized
        closed = true
        retired = onRetired
        generation = 0L
        requested = false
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

    fun publish(bound: Long, target: AndroidFrameTarget): Boolean = synchronized(lock) {
        if (bound == 0L || bound != generation || closed) return false
        if (pending.offer(target)) scheduleUI()
        true
    }

    fun suspendDelivery(value: Boolean) = synchronized(lock) {
        if (!closed && pending.suspendDelivery(value)) scheduleUI()
    }

    private fun scheduleUI() {
        postUI { synchronized(lock) { pending.take() }?.let(deliver) }
    }

    data class Command(
        val generation: Long,
        val request: Boolean,
        val close: Boolean,
        val onRetired: (() -> Unit)? = null,
    )

    fun take(): Command = synchronized(lock) {
        queued = false
        if (closed) enqueue = null
        Command(generation, requested, closed, retired).also {
            requested = false
            retired = null
        }
    }
}

/** SurfaceHolder owns one completion per redraw. Drain outside the lock on post or revocation. */
internal class SurfaceRedraw {
    private var generation = 0L
    private var callbacks = mutableListOf<Runnable>()

    @Volatile
    var pending = false
        private set

    fun configure(value: Long) {
        val revoked = synchronized(this) {
            if (generation == value) return
            generation = value
            drain()
        }
        revoked.forEach { it.run() }
    }

    fun request(callback: Runnable) {
        synchronized(this) {
            if (generation != 0L) {
                callbacks.add(callback)
                pending = true
                return
            }
        }
        callback.run()
    }

    fun finish(bound: Long) {
        val ready = synchronized(this) {
            if (generation != bound) return
            drain()
        }
        ready.forEach { it.run() }
    }

    private fun drain(): List<Runnable> {
        pending = false
        return callbacks.also { callbacks = mutableListOf() }
    }
}

internal class AndroidRenderLoop(
    private val hostId: Long,
    deliver: (AndroidFrameTarget) -> Unit,
) {
    private val redraw = SurfaceRedraw()
    private val main = Handler(Looper.getMainLooper())
    private val mailbox = RenderMailbox({ task -> main.post { task() } }, deliver)

    init {
        object : HandlerThread("Bitmeadow Render") {
            override fun onLooperPrepared() = prepare()
        }.start()
    }

    fun configure(value: Long) {
        mailbox.configure(value)
        redraw.configure(value)
    }

    fun redraw(done: Runnable) {
        redraw.request(done)
        mailbox.requestFrame()
    }

    fun requestFrame() = mailbox.requestFrame()

    fun suspendDelivery(value: Boolean) = mailbox.suspendDelivery(value)

    fun close(onRetired: () -> Unit) {
        mailbox.close(onRetired)
        redraw.configure(0)
    }

    private fun prepare() {
        val looper = checkNotNull(Looper.myLooper())
        check(looper !== Looper.getMainLooper())
        val handler = Handler(looper)
        val arena = SwiftArena.ofConfined()
        val owner = AndroidRenderHost.init(arena)
        var bound = 0L
        var wake: ParcelFileDescriptor? = null
        val frames = AndroidFrameLoop(ChoreographerFrameScheduler(Choreographer.getInstance())) { target ->
            android.os.Trace.beginSection("Bitmeadow.render")
            try {
                val again = mailbox.publish(bound, target) &&
                    owner.tick(target.presentationNanos, target.deadlineNanos, target.refreshIntervalNanos)
                if (redraw.pending && owner.redrawFinished()) redraw.finish(bound)
                again
            } finally {
                android.os.Trace.endSection()
            }
        }

        fun applyCommand() {
            val command = mailbox.take()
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
                command.onRetired?.let { callback -> main.post { callback() } }
                looper.quitSafely()
            } else if (command.request) {
                frames.requestFrame()
            }
        }

        mailbox.bind { handler.post { applyCommand() } }
    }
}
