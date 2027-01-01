function report(error, record) {
    fetch(globalThis.reportURL, {
        method: "POST",
        headers: { "Content-Type": error ? "text/plain" : "application/octet-stream" },
        body: error ? String(error) : JSON.stringify(record, null, 2) + "\n",
    })
}

async function check() {
    if (!crossOriginIsolated) throw Error("Document lacks cross-origin isolation")
    const { default: create } = await import("./draw.js")
    const app = await create({ onAbort: reason => report("Wasm abort: " + reason) })
    if (!(app.HEAPU8.buffer instanceof SharedArrayBuffer)) throw Error("Unshared document Wasm")
    const channel = new Promise(resolve => { app.connected = resolve })
    if (!app._startWorker()) throw Error("pthread_create failed")
    const port = await channel
    let canvas = document.querySelector("canvas")
    function transfer() {
        const target = canvas.transferControlToOffscreen()
        port.postMessage({ target, width: canvas.width, height: canvas.height }, [target])
    }
    port.onmessage = ({ data }) => {
        if (data.error) return report(data.error + "\n" + data.stack)
        switch (data.request) {
        case "hide":
            port.postMessage({ visible: false })
            break
        case "resume":
            port.postMessage({ visible: true, width: 120, height: 48 })
            break
        case "replace": {
            const fresh = document.createElement("canvas")
            fresh.width = 96
            fresh.height = 64
            canvas.replaceWith(fresh)
            canvas = fresh
            transfer()
            break
        }
        case "done":
            port.close()
            report(null, { browser: navigator.userAgent, ...data.record })
            break
        default:
            report("Unexpected worker message")
        }
    }
    transfer()
}

addEventListener("error", event => report(event.message))
check().catch(error => report(error.stack ?? error))
