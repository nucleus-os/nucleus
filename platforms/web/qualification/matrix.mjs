// Observe the unmodified page from a same-origin parent without a
// browser-specific automation API. A diagnostic is not a rendering pass.
import { spawn } from "node:child_process"
import { once } from "node:events"
import { readFileSync } from "node:fs"
import { createServer } from "node:http"

const gecko = process.argv[2] === "probe-gecko-sdk"
const result = Promise.withResolvers()
const root = "/public/apps/sdk/"
const server = createServer((req, res) => {
    if (req.url.startsWith("/report?")) {
        result.resolve(decodeURIComponent(req.url.slice(8)))
        return res.end()
    }
    if (req.url === "/") return res.writeHead(200, { "Content-Type": "text/html" }).end(`
        <iframe src="/index.html" width="800" height="600"></iframe>
        <script>
        const timer = setInterval(() => {
            const doc = document.querySelector('iframe').contentDocument
            const state = doc?.querySelector('aside')
            if (!state || (!state.hidden && state.textContent.startsWith('Preparing'))) return
            clearInterval(timer)
            const outcome = state.hidden ? 'rendered ' + doc.querySelector('main').textContent : state.textContent
            fetch('/report?' + encodeURIComponent(navigator.userAgent + ' ' + outcome))
        }, 100)
        </script>`)
    if (!/^\/(index\.html|[a-f0-9]{64}\/(site\.js|app\.wasm))$/.test(req.url)) return res.writeHead(404).end()
    const mime = { html: "text/html", js: "text/javascript", wasm: "application/wasm" }
    res.writeHead(200, { "Content-Type": mime[req.url.split(".").pop()] }).end(readFileSync(root + req.url))
}).listen(8787, "127.0.0.1")
await once(server, "listening")
const browser = spawn(gecko ? "/firefox/firefox" : "/usr/lib/x86_64-linux-gnu/webkitgtk-6.0/MiniBrowser",
    [...(gecko ? ["--no-remote", "--profile", "/tmp"] : []), "http://127.0.0.1:8787/"],
    // WebKit cannot create nested user namespaces inside the offline test sandbox.
    { stdio: "inherit", env: { ...process.env, ...(gecko ? { LD_LIBRARY_PATH: "/firefox" } :
        { WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS: "1" }) } })
browser.once("exit", code => result.reject(Error("Browser exited " + code)))
const timeout = setTimeout(() => result.reject(Error("No page result")), 20000)
try {
    const outcome = await result.promise
    console.log("Browser observation", outcome)
    if (!/rendered Count 0|Hardware WebGPU/.test(outcome)) throw Error("Unexpected browser result")
} finally {
    clearTimeout(timeout)
    browser.kill()
    server.close()
}
