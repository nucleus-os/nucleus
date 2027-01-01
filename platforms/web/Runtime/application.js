// One Swift instance owns one application. The registration slot exists
// only during the synchronous call into that instance.
export async function launchApplication(app, runtime, binding, invalidate, signal) {
    signal.throwIfAborted()
    if ("bitmeadowLaunch" in globalThis) throw Error("Reentrant browser host installation")
    const launched = Promise.withResolvers()
    globalThis.bitmeadowLaunch = {
        document: binding,
        nextTurn: () => new Promise(resolve => setTimeout(resolve, 0)),
        ready: launched.resolve,
        failed: message => launched.reject(Error(message)),
        invalidate,
    }
    try {
        if (!app._installWebHost()) throw Error("Could not install browser host")
    } finally {
        delete globalThis.bitmeadowLaunch
    }
    const cancel = () => launched.reject(signal.reason)
    signal.addEventListener("abort", cancel, { once: true })
    try {
        runtime.main()
        if (!app._webHostStarted()) throw Error("Application did not present a window")
        await launched.promise
        signal.throwIfAborted()
    } finally {
        signal.removeEventListener("abort", cancel)
    }
}

// A page restored from the back-forward cache keeps its scene. A terminal
// transition also cancels startup before a canvas or a Swift host exists.
export function applicationLifetime() {
    const owner = new AbortController()
    const { signal } = owner
    const close = () => owner.abort()
    window.addEventListener("pagehide", event => {
        if (!event.persisted) close()
    }, { signal })
    return { signal, close }
}

// A request remains outstanding until a visible turn with capacity. The
// renderer owns queue depth and calls resume when a target becomes usable.
export function frameRequests(signal, canDraw, draw, fail) {
    let requested = false
    let ticket = null
    function resume() {
        if (signal.aborted || !requested || ticket !== null || document.hidden || !canDraw()) return
        ticket = requestAnimationFrame(async time => {
            ticket = null
            if (signal.aborted || document.hidden || !canDraw()) return
            requested = false
            try {
                await draw(time)
            } catch (error) {
                fail(error)
            } finally {
                resume()
            }
        })
    }
    function request() {
        requested = true
        resume()
    }
    function suspend() {
        if (ticket !== null) cancelAnimationFrame(ticket)
        ticket = null
    }
    signal.addEventListener("abort", suspend, { once: true })
    document.addEventListener("visibilitychange", resume, { signal })
    return { request, suspend, resume }
}
