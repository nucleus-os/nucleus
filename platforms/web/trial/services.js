// One owner per document. Browser prompts and provider handles stay here.
// The test uses a single private origin file and small UTF-8 responses.
const limit = 64 * 1024

async function readText(stream, signal) {
    const reader = stream.getReader()
    const decoder = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true })
    const cancel = () => reader.cancel().catch(() => {})
    signal.addEventListener("abort", cancel, { once: true })
    let bytes = 0, text = ""
    try {
        while (true) {
            signal.throwIfAborted()
            const { done, value } = await reader.read()
            if (done) return text + decoder.decode()
            bytes += value.byteLength
            if (bytes > limit) throw new RangeError()
            text += decoder.decode(value, { stream: true })
        }
    } catch (error) {
        cancel()
        throw error
    } finally {
        signal.removeEventListener("abort", cancel)
        reader.releaseLock()
    }
}

export function documentServices(name = "observations.txt") {
    const lifetime = new AbortController()
    async function run(request, operation) {
        const signal = request ? AbortSignal.any([request, lifetime.signal]) : lifetime.signal
        if (signal.aborted) return { status: "cancelled" }
        let abort
        const cancellation = new Promise(resolve => {
            abort = () => resolve({ status: "cancelled" })
            signal.addEventListener("abort", abort, { once: true })
        })
        try {
            // Invoke synchronously to preserve user activation. A clipboard
            // prompt cannot be aborted, so discard its eventual resolution.
            return await Promise.race([operation(signal), cancellation])
        } catch (error) {
            if (signal.aborted) return { status: "cancelled" }
            const status = {
                AbortError: "cancelled", NotAllowedError: "denied", SecurityError: "denied",
                QuotaExceededError: "quota", NotFoundError: "missing", RangeError: "too-large",
                NotSupportedError: "unsupported",
            }[error.name]
            return { status: status ?? "failed" }
        } finally {
            signal.removeEventListener("abort", abort)
        }
    }
    return {
        close: () => lifetime.abort(),
        clipboard: (action, text) => run(null, async () => {
            const board = navigator.clipboard
            if (action === "read" && board?.readText)
                return { status: "ok", value: await board.readText() }
            if (action !== "write" || !board?.writeText) return { status: "unsupported" }
            await board.writeText(text)
            return { status: "ok" }
        }),
        chooseText: request => run(request, async signal => {
            const input = document.createElement("input")
            input.type = "file"
            if (!input.showPicker) return { status: "unsupported" }
            if (!navigator.userActivation.isActive) return { status: "denied" }
            input.hidden = true
            document.body.append(input)
            let abort
            try {
                const file = await new Promise((resolve, reject) => {
                    input.onchange = () => resolve(input.files[0])
                    input.oncancel = () => resolve(null)
                    abort = () => reject(signal.reason)
                    signal.addEventListener("abort", abort, { once: true })
                    input.showPicker()
                })
                if (!file) return { status: "cancelled" }
                if (file.size > limit) return { status: "too-large" }
                return { status: "ok", value: await readText(file.stream(), signal) }
            } finally {
                signal.removeEventListener("abort", abort)
                input.remove()
            }
        }),
        load: (path, request) => run(request, async signal => {
            const url = new URL(path, location.href)
            if (url.origin !== location.origin || url.protocol !== location.protocol)
                return { status: "denied" }
            const result = await fetch(url, {
                signal, mode: "same-origin", redirect: "error", cache: "no-store", credentials: "omit",
            })
            if (!result.ok) {
                await result.body?.cancel()
                return { status: "http", code: result.status }
            }
            return { status: "ok", value: result.body ? await readText(result.body, signal) : "" }
        }),
        file: (action, text, request) => run(request, async signal => {
            if (!navigator.storage?.getDirectory) return { status: "unsupported" }
            const directory = await navigator.storage.getDirectory()
            signal.throwIfAborted()
            if (action === "remove") {
                await directory.removeEntry(name)
                return { status: "ok" }
            }
            if (action === "read") {
                const handle = await directory.getFileHandle(name)
                const file = await handle.getFile()
                return { status: "ok", value: await readText(file.stream(), signal) }
            }
            if (action !== "write") return { status: "unsupported" }
            if (new TextEncoder().encode(text).byteLength > limit) return { status: "too-large" }
            const handle = await directory.getFileHandle(name, { create: true })
            const stream = await handle.createWritable()
            try {
                signal.throwIfAborted()
                await stream.write(text)
                signal.throwIfAborted()
                await stream.close()
                return { status: "ok" }
            } catch (error) {
                await stream.abort().catch(() => {})
                throw error
            }
        }),
    }
}
