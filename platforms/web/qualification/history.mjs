// Disposable profile on a private loopback network. The second page
// actually navigates back, so a reload cannot pass as a restored reactor.
import { spawn } from "node:child_process"
import { createServer } from "node:http"
import { readFileSync } from "node:fs"

const page = readFileSync("/consumer.html", "utf8").replace(
    "<body>",
    '<body><script src="/control.js"></script>',
)
function control() {
    const report = (message) => fetch("/report", { method: "POST", body: message })
    const observer = new MutationObserver(() => {
        const value = document.body.textContent
        if (/^(passed|failed):/.test(value)) {
            observer.disconnect()
            report(value)
        }
    })
    observer.observe(document.body, { subtree: true, childList: true })
    globalThis.verifyHistory = async (root) => {
        if (sessionStorage.launched) {
            const reasons = performance.getEntriesByType("navigation")[0].notRestoredReasons
            throw Error("document reloaded " + JSON.stringify(reasons))
        }
        sessionStorage.launched = "yes"
        let cached = false
        let hidden = false
        const events = []
        for (const name of ["pagehide", "pageshow", "visibilitychange", "freeze", "resume"])
            window.addEventListener(
                name,
                (e) => events.push([name, e.persisted, document.hidden, root.pending]),
                true,
            )
        document.addEventListener("visibilitychange", () => {
            hidden ||= document.hidden
        })
        window.addEventListener(
            "pagehide",
            (event) => {
                cached = event.persisted && !root.pending
            },
            { once: true },
        )
        const restored = new Promise((resolve) =>
            window.addEventListener("pageshow", (event) => {
                if (event.persisted) resolve()
            }),
        )
        location.assign("/away")
        await restored
        if (!cached || !hidden || !root.active || !root.pending)
            throw Error(
                "missed page suspension or restoration " +
                    JSON.stringify({
                        cached,
                        hidden,
                        active: root.active,
                        pending: root.pending,
                        events,
                    }),
            )
    }
}
const outcome = Promise.withResolvers()
const server = createServer(async (req, res) => {
    if (req.url === "/control.js")
        return res.writeHead(200, { "Content-Type": "text/javascript" }).end("(" + control + ")()")
    if (req.url === "/report" && req.method === "POST") {
        let message = ""
        for await (const chunk of req) message += chunk
        res.end()
        outcome.resolve(message)
        return
    }
    if (req.url !== "/" && req.url !== "/away") return res.writeHead(404).end()
    res.writeHead(200, { "Content-Type": "text/html" }).end(
        req.url === "/"
            ? page
            : "<!doctype html><script>onpageshow = () => history.back()</script>",
    )
})
await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve))
const browser = spawn(
    "/chrome/chrome",
    [
        "--headless",
        "--disable-gpu",
        "--no-sandbox",
        "--disable-background-networking",
        "--user-data-dir=/tmp/profile",
        "--no-first-run",
        "--no-default-browser-check",
        "http://127.0.0.1:" + server.address().port + "/",
    ],
    { stdio: "inherit" },
)
browser.once("exit", (code) => outcome.reject(Error("Chrome exited " + code)))
const timer = setTimeout(() => outcome.reject(Error("navigation timed out")), 30000)
try {
    const message = await outcome.promise
    if (!message.startsWith("passed:")) throw Error(message)
    console.log("restored", Buffer.from(message.slice(7), "base64").toString())
} finally {
    clearTimeout(timer)
    browser.kill()
    server.close()
    server.closeAllConnections()
}
