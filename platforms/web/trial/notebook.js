import { documentServices } from "./services.js"

export function bindNotebook(signal) {
    const services = documentServices("observations.txt")
    // Compare the last restore under the same origin lock as other writers.
    let previous
    async function notebookFile(action, text, signal) {
        return navigator.locks.request("field-notes", { signal }, async () => {
            const current = await services.file("read", "", signal)
            if (current.status !== "ok" && current.status !== "missing") return current
            const existing = current.value ?? ""
            if (action === "read") {
                previous = existing
                return current
            }
            if (previous !== existing) return { status: "conflict" }
            const saved = await services.file("write", text, signal)
            if (saved.status === "ok") previous = text
            return saved
        })
    }
    globalThis.fieldNotes = {
        notebook(action, text) {
            const controller = new AbortController()
            const request = AbortSignal.any([controller.signal, signal])
            const result = action === "import"
                ? services.load("./survey.txt", AbortSignal.any([request, AbortSignal.timeout(15000)]))
                : notebookFile(action, text, request)
            return { result, cancel: () => controller.abort() }
        },
    }
    signal.addEventListener("abort", () => {
        services.close()
        delete globalThis.fieldNotes
    }, { once: true })
}
