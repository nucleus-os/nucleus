import { drawInto } from "./graphite.js"

// The publisher has one credit. Each offer is adopted exactly once because
// it contains the damage since the previous publication. Unpublished edits
// coalesce on the document. A new offer supersedes a pending animation tick.
export function workerFrames(app, surface, session, renderer, hooks) {
    let pending, running = false, moving = false, offset, ticket

    async function drain() {
        running = true
        while (!hooks.signal?.aborted && (pending || moving)) {
            let offer, wake = false
            const accepted = await surface.frame(session.device, (acquire, time) => {
                offer = pending
                pending = null
                if (offer) {
                    offset = performance.timeOrigin - offer.origin
                    ticket = offer.ticket
                }
                const sample = time + offset
                hooks.begin?.(offer, sample)
                let target
                function texture() {
                    if (target) throw Error("Duplicate canvas acquisition")
                    hooks.acquiring?.(offer)
                    target = acquire()
                    return target
                }
                const status = drawInto(app, texture,
                    () => app._drawRevision(renderer, offer?.ticket ?? 0n, sample))
                if (status < 0) throw Error("Worker frame failed " + status)
                // A new GPUView is waiting for pipeline validation. Keep
                // its ticket and retry before acquiring the canvas.
                if (status === 8) {
                    if (!offer || target) throw Error("Invalid preparation state")
                    pending = offer
                    offer = null
                    return true
                }
                moving = Boolean(status & 2)
                wake = Boolean(status & 4)
                const drawn = !(status & 1)
                if (drawn !== Boolean(target)) throw Error("Incorrect canvas acquisition")
                const observed = hooks.recorded?.(offer, target, moving)
                if (!drawn) return true
                const fence = session.fence()
                hooks.submitted?.(offer)
                return Promise.all([observed, fence]).then(([, result]) => {
                    if (!result) throw Error("Lost submission")
                    hooks.completed?.(offer, result)
                    return true
                })
            })
            if (hooks.signal?.aborted) return
            if (!accepted) moving = false
            if (offer) {
                while (!app._finishRevision(renderer)) {
                    await new Promise(resolve => setTimeout(resolve, 0))
                    if (hooks.signal?.aborted) return
                }
            }
            if (offer) hooks.acknowledge(offer, accepted)
            // Ask the document to retire completed animations once. It
            // rejects the wake if it has published a newer revision.
            if (accepted && wake && !pending) hooks.wake(ticket)
        }
        running = false
    }

    return offer => {
        if (pending) throw Error("Publication without credit")
        if (offer.target) surface.attach(offer.target)
        surface.update(offer.width, offer.height, true)
        pending = offer
        if (!running) drain().catch(hooks.fail)
    }
}
