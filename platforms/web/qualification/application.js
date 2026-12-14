// One application instance can own independent roots. Keep each animation
// ticket and listener tied to the document and node that created it.
function mount(node, onDetach) {
    const doc = node.ownerDocument
    const win = doc.defaultView
    const events = new AbortController()
    const listen = (target, type, handler) =>
        target.addEventListener(type, handler, { signal: events.signal })
    let ticket = null
    let dirty = false
    let frozen = false
    let cached = false
    let paused = false
    let active = true
    let next = Promise.withResolvers()
    let generation = 0
    function schedule() {
        if (!active || paused || cached || frozen || doc.hidden || !dirty) {
            if (ticket !== null) win.cancelAnimationFrame(ticket)
            ticket = null
            generation++
            return
        }
        if (ticket !== null) return
        const current = ++generation
        ticket = win.requestAnimationFrame((time) => {
            if (!active || current !== generation || !node.isConnected) return
            ticket = null
            dirty = false
            const ready = next
            next = Promise.withResolvers()
            ready.resolve({
                time,
                width: node.getBoundingClientRect().width,
                scale: win.devicePixelRatio,
                focused: doc.activeElement === node,
            })
        })
    }
    function detach() {
        if (!active) return
        active = false
        schedule()
        events.abort()
        observer.disconnect()
        next.resolve(null)
        onDetach()
    }
    const observer = new MutationObserver(() => {
        if (!node.isConnected || node.ownerDocument !== doc) detach()
    })
    observer.observe(doc, { childList: true, subtree: true })
    listen(doc, "visibilitychange", schedule)
    listen(doc, "freeze", () => {
        frozen = true
        schedule()
    })
    listen(doc, "resume", () => {
        frozen = false
        schedule()
    })
    listen(win, "pagehide", (e) => {
        if (!e.persisted) return detach()
        cached = true
        schedule()
    })
    listen(win, "pageshow", (event) => {
        cached = false
        // The last ticket may have fired before navigation. Measure again
        // after restoration even if the retained scene saw no new damage.
        if (event.persisted) dirty = true
        schedule()
    })
    return {
        listen,
        detach,
        get active() {
            return active
        },
        get pending() {
            return ticket !== null
        },
        request() {
            dirty = true
            schedule()
        },
        suspend() {
            paused = true
            schedule()
        },
        resume() {
            if (!dirty || ticket !== null) throw Error("lost suspended demand")
            paused = false
            schedule()
            return next.promise
        },
    }
}

async function exerciseRoots(api, host) {
    const container = document.createElement("iframe")
    const navigate = async () => {
        const loaded = new Promise((resolve) =>
            container.addEventListener("load", resolve, { once: true }),
        )
        container.srcdoc = "<!doctype html><button>peer</button>"
        if (!container.isConnected) document.body.append(container)
        await loaded
        return container.contentDocument.querySelector("button")
    }
    const button = await navigate()
    const win = button.ownerDocument.defaultView
    let released = 0
    const attach = (node) => {
        const root = mount(node, () => {
            api.detachPeer()
            released++
        })
        host.peer = root
        root.listen(node, "keydown", () => api.peerInput())
        api.mountPeer()
        return root
    }
    const peer = attach(button)
    if (!peer.pending) throw Error("peer did not request a frame")
    win.dispatchEvent(new win.PageTransitionEvent("pagehide", { persisted: true }))
    win.document.dispatchEvent(new win.Event("freeze"))
    win.dispatchEvent(new win.PageTransitionEvent("pageshow", { persisted: true }))
    if (peer.pending || !peer.active) throw Error("cached peer ran while frozen")
    peer.suspend()
    win.document.dispatchEvent(new win.Event("resume"))
    button.style.width = "216px"
    button.focus()
    const ready = peer.resume()
    const jobs = Promise.withResolvers()
    let yields = 0
    let input = false
    host.reenter = (callback) => callback(17)
    host.finished = jobs.resolve
    host.yieldTurn = (batch) => {
        if (batch !== yields++) throw Error("job sequence")
        if (!batch)
            setTimeout(() => {
                button.dispatchEvent(new win.KeyboardEvent("keydown", { key: "x" }))
                input = true
            }, 0)
        return new Promise((resolve) => setTimeout(resolve, 0))
    }
    api.exerciseJobs()
    await jobs.promise
    if (yields !== 16 || !input) throw Error("starved input")
    const metrics = await ready
    if (metrics.width !== 216 || !metrics.focused || !(metrics.scale > 0))
        throw Error("stale frame measurements " + JSON.stringify(metrics))
    api.peerFrame(metrics.time)
    button.remove()
    await Promise.resolve()
    if (peer.active || peer.pending || released !== 1) throw Error("removed root still active")

    // Reuse the slot. An event delivered to the old element must be inert.
    const replacement = win.document.createElement("button")
    win.document.body.append(replacement)
    const second = attach(replacement)
    button.dispatchEvent(new win.KeyboardEvent("keydown", { key: "x" }))
    replacement.dispatchEvent(new win.KeyboardEvent("keydown", { key: "x" }))
    second.suspend()
    api.peerFrame((await second.resume()).time)
    await navigate()
    if (second.active || second.pending || released !== 2) throw Error("navigation did not detach")
    container.remove()
    delete host.peer
    delete host.finished
    delete host.reenter
    delete host.yieldTurn
}

// Qualification assembly for the returning App. No GPU or clipboard permission.
async function runApplication(module) {
    const bridge = await instantiateApplication(module)
    const api = instance.exports

    const node = document.createElement("div")
    document.body.append(node)
    const primary = mount(node, () => {})
    // A pending promise owns only its token. Detach must drop the callback
    // immediately, even if the provider never resolves the promise.
    const reads = new Map()
    let token = 0
    function beginRead(callback) {
        if (reads.size) throw Error("overlapping reads")
        reads.set(++token, callback)
    }
    function cancelRead(callback) {
        if (reads.get(token) !== callback) throw Error("wrong callback")
        reads.delete(token)
    }
    const settle = async (id, text) => {
        const value = await Promise.resolve(text)
        const reply = reads.get(id)
        if (!reply) return false
        reads.delete(id)
        reply(value)
        return true
    }
    const timer = () => new Promise((resolve) => setTimeout(resolve, 0))
    const turn = (number, time = 0) => {
        node.textContent = "application turn " + number
        try {
            api.applicationTurn(number, time)
        } catch (error) {
            const output = new TextDecoder().decode(Uint8Array.from(stdout))
            throw Error(`turn ${number}: ${error.message} ${output} ${error.stack}`)
        }
    }
    const host = (globalThis.fixtureHost = {
        beginRead,
        cancelRead,
        requestFrame(slot) {
            ;(slot === 0 ? primary : host.peer).request()
        },
    })
    api._initialize()
    bridge.main()
    if (globalThis.verifyHistory) await globalThis.verifyHistory(primary)
    if (!primary.pending) throw Error("no frame requested at launch")
    primary.suspend()
    turn(0)
    await timer()
    await exerciseRoots(api, host)
    if (token !== 0) throw Error("cancelled read registered")
    turn(1, (await primary.resume()).time)
    if (!primary.pending) throw Error("missing subsequent request")
    primary.suspend()
    const stale = token
    if (!reads.size) throw Error("paste never suspended")
    await timer()
    turn(2)
    if (reads.size) throw Error("callback survived detach")
    await timer()
    turn(3)
    if (await settle(stale, "late")) throw Error("stale read delivered")
    await timer()
    turn(4)
    const before = memory()
    api.memory.grow(1)
    if (before.byteLength || !(await settle(token, "é")) || (await settle(token, "duplicate")))
        throw Error("read ownership or memory growth")
    await timer()
    turn(5, (await primary.resume()).time)
    primary.detach()
    if (reads.size) throw Error("leaked callback")
    delete globalThis.fixtureHost
}
