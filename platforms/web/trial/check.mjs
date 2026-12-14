// Run inside the trial's isolated GPU namespace. Use its loopback and a disposable profile.
import { spawn } from "node:child_process"
import { createServer } from "node:http"
import { readFileSync, writeFileSync } from "node:fs"
import { setTimeout as wait } from "node:timers/promises"
const files = {
    "/": ["/trial/showcase.html", "text/html"],
    "/host.js": ["/trial/host.js", "text/javascript"],
    "/showcase.mjs": ["/showcase.mjs", "text/javascript"],
    "/showcase.wasm": ["/showcase.wasm", "application/wasm"],
}
const server = createServer((req, res) => {
    const f = files[req.url]
    if (!f) {
        res.writeHead(404).end()
        return
    }
    res.writeHead(200, { "Content-Type": f[1] }).end(readFileSync(f[0]))
})
server.listen(8787, "127.0.0.1")
const mode = process.argv[2]
const wayland = mode.startsWith("probe-wayland-")
const normal = wayland || mode === "view" || mode === "probe-default"
const probe = ["probe-default", "probe-headless"].includes(mode)
    ? "clear"
    : mode.split(wayland ? "probe-wayland-" : "probe-")[1]
const args = normal
    ? []
    : [
          "--enable-unsafe-webgpu",
          "--enable-features=Vulkan",
          "--use-angle=vulkan",
          "--ignore-gpu-blocklist",
          "--use-vulkan=native",
          "--disable-vulkan-surface",
      ]
const installed = process.argv[2] !== "view-vulkan"
const chrome = spawn(
    installed ? "/chrome/chrome" : "/browser/chrome-headless-shell",
    [
        ...(wayland
            ? [
                  "--ozone-platform=wayland",
                  "--no-startup-window",
                  "--no-first-run",
                  "--no-default-browser-check",
                  "--force-dark-mode",
              ]
            : probe && mode !== "probe-headless"
              ? ["--ozone-platform=x11", "--no-first-run", "--no-default-browser-check"]
              : ["--headless"]),
        "--no-sandbox",
        "--disable-dev-shm-usage",
        "--disable-background-networking",
        "--user-data-dir=/tmp/profile",
        "--remote-debugging-pipe",
        ...(installed ? args.filter((a) => !a.includes("unsafe") && !a.includes("ignore")) : args),
        ...(wayland ? [] : ["about:blank"]),
    ],
    { stdio: ["ignore", "ignore", "inherit", "pipe", "pipe"] },
)
let id = 0,
    buf = "",
    sessionId
const pending = new Map()
function send(method, params = {}) {
    return new Promise((resolve, reject) => {
        pending.set(++id, { resolve, reject })
        chrome.stdio[3].write(JSON.stringify({ method, params, id, sessionId }) + "\0")
    })
}
chrome.stdio[4].setEncoding("utf8").on("data", (data) => {
    buf += data
    while (buf.includes("\0")) {
        const n = buf.indexOf("\0"),
            msg = JSON.parse(buf.slice(0, n))
        buf = buf.slice(n + 1)
        if (msg.method === "Runtime.consoleAPICalled")
            console.log(...msg.params.args.map((a) => a.value))
        if (msg.method === "Runtime.exceptionThrown")
            console.log(msg.params.exceptionDetails.exception?.description)
        if (!msg.id) continue
        const p = pending.get(msg.id)
        pending.delete(msg.id)
        if (msg.error) p.reject(Error(msg.error.message))
        else p.resolve(msg.result)
    }
})
const size = (width, height) =>
    send("Emulation.setDeviceMetricsOverride", {
        width,
        height,
        deviceScaleFactor: 1,
        mobile: false,
    })
const captures = new Map()
const shot = async (name) => {
    await wait(400)
    const { data } = await send("Page.captureScreenshot")
    captures.set(name, Buffer.from(data, "base64"))
    return data
}
try {
    if (probe) {
        const { gpu } = await send("SystemInfo.getInfo")
        console.log("graphics", gpu.auxAttributes.glRenderer, JSON.stringify(gpu.featureStatus))
        if ((!normal || wayland) && !gpu.auxAttributes.glRenderer.includes(process.argv[3]))
            throw Error("Unexpected ANGLE device")
        const features = gpu.featureStatus
        if (
            wayland &&
            (!gpu.auxAttributes.glRenderer.includes("OpenGL") ||
                features.webgpu_on_vk_via_gl_interop !== "enabled" ||
                features.webgpu !== "enabled" ||
                features.gpu_compositing !== "enabled")
        )
            throw Error("Expected hardware WebGPU with Vulkan/GL interop")
    }
    const { targetId } = await send("Target.createTarget", {
        url: "about:blank",
        hidden: probe === "adapter",
        newWindow: wayland && probe !== "adapter",
    })
    sessionId = (await send("Target.attachToTarget", { targetId, flatten: true })).sessionId
    await send("Runtime.enable")
    if (probe) {
        console.log("starting", probe, (await send("Browser.getVersion")).product)
        if (!wayland) await send("Page.bringToFront")
    }
    await size(1340, 820)
    await send("Page.navigate", { url: "http://127.0.0.1:8787/" + (probe ? "#" + probe : "") })
    for (let i = 0; i < 100; i++) {
        await wait(100)
        if (wayland && !i) {
            const { result } = await send("Runtime.evaluate", {
                expression: "document.visibilityState",
            })
            console.log("visibility", result.value)
        }
        const { result } = await send("Runtime.evaluate", {
            expression:
                "document.querySelector('aside')?.hidden || document.querySelector('p')?.textContent",
        })
        if (result.value === true) break
        if (i === 99 || (result.value && !result.value.startsWith("Preparing")))
            throw Error(result.value)
    }
    if (probe !== "adapter") await capture()
    else console.log("Adapter and device ready")
} finally {
    chrome.kill()
    server.close()
}
async function capture() {
    const initial = await shot("studio")
    if (probe) {
        const { result } = await send("Runtime.evaluate", {
            expression: "document.querySelector('aside').hidden && document.body.dataset.completed",
        })
        if (result.value !== probe) throw Error("probe failed after submission")
        console.log("captured", probe)
    }
    if (!probe || probe === "motion") await exercise(initial)
    for (const [name, data] of captures) writeFileSync("/capture/" + name + ".png", data)
    console.log("Studio captures saved")
}
async function exercise(initial) {
    const key = (key) => send("Input.dispatchKeyEvent", { type: "keyDown", key })
    await key(" ")
    await wait(500)
    const paused = await shot("paused")
    if (initial === paused || paused !== (await shot("still"))) throw Error("motion or pause")
    await key("ArrowRight")
    if (paused === (await shot("tide"))) throw Error("scene selection")
    await size(390, 1110)
    await shot("mobile")
}
