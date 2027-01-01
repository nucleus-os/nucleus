// This probe runs only on a physical display. Measure the shipped module
// from navigation through its first canvas submission and a quiet window.
(() => {
    const report = document.currentScript.dataset.report
    const status = document.querySelector("aside")
    const name = crypto.randomUUID()
    const channel = new BroadcastChannel(name)
    const record = { browser: navigator.userAgent }
    const fail = error => fetch(report, { method: "POST", headers: { "Content-Type": "text/plain" },
        body: String(error) })
    window.addEventListener("error", event => fail(event.message))
    window.addEventListener("unhandledrejection", event => fail(event.reason))
    new MutationObserver(() => {
        if (status.hidden) record.ready = performance.now()
        else if (status.textContent.startsWith("Could not")) fail(status.textContent)
    }).observe(status, { attributes: true, childList: true })

    function observe(name, origin) {
        const channel = new BroadcastChannel(name)
        const now = () => performance.now() + (performance.timeOrigin - origin)
        const result = { worker: now() }
        let api, canvas = false
        const Instance = WebAssembly.Instance
        WebAssembly.Instance = class extends Instance {
            constructor(...args) {
                super(...args)
                api = this.exports
                result.instantiated = now()
            }
        }
        const current = GPUCanvasContext.prototype.getCurrentTexture
        GPUCanvasContext.prototype.getCurrentTexture = function () {
            canvas = true
            return current.call(this)
        }
        const submit = GPUQueue.prototype.submit
        GPUQueue.prototype.submit = function (buffers) {
            submit.call(this, buffers)
            if (!canvas || result.submitted) return
            result.submitted = now()
            this.onSubmittedWorkDone().then(() => {
                result.completed = now()
                setTimeout(() => {
                    try {
                        result.shared = api.memory.buffer instanceof SharedArrayBuffer
                        result.capacity = api.memory.buffer.byteLength
                        result.context = api.contextBytes(0)
                        result.recorder = api.recorderBytes(0)
                        channel.postMessage(result)
                    } catch (error) { channel.postMessage({ error: String(error) }) }
                }, 1000)
            })
        }
    }

    const create = URL.createObjectURL
    URL.createObjectURL = function (blob) {
        if (blob.type.includes("javascript")) {
            const prefix = "(" + observe + ")(" + JSON.stringify(name) + "," + performance.timeOrigin + ");\n"
            blob = new Blob([prefix, blob], { type: blob.type })
            record.spawn = performance.now()
        }
        return create.call(URL, blob)
    }
    channel.onmessage = async ({ data }) => {
        if (data.error) return fail(data.error)
        if (!record.ready || !data.shared || document.hidden || globalThis.starts !== 1)
            return fail("Expected one visible application with shared memory")
        // Count uninstrumented assets once. Measure compression after the
        // first frame so the probe adds no competing work at startup.
        const script = document.querySelector('script[type="module"]').src
        const sizes = {}
        for (const file of ["site.js", "app.wasm"]) {
            const bytes = await (await fetch(new URL(file, script))).blob()
            const gzip = bytes.stream().pipeThrough(new CompressionStream("gzip"))
            sizes[file] = { raw: bytes.size, gzip: (await new Response(gzip).blob()).size }
        }
        await fetch(report, { method: "POST", headers: { "Content-Type": "application/octet-stream" },
            body: JSON.stringify({ ...record, ...data, sizes }, null, 2) })
    }
})()
