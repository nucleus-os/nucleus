// Serve only the two generated artifacts inside Collider's network namespace.
import { spawn } from "node:child_process"
import { readFileSync, writeFileSync } from "node:fs"
import { createServer } from "node:http"

const [, , task, browser] = process.argv
const binary = readFileSync("probe.wasm")
const imports = WebAssembly.Module.imports(new WebAssembly.Module(binary))
const page = `<!doctype html><script type="module">
try {
    if (!crossOriginIsolated) throw Error("isolation headers missing")
    const {default: create} = await import("./probe.mjs")
    const diagnostics = []
    const app = await create({
        print: line => diagnostics.push(line),
        onAbort: reason => fetch("/fail", {method:"POST", body:[...diagnostics, reason].join("\\n")})
    })
    if ((typeof app._countVisits === "function") !== ${task === "web.threads.swift"})
        throw Error("wrong fixture")
    const initial = app.HEAPU8.buffer.byteLength
    if (!(app.HEAPU8.buffer instanceof SharedArrayBuffer)) throw Error("private memory")
    const start = app._startProbe()
    if (start !== 0) throw Error("startup " + start)
    let result
    do {
        await new Promise(resolve => setTimeout(resolve, 1))
        try { result = app._pollProbe() }
        catch (error) { throw Error([...diagnostics, error.stack].join("\\n")) }
    } while (!result)
    if (${task !== "web.threads.snapshot"} && app.HEAPU8.buffer.byteLength <= initial) throw Error("heap did not grow")
    if (result !== 40000) throw Error("worker result " + result)
    const scenes = ${task === "web.threads.snapshot"} ? [1000, 10000].map((layers, i) => ({
        layers, baselineBytes: app._sceneMetric(4*i), peakExtraBytes: app._sceneMetric(4*i+1),
        detachedPages: app._sceneMetric(4*i+2), detachedInlineBytes: app._sceneMetric(4*i+3),
        drainTurns: app._sceneMetric(8+i)
    })) : undefined
    const next = await fetch("/pass", {method:"POST", body:JSON.stringify({
        initialBytes: initial, grownBytes: app.HEAPU8.buffer.byteLength, visits: result, scenes
    })})
    if (await next.text() === "again") location.reload()
} catch (error) {
    await fetch("/fail", {method:"POST", body:String(error.stack || error)})
}
</script>`

const runs = []
let child
function finish(error) {
    if (child.killed) return
    clearTimeout(timeout)
    if (error) console.error(error)
    process.exitCode = error ? 1 : 0
    child.kill()
    server.close()
    server.closeAllConnections()
}
const server = createServer((req, res) => {
    res.setHeader("Cross-Origin-Opener-Policy", "same-origin")
    res.setHeader("Cross-Origin-Embedder-Policy", "require-corp")
    if (req.url === "/") {
        res.setHeader("Content-Type", "text/html")
        res.end(page)
    } else if (req.url === "/probe.mjs" || req.url === "/probe.wasm") {
        res.setHeader("Content-Type", req.url.endsWith("wasm") ? "application/wasm" : "text/javascript")
        res.end(readFileSync("." + req.url))
    } else if (req.url === "/pass" && req.method === "POST") {
        let body = ""
        req.on("data", bytes => body += bytes)
        req.on("end", () => {
            runs.push(JSON.parse(body))
            if (runs.length === 1) return res.end("again")
            const record = {task, browser, runs, shared:true, wasmBytes:binary.length, imports}
            writeFileSync("record.json", JSON.stringify(record, null, 2))
            res.end("done")
            finish()
        })
    } else if (req.url === "/fail") {
        let message = ""
        req.on("data", bytes => message += bytes)
        req.on("end", () => finish(message || "abort"))
    } else res.writeHead(404).end()
})
const timeout = setTimeout(() => finish("worker timeout"), 60000)
server.listen(0, "127.0.0.1", () => {
    child = spawn("./chrome-headless-shell-linux64/chrome-headless-shell", [
        "--no-sandbox", "--disable-gpu", "--user-data-dir=/tmp/profile",
        "http://127.0.0.1:" + server.address().port
    ], {stdio:"inherit"})
    child.on("exit", () => { if (!child.killed) finish("browser exited early") })
})
