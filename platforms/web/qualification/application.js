// Qualification assembly for the returning App. No GPU or clipboard permission.
async function runApplication(module) {
    const imports = { wasi_snapshot_preview1: runtime }
    const { SwiftRuntime } = await import("data:text/javascript;base64," + bindings)
    const bridge = new SwiftRuntime()
    imports.javascript_kit = bridge.wasmImports
    // PackageToJS also traps these surviving intrinsics in a non-BridgeJS build.
    imports.bjs = Object.create(null)
    for (const entry of WebAssembly.Module.imports(module)) {
        if (entry.module === "bjs") imports.bjs[entry.name] = () => {
            throw Error("unexpected BridgeJS call " + entry.name)
        }
    }
    instance = await WebAssembly.instantiate(module, imports)
    bridge.setInstance(instance)
    const api = instance.exports

    // Keep demand across suspension, but cancel the actual callback. Each
    // presentation consumes its ticket before Swift can request another.
    let ticket = null
    let suspended = false
    let dirty = false
    let frame = Promise.withResolvers()
    function requestFrame() {
        dirty = true
        if (suspended || ticket !== null) return
        ticket = requestAnimationFrame(time => {
            ticket = null
            dirty = false
            const ready = frame
            frame = Promise.withResolvers()
            ready.resolve(time)
        })
    }
    function suspend() {
        suspended = true
        if (ticket !== null) cancelAnimationFrame(ticket)
        ticket = null
    }
    function resume() {
        if (!dirty || ticket !== null) throw Error("lost suspended demand")
        document.body.textContent = "awaiting animation frame"
        suspended = false
        requestFrame()
        return frame.promise
    }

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
    const timer = () => new Promise(resolve => setTimeout(resolve, 0))
    const turn = (number, time = 0) => {
        document.body.textContent = "application turn " + number
        try { api.applicationTurn(number, time) }
        catch (error) {
            const output = new TextDecoder().decode(Uint8Array.from(stdout))
            throw Error(`turn ${number}: ${error.message} ${output} ${error.stack}`)
        }
    }
    globalThis.fixtureHost = { beginRead, cancelRead, requestFrame }
    api._initialize()
    bridge.main()
    if (ticket === null) throw Error("no frame requested at launch")
    suspend()
    turn(0)
    await timer()
    turn(1, await resume())
    if (ticket === null) throw Error("missing subsequent request")
    suspend()
    const stale = token
    if (!reads.size) throw Error("paste never suspended")
    await timer()
    dirty = false
    turn(2)
    if (reads.size) throw Error("callback survived detach")
    await timer()
    turn(3)
    if (await settle(stale, "late")) throw Error("stale read delivered")
    await timer()
    turn(4)
    const before = memory()
    api.memory.grow(1)
    if (before.byteLength || !(await settle(token, "é")) || await settle(token, "duplicate"))
        throw Error("read ownership or memory growth")
    await timer()
    turn(5, await resume())
    suspend()
    if (reads.size) throw Error("leaked callback")
    delete globalThis.fixtureHost
}
