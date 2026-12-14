// Runtime imports of the full Swift SDK for a bounded comparison. No file
// system, host environment, application bindings or interactive input.
const exit = Symbol("exit")
const stdout = []
let instance
const memory = () => instance.exports.memory.buffer
const view = () => new DataView(memory())
const empty = (count, size) => {
    view().setUint32(count, 0, true)
    view().setUint32(size, 0, true)
    return 0
}
const badDescriptor = () => 8
const runtime = {
    args_sizes_get: empty, args_get: () => 0,
    environ_sizes_get: empty, environ_get: () => 0,
    fd_prestat_get: badDescriptor, fd_prestat_dir_name: badDescriptor,
    fd_close: badDescriptor, fd_read: badDescriptor, fd_seek: badDescriptor,
    path_open: badDescriptor,
    fd_fdstat_get(fd, address) {
        if (fd !== 1 && fd !== 2) return badDescriptor()
        const fields = new Uint8Array(memory(), address, 24)
        fields.fill(0)
        fields[0] = 2 // Character device.
        return 0
    },
    fd_write(fd, vectors, count, written) {
        if (fd !== 1 && fd !== 2) return badDescriptor()
        const data = view()
        let total = 0
        for (let i = 0; i < count; i++) {
            const address = data.getUint32(vectors + i * 8, true)
            const length = data.getUint32(vectors + i * 8 + 4, true)
            const bytes = new Uint8Array(memory(), address, length)
            if (fd === 2) throw Error(new TextDecoder().decode(bytes))
            for (const byte of bytes) stdout.push(byte)
            total += length
        }
        data.setUint32(written, total, true)
        return 0
    },
    random_get(address, count) {
        const bytes = new Uint8Array(memory(), address, count)
        for (let i = 0; i < count; i += 65536)
            crypto.getRandomValues(bytes.subarray(i, i + 65536))
        return 0
    },
    proc_exit(code) {
        if (code !== 0) throw Error("Swift exited with " + code)
        throw exit
    }
}
async function run() {
    document.body.replaceChildren()
    const module = new WebAssembly.Module(Uint8Array.fromBase64(binary))
    instance = new WebAssembly.Instance(module, { wasi_snapshot_preview1: runtime })
    const api = instance.exports
    if (api._initialize) {
        api._initialize()
        const serial = api.submitFrame()
        if (!serial) throw Error("missing frame submission")
        // Return to the browser between submission and completion.
        await Promise.resolve()
        api.completeFrame(serial)
    } else {
        try { api._start() }
        catch (error) { if (error !== exit) throw error }
    }
    document.body.textContent = "passed:" + Uint8Array.from(stdout).toBase64()
}
run().catch(error => {
    document.body.textContent = "failed:" + error
})
