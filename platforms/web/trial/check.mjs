// Run inside the trial's isolated GPU namespace. Use its loopback and a disposable profile.
import { execFileSync, spawn } from "node:child_process"
import { once } from "node:events"
import { createServer } from "node:http"
import { readdirSync, readFileSync, writeFileSync } from "node:fs"
import { setTimeout as wait } from "node:timers/promises"
const app = ["land", "orbit", "pelagia", "notes", "sdk"].find((name) => process.argv[2].endsWith("-" + name)) ?? "showcase"
const delivery = app === "sdk" && await import("./delivery.mjs")
const mode = process.argv[2]
const staticNotes = mode === "probe-static-notes"
// Only fault injection and browser Find require synthetic endpoints.
// All ordinary captures load a nested deployment from an unmodified server.
const synthetic = mode === "probe-find" || (app === "notes" && !staticNotes && mode !== "probe-record-notes")
const site = "/public/apps/" + app
const generation = mode === "probe-find" || delivery ? "" : readdirSync(site).find(name => /^assets-[0-9a-f]{64}$/.test(name))
if (generation === undefined) throw Error("Missing packaged assets")
const prefix = "/" + generation + "/"
const assets = site + prefix
const originURL = "http://127.0.0.1:8787"
const pageURL = originURL + (synthetic ? "/" : "/apps/" + app + "/")
let heldSurvey
let heldModule
function fixture(req, res) {
    if (req.url === prefix + "notes.wasm" && heldModule) {
        const held = heldModule
        held.started = true
        res.on("close", () => held.closed = true)
        res.writeHead(200, { "Content-Type": "application/wasm" })
        res.flushHeaders()
        return
    }
    if (req.url === "/survey.txt" && heldSurvey) {
        const held = heldSurvey
        held.started = true
        res.on("close", () => held.closed = true)
        res.write("Incomplete survey")
        return
    }
    if (req.url === "/sample") return res.end("Tide 🌕")
    if (req.url === "/oversized") return res.end("x".repeat(65537))
    if (req.url === "/pending") {
        res.write("partial")
        return
    }
    if (mode === "probe-find" && ["/canvas", "/semantic", "/reading"].includes(req.url))
        return res.writeHead(200, { "Content-Type": "text/html" }).end(readFileSync("/trial/find.html"))
    if (app === "notes" && req.url === "/survey.txt")
        return res.writeHead(200, { "Content-Type": "text/plain" }).end(readFileSync(site + "/survey.txt"))
    if (req.url === "/" || req.url === "/?startup")
        return res.writeHead(200, { "Content-Type": "text/html" }).end(readFileSync(site + "/index.html"))
    const file = req.url.slice(prefix.length)
    const mime = { js: "text/javascript", mjs: "text/javascript", wasm: "application/wasm", txt: "text/plain" }
    if (generation && req.url.startsWith(prefix) && readdirSync(assets).includes(file))
        return res.writeHead(200, { "Content-Type": mime[file.split(".").pop()] }).end(readFileSync(assets + file))
    res.writeHead(404).end()
}
async function serve() {
    if (delivery) return delivery.serve()
    if (synthetic) {
        const server = createServer(fixture).listen(8787, "127.0.0.1")
        await once(server, "listening")
        return () => server.close()
    }
    const server = spawn("/usr/bin/python3", ["-u", "-m", "http.server", "8787",
        "--bind", "127.0.0.1", "--directory", "/public"], { stdio: ["ignore", "pipe", "inherit"] })
    await Promise.race([once(server.stdout, "data"), once(server, "exit").then(() => {
        throw Error("Static server failed to start")
    })])
    return () => server.kill()
}
const stopServer = await serve()
const recording = mode === "probe-record-notes"
const pacing = mode.endsWith("-pace-pelagia")
const endurance = mode === "probe-endurance-pelagia"
const orca = mode.startsWith("probe-orca-")
const ime = mode.startsWith("probe-ime-")
const traced = Promise.withResolvers()
const wayland = mode.startsWith("probe-wayland-")
const normal = wayland || mode === "view" || mode === "probe-default" || mode === "probe-find"
const probe = ["probe-default", "probe-headless"].includes(mode)
    ? "clear"
    : mode.split(wayland ? "probe-wayland-" : "probe-")[1]?.replace(/^(pace|endurance|orca|ime|static)-/, "")
const args = recording ? ["--disable-gpu"] : normal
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
let reader
if (ime || orca) execFileSync("dbus-uuidgen", ["--ensure"])
if (ime) {
    execFileSync("ibus-daemon", ["--daemonize", "--panel=disable", "--config=disable"], { stdio: "inherit" })
    for (let attempt = 0; ; ++attempt) {
        await wait(100)
        try {
            execFileSync("ibus", ["engine", "xkb:us::eng"], { timeout: 2000 })
            break
        } catch (error) {
            if (attempt === 19) throw error
        }
    }
}
if (orca) {
    reader = spawn("orca", ["--debug-file=/tmp/orca.log"], { stdio: "inherit" })
    await waitForSpeech(lines => lines.some(line => line.includes("Screen reader on")))
}
async function waitForSpeech(matches) {
    for (let attempt = 0; attempt < 100; ++attempt) {
        await wait(100)
        if (reader.exitCode !== null) throw Error("Orca exited")
        try {
            const lines = readFileSync("/tmp/orca.log", "utf8").split("\n")
                .filter(line => line.includes("SPEECH OUTPUT:"))
            const found = matches(lines)
            if (found || attempt === 99) writeFileSync("/capture/speech.log", lines.join("\n"))
            if (found) return lines
        } catch (error) {
            if (error.code !== "ENOENT") throw error
        }
    }
    writeFileSync("/capture/orca-failure.log", readFileSync("/tmp/orca.log"))
    throw Error("Expected Orca speech missing")
}
const launch = () => spawn(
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
        ...(orca ? ["--force-renderer-accessibility"] : []),
        ...(orca || ime ? ["--password-store=basic"] : []),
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
let chooser
const exceptions = []
function send(method, params = {}) {
    return new Promise((resolve, reject) => {
        pending.set(++id, { resolve, reject })
        chrome.stdio[3].write(JSON.stringify({ method, params, id, sessionId }) + "\0")
    })
}
function receiveChrome(data) {
    buf += data
    while (buf.includes("\0")) {
        const n = buf.indexOf("\0"),
            msg = JSON.parse(buf.slice(0, n))
        buf = buf.slice(n + 1)
        if (msg.method === "Tracing.tracingComplete") traced.resolve(msg.params)
        if (msg.method === "Page.fileChooserOpened") chooser?.resolve(msg.params.backendNodeId)
        if (msg.method === "Runtime.consoleAPICalled")
            console.log(...msg.params.args.map((a) => a.value))
        if (msg.method === "Runtime.exceptionThrown") {
            exceptions.push(msg.params.exceptionDetails.exception?.description ?? msg.params.exceptionDetails.text)
            console.log(msg.params.exceptionDetails.exception?.description)
        }
        if (!msg.id) continue
        const p = pending.get(msg.id)
        pending.delete(msg.id)
        if (msg.error) p.reject(Error(msg.error.message))
        else p.resolve(msg.result)
    }
}
let chrome = launch()
chrome.stdio[4].setEncoding("utf8").on("data", receiveChrome)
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
        if (!recording && (!normal || wayland) && !gpu.auxAttributes.glRenderer.includes(process.argv[3]))
            throw Error("Unexpected ANGLE device")
        const features = gpu.featureStatus
        if (recording && features.webgpu !== "disabled_off") throw Error("Expected WebGPU disabled")
        if (
            wayland &&
            (!gpu.auxAttributes.glRenderer.includes("OpenGL") ||
                features.webgpu_on_vk_via_gl_interop !== "enabled" ||
                features.webgpu !== "enabled" ||
                features.gpu_compositing !== "enabled")
        )
            throw Error("Expected hardware WebGPU with Vulkan/GL interop")
    }
    await attach()
    if (mode === "probe-notes") await exerciseHostLifetime()
    if (delivery) {
        await delivery.exercise({
            send, size, shot, wayland, pageURL, edit: orca || ime ? exerciseNotes : null,
            replay: mode === "probe-landscape-sdk" ? landscape : null,
        })
        if (exceptions.length) throw Error(exceptions.join("\n"))
        for (const [name, data] of captures) writeFileSync("/capture/" + name + ".png", data)
    } else if (probe === "find") await exerciseFind()
    else await openApp()
    if ((recording || probe === "notes") && exceptions.length) throw Error(exceptions.join("\n"))
} finally {
    chrome.kill()
    reader?.kill()
    stopServer()
}
async function attach() {
    const { targetId } = await send("Target.createTarget", {
        url: "about:blank",
        ...(probe === "adapter" ? { hidden: true, background: true } : { newWindow: wayland }),
    })
    sessionId = (await send("Target.attachToTarget", { targetId, flatten: true })).sessionId
    await send("Runtime.enable")
    if (probe) {
        console.log("starting", probe, (await send("Browser.getVersion")).product)
        if (!wayland) await send("Page.bringToFront")
    }
}
async function exerciseHostLifetime() {
    heldModule = {}
    async function until(key) {
        for (let i = 0; i < 100; ++i) {
            if (heldModule[key]) return
            await wait(100)
        }
        throw Error("Wasm request never " + key)
    }
    // A fragment change alone reuses the terminal document. Force the
    // following launch to navigate to a new document on the same origin.
    await send("Page.navigate", { url: "http://127.0.0.1:8787/?startup#startup" })
    await until("started")
    await exerciseGraphicsLifetime()
    // Exercise the real scheduler before Wasm, Swift or a GPU frame is ready.
    const { result, exceptionDetails } = await send("Runtime.evaluate", {
        expression: `import("${prefix}application.js").then(async ({applicationLifetime, frameRequests}) => {
            const owner = applicationLifetime()
            const turn = () => new Promise(resolve => requestAnimationFrame(resolve))
            const hide = persisted => dispatchEvent(new PageTransitionEvent("pagehide", { persisted }))
            let available = false, frames = 0
            const clock = frameRequests(owner.signal, () => available, () => {
                ++frames
                if (frames === 1) {
                    available = false
                    clock.request()
                }
            }, error => { throw error })
            clock.request()
            clock.request()
            await turn()
            if (frames) throw Error("Rendered without capacity")
            available = true
            clock.resume()
            clock.resume()
            await turn()
            await turn()
            if (frames !== 1) throw Error("Lost backpressure")
            hide(true)
            available = true
            clock.resume()
            await turn()
            if (frames !== 2) throw Error("Lost pending request")
            clock.request()
            hide(false)
            hide(false)
            await turn()
            return owner.signal.aborted && frames === 2 && !window.fieldNotes &&
                !window.nucleusLaunch && !document.querySelector("main").childElementCount
        })`,
        awaitPromise: true,
    })
    if (!result.value) throw Error(exceptionDetails?.exception?.description ?? "Inactive startup retained work")
    await until("closed")
    heldModule = undefined
    console.log("Frame coalescing, backpressure and startup cancellation passed")
}
// Force queue ordering and surface rejection independently of GPU timing.
// The application replay that follows still requires the hardware adapter.
async function exerciseGraphicsLifetime() {
    async function exercise() {
        const { drawInto, graphiteSession } = await import(new URL("graphite.js", document.querySelector("script[type=module]").src))
        const { canvasSurface } = await import(new URL("canvas.js", document.querySelector("script[type=module]").src))
        const fences = []
        let polls = 0, releases = 0, destroyed = 0
        const device = () => ({
            queue: { onSubmittedWorkDone() {
                const work = Promise.withResolvers()
                fences.push(work)
                return work.promise
            } },
            destroy() { ++destroyed },
            limits: { maxTextureDimension2D: 2048 },
        })
        const app = {
            _startDrawing: () => true,
            _pollDrawing() { ++polls; return true },
            _releaseWebImages() { ++releases },
        }
        const original = device()
        const renderer = graphiteSession(app, original, {}, 2)
        const first = renderer.fence()
        const second = renderer.fence()
        if (renderer.available) throw Error("Exceeded queue bound")
        fences[1].resolve()
        if (!await second) throw Error("Lost newer completion")
        fences[0].resolve()
        if (await first) throw Error("Published older completion")
        const stale = renderer.fence()
        await renderer.replace(original, async () => device())
        const before = polls
        fences[2].resolve()
        if (await stale || polls !== before || renderer.generation !== 2 || releases !== 1)
            throw Error("Retired work reached the replacement")
        const acquiring = Promise.withResolvers()
        const replacement = renderer.replace(renderer.device, () => acquiring.promise)
        renderer.close()
        acquiring.resolve(device())
        if (await replacement || destroyed !== 1 || renderer.available) throw Error("Late device survived shutdown")

        const element = document.createElement("canvas")
        element.style.cssText = "width:400px;height:200px;position:absolute;visibility:hidden"
        document.body.append(element)
        let configured = 0
        const texture = {}
        element.getContext = () => ({
            configure() { ++configured }, unconfigure() {}, getCurrentTexture: () => texture,
        })
        let requests = 0
        const surface = canvasSurface(element, () => ++requests, () => {}, 320)
        surface.connect()
        const reject = () => surface.submit(original, target => drawInto(app, target, () => -4))
        if (reject() !== undefined || requests !== 2 || app.target) throw Error("Invalid surface retry")
        let failure
        try { reject() } catch (error) { failure = error }
        surface.detach()
        element.remove()
        if (!failure?.message.includes("after reconfiguration") || configured !== 2 || requests !== 2)
            throw Error("Unbounded surface retry")
        return true
    }
    const { result, exceptionDetails } = await send("Runtime.evaluate", {
        expression: "(" + exercise + ")()", awaitPromise: true,
    })
    if (!result.value) throw Error(exceptionDetails?.exception?.description ?? "Graphics lifecycle failed")
    console.log("Queue ordering, stale completion, late device retirement and bounded retry passed")
}
async function openApp() {
    await size(1340, 820)
    const hash = pacing ? "#pace-pelagia" : probe ? "#" + probe : ""
    await send("Page.navigate", { url: pageURL + hash })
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
    if (recording) await exerciseRecording()
    else if (probe !== "adapter") await capture()
    else console.log("Adapter and device ready")
}
async function exerciseRecording() {
    const state = async () => {
        const { result } = await send("Runtime.evaluate", {
            expression: `(() => {
                const canvas = document.querySelector("canvas")
                return { frames: +canvas.dataset.frames,
                    width: +canvas.dataset.width, ops: +canvas.dataset.ops,
                    text: document.querySelector("input")?.value,
                    running: document.querySelector("aside").hidden }
            })()`, returnByValue: true,
        })
        return result.value
    }
    const adapter = await send("Runtime.evaluate", {
        expression: "(async () => !!(await navigator.gpu?.requestAdapter()))()", awaitPromise: true,
    })
    if (adapter.result.value !== false) throw Error("Unexpected WebGPU adapter")
    const first = await state()
    if (!(first.ops > 0 && first.frames > 0 && first.width === 1340))
        throw Error("Expected recording without WebGPU " + JSON.stringify(first))
    for (const type of ["mousePressed", "mouseReleased"])
        await send("Input.dispatchMouseEvent", { type, x: 400, y: 165, button: "left", clickCount: 1 })
    await wait(250)
    await send("Input.insertText", { text: "coral" })
    await wait(250)
    const edited = await state()
    if (!edited.text?.includes("coral") || !(edited.frames > first.frames))
        throw Error("Recording input failed " + JSON.stringify(edited))
    await size(390, 820)
    await wait(400)
    const mobile = await state()
    if (!mobile.running || !(mobile.width === 390 && mobile.ops > 0 && mobile.frames > edited.frames))
        throw Error("Recording resize failed " + JSON.stringify(mobile))
    await send("Runtime.evaluate", { expression: "window.dispatchEvent(new PageTransitionEvent('pagehide'))" })
    await size(800, 820)
    await wait(250)
    const closed = await state()
    if (closed.frames !== mobile.frames || closed.text !== undefined)
        throw Error("Recording host remained active after detach")
    console.log("WebGPU disabled, recorded Field Notes operations", first.ops, edited.ops, mobile.ops)
}
async function exerciseFind() {
    const bar = (key) => execFileSync("/find-bar", [key], { maxBuffer: 8 * 1024 * 1024 })
    for (const variant of ["canvas", "semantic", "reading"]) {
        await send("Page.navigate", { url: "http://127.0.0.1:8787/" + variant + "#" + variant })
        await wait(500)
        const capture = async (step) => {
            await wait(450)
            const image = bar("capture")
            writeFileSync("/capture/" + variant + "-" + step + ".png", image)
            const { result } = await send("Runtime.evaluate", {
                expression: `JSON.stringify([document.activeElement.tagName, document.hasFocus(),
                    document.querySelector("section").scrollTop, getSelection().toString()])`,
            })
            console.log("Find", variant, step, result.value)
        }
        bar("search")
        await capture(0)
        if (variant !== "canvas") {
            for (let step = 1; step <= 5; step++) {
                bar("next")
                await capture(step)
            }
            bar("previous")
            await capture("reverse")
            for (const [step, expression] of [
                ["resize", 'document.querySelector("section").style.height = "210px"'],
                ["edit", 'document.querySelector("section div").textContent = "Edited"'],
                ["remove", 'document.querySelectorAll("section")[1].remove()'],
            ]) {
                await send("Runtime.evaluate", { expression })
                bar("next")
                await capture(step)
            }
        }
        bar("escape")
        await capture("dismiss")
    }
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
    if (probe === "land" || probe === "reference") await landscape()
    if (probe === "orbit") await exerciseOrbit(initial)
    if (staticNotes) await exerciseStaticNotes()
    else if (probe === "notes") await exerciseNotes()
    if (endurance) await exerciseLifetime()
    else if (pacing) await measurePelagia()
    else if (probe === "pelagia") await exercisePelagia(initial)
    for (const [name, data] of captures) writeFileSync("/capture/" + name + ".png", data)
    console.log("Studio captures saved")
}
async function exerciseStaticNotes() {
    await size(390, 820)
    await wait(400)
    for (const type of ["mousePressed", "mouseReleased"])
        await send("Input.dispatchMouseEvent", { type, x: 305, y: 308, button: "left", clickCount: 1 })
    const sample = readFileSync(site + "/survey.txt", "utf8").trimEnd()
    async function restored() {
        for (let i = 0; i < 60; ++i) {
            await wait(100)
            const { result } = await send("Runtime.evaluate", {
                expression: `document.querySelector("aside")?.hidden &&
                    [...document.querySelectorAll("main span")].some(el => el.textContent === ${JSON.stringify(sample)})`,
            })
            if (result.value) return
        }
        throw Error("Missing packaged survey after import or reload")
    }
    await restored()
    await send("Runtime.evaluate", { expression: "window.beforeReload = true" })
    await send("Page.reload")
    for (let i = 0; ; i++) {
        await wait(100)
        const { result } = await send("Runtime.evaluate", { expression: "!window.beforeReload" })
        if (result.value) break
        if (i === 59) throw Error("Static document did not reload")
    }
    await restored()
    console.log("Static Field Notes import and reload passed", pageURL)
}
async function exerciseNotes() {
    async function state() {
        await wait(250)
        const { result } = await send("Runtime.evaluate", {
            expression: `(() => {
                const field = document.querySelector("input")
                return {
                    active: document.activeElement === field,
                    text: field?.value, caret: field?.selectionStart, end: field?.selectionEnd,
                    direction: field?.selectionDirection,
                    name: field?.getAttribute("aria-label"),
                    labels: [...document.querySelectorAll("main span")].map(n => n.textContent),
                    status: document.querySelector("aside").hidden,
                }
            })()`,
            returnByValue: true,
        })
        if (!result.value.status) throw Error("Application stopped")
        return result.value
    }
    const click = async (x, y) => {
        for (const type of ["mousePressed", "mouseReleased"])
            await send("Input.dispatchMouseEvent", { type, x, y, button: "left", clickCount: 1 })
    }
    if (!delivery) await exerciseServices()
    await click(400, 165)
    const field = await state()
    if (!field.active || field.name !== "Observation") throw Error("Missing editor focus")
    if (ime) await exerciseSystemIME(state)
    const { nodes } = await send("Accessibility.getFullAXTree")
    for (const [role, name] of [["textbox", "Observation"], ["button", "Add note"]]) {
        if (nodes.filter(n => n.role.value === role && n.name?.value === name).length !== 1)
            throw Error("Missing or duplicate " + role)
    }
    await send("Input.imeSetComposition", { text: "ab", selectionStart: 2, selectionEnd: 2 })
    await send("Input.imeSetComposition", { text: "", selectionStart: 0, selectionEnd: 0 })
    if ((await state()).text !== "") throw Error("Composition cancellation")
    const text = "Café 🌕 e\u0301"
    await send("Input.imeSetComposition", { text: "Cafe", selectionStart: 4, selectionEnd: 4 })
    await send("Input.insertText", { text })
    const edit = await state()
    if (edit.text !== text || edit.caret !== text.length) throw Error("UTF-16 editing failed")
    async function shortcut(code, key, windowsVirtualKeyCode, modifiers = 0) {
        for (const type of ["keyDown", "keyUp"])
            await send("Input.dispatchKeyEvent", { type, key, code, windowsVirtualKeyCode, modifiers })
    }
    if (orca) {
        // Orca emits the control name, role and mode as separate utterances.
        const announcement = async (after, name, role) => {
            const spoken = (lines, text) => lines.slice(after)
                .filter(line => line.includes("SPEECH OUTPUT: '" + text + "'"))
            const lines = await waitForSpeech(lines => spoken(lines, name).length && spoken(lines, role).length)
            if (spoken(lines, name).length !== 1) throw Error("Duplicate announcement for " + name)
            return lines.length
        }
        const entry = await announcement(0, "Observation", "entry")
        await shortcut("Tab", "Tab", 9)
        const button = await announcement(entry, "Add note", "button")
        await shortcut("Tab", "Tab", 9, 8)
        if (!(await state()).active) throw Error("Tab did not return to the editor")
        await announcement(button, "Observation", "entry")
    }
    await shortcut("KeyZ", "z", 90, 2)
    if ((await state()).text !== "") throw Error("Undo failed")
    await shortcut("KeyZ", "Z", 90, 10)
    if ((await state()).text !== text) throw Error("Redo failed")
    await click(965, 164)
    const notes = await state()
    if (!notes.labels.includes(text) || !notes.labels.includes("13 observations"))
        throw Error("Uncommitted edit")
    const before = await shot("added")
    await send("Input.dispatchMouseEvent", {
        type: "mouseWheel", x: 480, y: 440, deltaX: 0, deltaY: 160,
    })
    if (before === (await shot("scroll"))) throw Error("No scroll")
    const scrolled = await state()
    if (!delivery) await replaceDevice()
    if (JSON.stringify((await state()).labels) !== JSON.stringify(scrolled.labels))
        throw Error("Changed mounted rows on device replacement")
    await send("Input.dispatchMouseEvent", {
        type: "mouseWheel", x: 480, y: 440, deltaX: 0, deltaY: -320,
    })
    if (!(await state()).labels.includes(text)) throw Error("Device loss dropped note")
    await size(390, 820)
    await click(80, 165)
    await send("Input.insertText", { text: "Second entry" })
    await shortcut("Enter", "Enter", 13)
    const narrow = await state()
    if (!narrow.labels.includes("Second entry") || !narrow.labels.includes("14 observations"))
        throw Error("Narrow layout submission")
    await shot("mobile")
    await exerciseNavigation(shortcut, state)
    await send("Emulation.setTouchEmulationEnabled", { enabled: true })
    await send("Input.dispatchTouchEvent", { type: "touchStart", touchPoints: [{ x: 306, y: 217 }] })
    await send("Input.dispatchTouchEvent", { type: "touchCancel", touchPoints: [] })
    await send("Emulation.setTouchEmulationEnabled", { enabled: false })
    await shot("touch-cancel")
    const toggle = async (count) => {
        const { result } = await send("Runtime.evaluate", {
            expression: `(() => {
                const button = [...document.querySelectorAll("main button")].find(
                    b => b.textContent.includes("cover"))
                for (let i = 0; i < ${count}; ++i) button.click()
                return true
            })()`,
        })
        if (!result.value) throw Error("Missing accessible cover action")
    }
    // Hide, request and cancel again before the next frame can publish.
    await toggle(3)
    await shot("cancelled")
    await toggle(1)
    await shot("reloaded")
    if ((await state()).labels.some(label => label.includes("Bioluminescence")))
        throw Error("Expected an unmounted final note")
    await click(85, 164)
    await send("Input.insertText", { text: "draft" })
    await click(66, 264)
    const search = await state()
    if (!search.active || search.name !== "Find observation") throw Error("Missing search field " + JSON.stringify(search))
    await send("Input.insertText", { text: "BIOLUM" })
    const found = await state()
    if (!found.labels.includes("1 of 1") || !found.labels.some(label => label.includes("Bioluminescence")))
        throw Error("Missing virtual search result " + JSON.stringify(found))
    await shot("match")
    await shortcut("KeyA", "a", 65, 2)
    await send("Input.insertText", { text: "the " })
    if (!(await state()).labels.includes("1 of 3")) throw Error("Missing repeated matches " + JSON.stringify(await state()))
    for (const expected of [2, 3, 1]) {
        await shortcut("Enter", "Enter", 13)
        if (!(await state()).labels.includes(expected + " of 3")) throw Error("Search traversal failed")
    }
    await shortcut("KeyA", "a", 65, 2)
    await send("Input.insertText", { text: "empty result" })
    if (!(await state()).labels.includes("No matches")) throw Error("Stale search result")
    await click(66, 264)
    if ((await state()).text !== "draft") throw Error("Search changed draft")
    const permission = setting => send("Browser.setPermission", {
        origin: "http://127.0.0.1:8787", permission: { name: "clipboard-read" }, setting,
    })
    // Observe the real adapter without supplying clipboard data. Record
    // whether Swift reaches it before pointer dispatch leaves the canvas.
    if (!delivery) await send("Runtime.evaluate", {
        expression: `(() => {
            const clipboard = nucleusDocument.clipboard
            let dispatching = false
            window.clipboardStarts = []
            window.addEventListener("pointerup", () => dispatching = true, true)
            window.addEventListener("pointerup", () => dispatching = false)
            nucleusDocument.clipboard = (action, text) => {
                if (dispatching && navigator.userActivation.isActive) clipboardStarts.push(action)
                return clipboard(action, text)
            }
        })()`,
    })
    await permission("granted")
    await click(180, 266)
    if (!(await state()).labels.includes("Copied")) throw Error("Copy failed " + JSON.stringify(await state()))
    await shortcut("KeyA", "a", 65, 2)
    await send("Input.insertText", { text: "replace" })
    await shortcut("KeyA", "a", 65, 2)
    const selection = await state()
    if (selection.text !== "replace" || selection.caret !== 0 || selection.end !== 7)
        throw Error("Bad paste selection " + JSON.stringify(selection))
    await click(300, 266)
    const pasted = await state()
    if (!pasted.labels.includes("Pasted") || pasted.text !== "draft")
        throw Error("Paste failed " + JSON.stringify(pasted))
    await permission("denied")
    await click(300, 266)
    const denied = await state()
    if (!denied.labels.includes("Clipboard unavailable") || denied.text !== "draft")
        throw Error("Clipboard revocation failed " + JSON.stringify(denied))
    if (delivery) {
        // A programmatic press after transient activation expires must
        // preserve the draft when the browser refuses clipboard access.
        await permission("granted")
        await click(180, 266)
        if (!(await state()).labels.includes("Copied")) throw Error("Clipboard grant did not recover")
        await permission("denied")
        const expired = await send("Runtime.evaluate", {
            expression: `(async () => {
                for (let i = 0; i < 90 && navigator.userActivation.isActive; ++i)
                    await new Promise(resolve => setTimeout(resolve, 100))
                if (navigator.userActivation.isActive) return false
                Array.from(document.querySelectorAll("button")).find(b => b.textContent === "Paste").click()
                return true
            })()`, awaitPromise: true,
        })
        const inactive = await state()
        if (!expired.result.value || !inactive.labels.includes("Clipboard unavailable") || inactive.text !== "draft")
            throw Error("Expired clipboard action changed the draft")
        console.log("Packaged Field Notes editing, accessibility, scroll, search and clipboard checks passed")
        return
    }
    const starts = await send("Runtime.evaluate", { expression: 'clipboardStarts.join(",")' })
    if (starts.result.value !== "write,read,read")
        throw Error("Missed clipboard activation " + starts.result.value)
    await exerciseNotebook(click, state, text)
    const detached = await send("Runtime.evaluate", {
        expression: `(async () => {
            const region = document.querySelector("main")
            const initial = region.firstChild
            const clipboard = nucleusDocument.clipboard
            const hide = persisted => dispatchEvent(new PageTransitionEvent("pagehide", { persisted }))
            hide(true)
            if (!initial || initial !== region.firstChild) return false
            hide(false)
            return !region.childElementCount && !globalThis.nucleusDocument && !globalThis.fieldNotes &&
                !globalThis.nucleusLaunch &&
                (await clipboard("read")).status === "cancelled"
        })()`,
        awaitPromise: true,
    })
    if (!detached.result.value) throw Error("Document did not detach cleanly")
    console.log("Field Notes editing, accessibility, scrolling and recovery passed")
}
async function exerciseSystemIME(state) {
    // Only XTest sends keys here. DevTools observes the resulting document.
    await send("Runtime.evaluate", { expression: `{
        const input = document.querySelector("input")
        window.imeEnds = []
        input.addEventListener("compositionend", e => imeEnds.push(e.data))
    }` })
    for (const [key, expected] of [
        ["unicode", "u1f315"], ["escape", ""], ["unicode", "u1f315"], ["next", "🌕"], ["undo", ""],
    ]) {
        execFileSync("/find-bar", [key])
        for (let attempt = 0; ; ++attempt) {
            const { active, text, caret } = await state()
            if (active && text === expected && caret === expected.length) break
            if (attempt === 30) throw Error("IBus " + key + " produced " + JSON.stringify({active, text, caret}))
        }
    }
    const { result } = await send("Runtime.evaluate", { expression: "imeEnds", returnByValue: true })
    if (JSON.stringify(result.value) !== JSON.stringify(["", "🌕"])) throw Error("Unexpected IBus commits " + result.value)
    console.log("IBus Unicode preedit, cancellation, commit and undo passed")
}
async function exerciseNavigation(shortcut, state) {
    async function inspect() {
        await wait(100)
        const { result } = await send("Runtime.evaluate", {
            expression: `(() => {
                const focus = document.activeElement
                const list = document.querySelector('[role="listbox"]')
                const options = [...document.querySelectorAll('[role="option"]')]
                return {
                    focus: focus.getAttribute("aria-label") || (focus.tagName === "BUTTON" ? focus.textContent : focus.tagName),
                    first: options[0]?.id, size: options[0]?.getAttribute("aria-setsize"),
                    count: options.length, active: list?.getAttribute("aria-activedescendant"),
                    selected: options.find(n => n.getAttribute("aria-selected") === "true")?.textContent,
                }
            })()`,
            returnByValue: true,
        })
        return result.value
    }
    const order = ["Add note", "Hide cover", "Find", "Copy", "Paste", "Import", "Observations"]
    for (const name of order) {
        await shortcut("Tab", "Tab", 9)
        const item = await inspect()
        if (item.focus !== name) throw Error("Expected Tab to " + name + " " + JSON.stringify(item))
    }
    const top = await inspect()
    if (!top.first || top.size !== "14" || top.count >= 14) throw Error("Unbounded list " + JSON.stringify(top))
    const enter = orca && await waitForSpeech(lines =>
        lines.some(line => line.includes("Observations")) && lines.some(line => line.includes("List with 14 items")))
    await shortcut("End", "End", 35)
    const last = await inspect()
    if (!last.active || !last.selected?.includes("Bioluminescence") || last.first === top.first)
        throw Error("End did not reveal the final row " + JSON.stringify(last))
    await shot("keyboard-end")
    if (orca) await waitForSpeech(lines => lines.slice(enter.length).some(line => line.includes("Bioluminescence")))
    await shortcut("ArrowUp", "ArrowUp", 38)
    if (!(await inspect()).selected?.includes("Last light")) throw Error("Arrow navigation")
    await shortcut("Home", "Home", 36)
    const home = await inspect()
    if (home.active !== top.first || home.selected !== "Second entry")
        throw Error("Row identity changed " + JSON.stringify(home))
    // Use different logical and physical keys. Type-ahead follows the text.
    await shortcut("KeyQ", "p", 81)
    if ((await inspect()).selected !== "Pacific sand dollars") throw Error("List type-ahead failed")
    if (orca) await waitForSpeech(lines => lines.slice(enter.length).some(line => line.includes("Pacific sand dollars")))
    const { nodes } = await send("Accessibility.getFullAXTree")
    const selected = nodes.filter(n => n.role.value === "option" &&
        n.properties.some(p => p.name === "selected" && p.value.value))
    if (selected.length !== 1 || selected[0].name.value !== "Pacific sand dollars")
        throw Error("Selection absent from Chromium's accessibility tree")
    await shortcut("Home", "Home", 36)
    for (const name of [...order.slice(0, -1).reverse(), "Observation"]) {
        await shortcut("Tab", "Tab", 9, 8)
        if ((await inspect()).focus !== name) throw Error("Expected Shift+Tab to " + name)
    }
    if (!(await state()).active) throw Error("Focus did not return")
    const mixed = "Café 🌕 شاطئ"
    await send("Input.insertText", { text: mixed })
    await send("Runtime.evaluate", { expression: `document.querySelector("input").setSelectionRange(5, 7, "backward")` })
    await wait(120)
    await send("Emulation.setEmulatedMedia", { features: [{ name: "prefers-reduced-motion", value: "reduce" }] })
    await send("Runtime.evaluate", { expression: 'document.documentElement.style.fontSize = "24px"' })
    await shot("large-text")
    const scaled = await state()
    if (scaled.text !== mixed || !scaled.active || scaled.caret !== 5 || scaled.end !== 7 ||
        scaled.direction !== "backward") throw Error("Relayout changed the selection " + JSON.stringify(scaled))
    const dimensions = await send("Runtime.evaluate", {
        expression: `[document.querySelector("input").offsetHeight, document.querySelector('[role="option"]').offsetHeight,
            document.querySelector('[aria-live="polite"]')?.textContent]`, returnByValue: true,
    })
    if (dimensions.result.value[0] !== 53 || dimensions.result.value[1] !== 90 || !dimensions.result.value[2])
        throw Error("Text scaling or live region failed " + JSON.stringify(dimensions.result.value))
    await send("Input.imeSetComposition", { text: "か", selectionStart: 1, selectionEnd: 1 })
    await send("Input.imeSetComposition", { text: "かな", selectionStart: 1, selectionEnd: 1 })
    await size(390, 420)
    const composing = await state()
    if (composing.text !== "Café かな شاطئ" || composing.caret !== 6 || composing.end !== 6)
        throw Error("Lost preedit " + JSON.stringify(composing))
    await send("Input.insertText", { text: "é" })
    if ((await state()).text !== "Café é شاطئ") throw Error("IME replacement did not commit once")
    // Force keyup before the next rendering opportunity. It must never
    // publish a selection from the pre-undo DOM value into the restored text.
    await send("Runtime.evaluate", { expression: `(() => {
        for (const type of ["keydown", "keyup"]) {
            document.activeElement.dispatchEvent(new KeyboardEvent(type, {
                bubbles: true, cancelable: true, key: "z", code: "KeyZ", ctrlKey: true,
            }))
        }
    })()` })
    function checkUndo(undone) {
        if (undone.text !== mixed || undone.caret !== 5 || undone.end !== 7 || undone.direction !== "backward")
            throw Error("IME undo did not restore the original range " + JSON.stringify(undone))
    }
    checkUndo(await state())
    await shortcut("KeyY", "y", 89, 2)
    if ((await state()).text !== "Café é شاطئ") throw Error("IME redo did not restore the commit")
    await shortcut("KeyZ", "z", 90, 2)
    checkUndo(await state())
    await shortcut("KeyA", "a", 65, 2)
    await shortcut("Backspace", "Backspace", 8)
    await send("Runtime.evaluate", { expression: 'document.documentElement.style.fontSize = ""' })
    await send("Emulation.setEmulatedMedia", { features: [] })
    await size(390, 820)
    if ((await state()).text !== "") throw Error("Editor reset failed")
    console.log("Keyboard traversal, virtual list, text scaling and mixed-script composition passed")
}
async function exerciseNotebook(click, state, first) {
    async function expect(label) {
        let snapshot
        for (let i = 0; i < 16; i++) {
            snapshot = await state()
            if (snapshot.labels.includes(label)) return snapshot
        }
        throw Error("Expected " + label + " in " + JSON.stringify(snapshot))
    }
    const receive = () => click(305, 308)
    heldSurvey = {}
    await receive()
    await expect("Importing…")
    await receive()
    const cancelled = await expect("Cancelled")
    if (!heldSurvey.started || !heldSurvey.closed || cancelled.labels.includes("Incomplete survey"))
        throw Error("Failed to cancel the active request")
    heldSurvey = undefined
    await send("Network.emulateNetworkConditions", {
        offline: true, latency: 0, downloadThroughput: -1, uploadThroughput: -1,
    })
    try {
        await receive()
        await expect("Import failed")
    } finally {
        await send("Network.emulateNetworkConditions", {
            offline: false, latency: 0, downloadThroughput: -1, uploadThroughput: -1,
        })
    }
    const origin = "http://127.0.0.1:8787"
    const sample = readFileSync(site + "/survey.txt", "utf8").trimEnd()
    await send("Storage.overrideQuotaForOrigin", { origin, quotaSize: 1 })
    try {
        await receive()
        const full = await expect("Storage full")
        if (!full.labels.includes(sample)) throw Error("Lost the unsaved imported row")
    } finally {
        await send("Storage.overrideQuotaForOrigin", { origin })
    }
    await receive()
    await expect("Saved")
    async function reload(restart = false) {
        if (restart) {
            // A fresh process reopens only the disposable profile and origin.
            sessionId = undefined
            const closed = once(chrome, "close")
            await send("Browser.close")
            const [code] = await closed
            if (code !== 0 || pending.size || buf) throw Error("Incomplete browser shutdown")
            chrome = launch()
            chrome.stdio[4].setEncoding("utf8").on("data", receiveChrome)
            await attach()
            await size(390, 820)
            await send("Page.navigate", { url: origin + "/#notes" })
        } else await send("Page.reload", { ignoreCache: true })
        for (let i = 0; i < 100; ++i) {
            await wait(100)
            const { result } = await send("Runtime.evaluate", {
                expression: "document.querySelector('aside')?.hidden && document.body.dataset.completed",
            })
            if (result.value === "notes") return
        }
        throw Error("Field Notes did not reload")
    }
    await reload(mode === "probe-notes")
    const restored = await expect("Restored")
    if (!restored.labels.includes("15 observations") || !restored.labels.includes(first) ||
        !restored.labels.includes("Second entry") || !restored.labels.includes(sample) || restored.text !== "")
        throw Error("Reload changed saved rows or persisted the draft " + JSON.stringify(restored))
    if (mode === "probe-notes") console.log("Field Notes restored after browser restart")
    await shot("restored")
    async function evaluate(expression) {
        const { result, exceptionDetails } = await send("Runtime.evaluate", {
            expression, awaitPromise: true, returnByValue: true,
        })
        if (exceptionDetails) throw Error(exceptionDetails.exception?.description)
        return result.value
    }
    async function submit(text) {
        await evaluate(`window.addEventListener("pointerup", () => {
            window.focusAfterClick = document.activeElement.tagName
        }, { once: true })`)
        await click(85, 164)
        const tag = await evaluate("focusAfterClick")
        if (tag !== "INPUT") throw Error("DOM focus at pointer release: " + tag)
        await send("Input.insertText", { text })
        await click(300, 164)
    }
    const file = (action, text = "") => evaluate(`import("${prefix}services.js").then(
        m => m.documentServices("observations.txt").file("${action}", ${JSON.stringify(text)}))`)
    // Block the provider until two submissions share a pending write.
    await evaluate(`new Promise(held => {
        navigator.locks.request("field-notes", () => new Promise(release => {
            window.releaseNotebook = release
            held(true)
        }))
    })`)
    await submit("First pending")
    await expect("Saving…")
    await submit("Second pending")
    await expect("17 observations")
    await evaluate("releaseNotebook()")
    await expect("Saved")
    const saved = await file("read")
    if (saved.value !== [first, "Second entry", sample, "First pending", "Second pending"].join("\n"))
        throw Error("Lost or reordered a pending edit " + JSON.stringify(saved))
    await file("write", "Other tab")
    await submit("Stale")
    await expect("Changed elsewhere")
    if ((await file("read")).value !== "Other tab") throw Error("Overwrote another tab")
    await file("write", "malformed\n\nrecord")
    await reload()
    await expect("Cannot restore")
    await submit("Keep my draft")
    if ((await state()).text !== "Keep my draft" || (await file("read")).value !== "malformed\n\nrecord")
        throw Error("Failed restore lost input or allowed a write")
    await file("write", saved.value)
    await receive()
    await expect("Restored")
    if ((await expect("17 observations")).text !== "Keep my draft")
        throw Error("Restore retry discarded the draft")
    console.log("Notebook import, offline error, quota retry, reload, ordered saves and conflict checks passed")
}
async function exerciseServices() {
    const origin = "http://127.0.0.1:8787"
    async function run(check) {
        const { exceptionDetails, result } = await send("Runtime.evaluate", {
            expression: `import("${prefix}services.js").then(async ({documentServices}) => {
                const services = documentServices("provider-test.txt")
                try { return await (${check})(services) } finally { services.close() }
            })`,
            awaitPromise: true, returnByValue: true,
        })
        if (exceptionDetails) throw Error(exceptionDetails.exception?.description)
        return result.value
    }
    const expect = (actual, expected) => {
        if (JSON.stringify(actual) !== JSON.stringify(expected))
            throw Error("Services expected " + JSON.stringify(expected) + ", received " + JSON.stringify(actual))
    }
    expect(await run(owner => owner.chooseText()), { status: "denied" })
    await send("Page.enable")
    try {
        for (const [file, expected] of [
            [site + "/survey.txt", { status: "ok", value: readFileSync(site + "/survey.txt", "utf8") }],
            [null, { status: "cancelled" }],
            [assets + "notes.wasm", { status: "too-large" }],
        ]) {
            // Setting an empty file list produces no event on a fresh input.
            // Use Chrome's explicit picker cancellation instead.
            await send("Page.setInterceptFileChooserDialog", { enabled: true, cancel: !file })
            chooser = Promise.withResolvers()
            const selection = await send("Runtime.evaluate", {
                expression: `import("${prefix}services.js").then(({documentServices}) => {
                    const provider = documentServices()
                    window.chosen = provider.chooseText().finally(() => provider.close())
                })`,
                userGesture: true, awaitPromise: true,
            })
            if (selection.exceptionDetails) throw Error(selection.exceptionDetails.text)
            if (file) {
                const backendNodeId = await Promise.race([chooser.promise, wait(2000)])
                if (!backendNodeId) throw Error("Missing file chooser")
                await send("DOM.setFileInputFiles", { backendNodeId, files: [file] })
            }
            const { result } = await send("Runtime.evaluate", {
                expression: "Promise.race([chosen, new Promise(r => setTimeout(() => r('timeout'), 2000))])",
                awaitPromise: true, returnByValue: true,
            })
            if (result.value === "timeout") throw Error("No chooser result for " + file)
            expect(result.value, expected)
        }
    } finally {
        chooser = null
        await send("Page.setInterceptFileChooserDialog", { enabled: false })
    }
    console.log("Browser file selection, denial, cancellation and size limit passed")
    expect(await run(async owner => [
        await owner.load("/sample"),
        await owner.load("/missing"),
        await owner.load("/oversized"),
        await owner.load("https://example.invalid/"),
        await owner.file("read"),
        await owner.file("write", "Tide 🌕"),
        await owner.file("write", "🌕".repeat(16385)),
    ]), [
        { status: "ok", value: "Tide 🌕" }, { status: "http", code: 404 },
        { status: "too-large" }, { status: "denied" }, { status: "missing" },
        { status: "ok" }, { status: "too-large" },
    ])
    expect(await run(async owner => {
        const controller = new AbortController()
        const first = owner.load("/pending", controller.signal)
        const second = owner.load("/pending")
        await new Promise(resolve => setTimeout(resolve, 100))
        controller.abort()
        const cancelled = await first
        const live = await owner.load("/sample")
        owner.close()
        return [cancelled, live, await second, await owner.file("read")]
    }), [{ status: "cancelled" }, { status: "ok", value: "Tide 🌕" },
        { status: "cancelled" }, { status: "cancelled" }])
    const network = offline => send("Network.emulateNetworkConditions", {
        offline, latency: 0, downloadThroughput: -1, uploadThroughput: -1,
    })
    await send("Network.enable")
    // Load the module before going offline. The browser keeps the parsed
    // module in this document's module map across provider lifetimes.
    await network(true)
    try {
        expect(await run(async owner => [await owner.load("/sample"), await owner.file("read")]),
            [{ status: "failed" }, { status: "ok", value: "Tide 🌕" }])
    } finally {
        await network(false)
    }
    await send("Storage.overrideQuotaForOrigin", { origin, quotaSize: 1024 })
    try {
        expect(await run(owner => owner.file("write", "x".repeat(65536))), { status: "quota" })
    } finally {
        await send("Storage.overrideQuotaForOrigin", { origin })
    }
    expect(await run(async owner => [
        await owner.file("read"), await owner.file("remove"), await owner.file("read"),
    ]), [{ status: "ok", value: "Tide 🌕" }, { status: "ok" }, { status: "missing" }])
    console.log("Browser origin storage, quota, offline read and request cancellation passed")
}
async function exerciseLifetime() {
    const sample = async () => {
        const { result } = await send("Runtime.evaluate", {
            expression: "window.frameSample()", returnByValue: true,
        })
        const s = result.value
        if (!s || s.stopped || s.inFlight > 2 || s.submittedFrames - s.publishedFrame > 2)
            throw Error("Unhealthy frame queue " + JSON.stringify(s))
        return s
    }
    async function advance(count) {
        const first = await sample()
        const deadline = Date.now() + 90000
        let last = first
        while (last.publishedFrame - first.publishedFrame < count) {
            await wait(500)
            last = await sample()
            if (!last.visible || last.generation !== first.generation || Date.now() > deadline)
                throw Error("Unexpected loss or stalled animation " + JSON.stringify(last))
        }
        console.log("endurance", JSON.stringify(last))
        return last
    }
    await advance(600)
    const baseline = await advance(1200)
    for (let i = 0; i < 4; i++) {
        const { targetId } = await send("Target.createTarget", { url: "about:blank" })
        await wait(250)
        if ((await sample()).visible) throw Error("Tab never became hidden")
        await send("Page.setWebLifecycleState", { state: "frozen" })
        await wait(1000)
        await send("Page.setWebLifecycleState", { state: "active" })
        await send("Target.closeTarget", { targetId })
        await send("Page.bringToFront")
        await advance(120)
        await size(1920, 1080)
        await advance(600)
        await size(1340, 820)
        const current = await advance(1200)
        if (current.allocated > baseline.allocated + 16 * 1024 * 1024)
            throw Error("Unbounded live allocations " + JSON.stringify(current))
    }
    await replaceDevice()
    const end = await advance(1800)
    console.log("retained growth", end.allocated - baseline.allocated, end.heap - baseline.heap)
}
async function measurePelagia() {
    await send("Tracing.start", {
        categories: "benchmark,blink.user_timing,latencyInfo,viz,input",
        transferMode: "ReturnAsStream",
        streamFormat: "proto",
    })
    for (const width of [1920, 3840]) {
        await size(width, (width * 9) / 16)
        await wait(700)
        const marker = async (name) => {
            const { result } = await send("Runtime.evaluate", {
                expression: `performance.mark("${name}-${width}"),
                    document.querySelector("aside").hidden &&
                    document.querySelector("canvas").width === ${width} && document.visibilityState`,
            })
            if (result.value !== "visible") throw Error("Pelagia failed to display at " + width)
        }
        await marker("begin")
        for (let i = 0; i <= 61; i++) {
            const type = i === 0 ? "mousePressed" : i === 61 ? "mouseReleased" : "mouseMoved"
            await send("Input.dispatchMouseEvent", {
                type,
                x: width * (0.54 + 0.18 * Math.sin(i / 10)),
                y: width * (0.20 + 0.05 * Math.sin(i / 6)),
                button: "left",
                buttons: i === 61 ? 0 : 1,
                clickCount: 1,
            })
            await wait(40)
        }
        await marker("end")
    }
    await send("Tracing.end")
    const { stream, dataLossOccurred } = await traced.promise
    if (!stream || dataLossOccurred) throw Error("Incomplete pacing trace")
    const chunks = []
    for (;;) {
        const { data, eof, base64Encoded } = await send("IO.read", { handle: stream })
        chunks.push(Buffer.from(data, base64Encoded ? "base64" : "utf8"))
        if (eof) break
    }
    await send("IO.close", { handle: stream })
    const trace = Buffer.concat(chunks)
    if (!trace.length) throw Error("Empty pacing trace")
    writeFileSync("/capture/pace.pftrace", trace)
}
async function replaceDevice() {
    const result = await send("Runtime.evaluate", {
        awaitPromise: true,
        expression: `(async () => {
            const old = document.querySelector("canvas")
            if (old.dataset.generation !== "1") return false
            window.loseAfterSubmit()
            for (let i = 0; i < 100; i++) {
                await new Promise(resolve => setTimeout(resolve, 80))
                if (!old.isConnected && document.querySelector("canvas").dataset.generation === "2")
                    return true
            }
            return false
        })()`,
    })
    if (!result.result.value) throw Error("Device replacement failed")
}
async function exercisePelagia(initial) {
    const gesture = async (x, y, u = x, v = y) => {
        const mouse = (type, x, y, buttons) =>
            send("Input.dispatchMouseEvent", { type, x, y, button: "left", buttons, clickCount: 1 })
        await mouse("mousePressed", x, y, 1)
        if (u !== x || v !== y) await mouse("mouseMoved", u, v, 1)
        await mouse("mouseReleased", u, v, 0)
    }
    async function verify(name, expected) {
        const data = await shot(name)
        const { result } = await send("Runtime.evaluate", {
            expression: "document.querySelector('aside').hidden && Number(document.querySelector('canvas').dataset.selection)",
        })
        if (result.value !== expected) throw Error(name + " state " + result.value)
        return data
    }
    async function rejectNextTarget() {
        // A copy-only texture is valid WebGPU, but cannot back a Graphite surface.
        const injection = await send("Runtime.evaluate", {
            expression: `(() => {
                const context = document.querySelector("canvas").getContext("webgpu")
                const { device, format } = context.getConfiguration()
                context.getCurrentTexture = () => {
                    delete context.getCurrentTexture
                    return device.createTexture({ size: [1, 1], format, usage: GPUTextureUsage.COPY_SRC })
                }
                return Object.hasOwn(context, "getCurrentTexture")
            })()`,
        })
        if (!injection.result.value) throw Error("Could not inject an unusable target")
    }
    await rejectNextTarget()
    const swim = await verify("swim", 1)
    if (initial === swim || swim === (await verify("continued", 1)))
        throw Error("No motion after surface rejection")
    // Compare live allocations at one extent. Leave room for transient
    // staging and the two outstanding frames, but catch retained paths.
    const growth = await send("Runtime.evaluate", {
        awaitPromise: true,
        expression: `(async () => {
            const start = frameSample()
            while (frameSample().publishedFrame < start.publishedFrame + 180)
                await new Promise(resolve => setTimeout(resolve, 100))
            return frameSample().allocated - start.allocated
        })()`,
    })
    if (!(growth.result.value < 16 * 1024 * 1024)) throw Error("Unbounded Pelagia allocations")
    await gesture(1204, 743)
    const paused = await verify("pause", 0)
    if (paused !== (await verify("still", 0))) throw Error("Motion during pause")
    await size(3840, 2160)
    const tiled = await verify("tiled", 0)
    await replaceDevice()
    if (tiled !== (await verify("recovered", 0))) throw Error("Tiled recovery changed pixels")
    await size(1340, 820)
    if (paused !== (await verify("returned", 0))) throw Error("Resize changed paused scene")
    // The paused scene must retain the pointer-down until Swift handles it.
    await rejectNextTarget()
    await gesture(702, 306, 390, 260)
    if (paused === (await verify("guide", 2))) throw Error("No movement after drag")
    await gesture(1266, 743)
    await verify("solar", 6)
    await size(390, 1110)
    await verify("mobile", 6)
    await gesture(344, 1061)
    await verify("polar", 10)
    await gesture(282, 1061)
    const resumed = await verify("resume", 11)
    if (resumed === (await verify("moving", 11))) throw Error("No motion after resume")
    await gesture(250, 610)
    await verify("bubbles", 11)
}
async function landscape() {
    const key = async (key) => {
        const code = ({ " ": "Space", r: "KeyR", g: "KeyG" })[key] ?? key
        await send("Input.dispatchKeyEvent", { type: "keyDown", key, code })
        if (delivery) await send("Input.dispatchKeyEvent", { type: "keyUp", key, code })
    }
    const pointer = (type, x, y, buttons = 1) =>
        send("Input.dispatchMouseEvent", {
            type,
            x,
            y,
            button: "left",
            buttons,
            clickCount: 1,
        })
    const click = async (x, y) => {
        await pointer("mousePressed", x, y)
        await pointer("mouseReleased", x, y, 0)
    }
    const drag = async (x, y, u, v) => {
        await pointer("mousePressed", x, y)
        await wait(120)
        await pointer("mouseMoved", u, v)
        // The immediate-mode reference samples the cursor once per frame.
        await wait(150)
        await pointer("mouseReleased", u, v, 0)
    }
    async function verify(name, expected) {
        const data = await shot(name)
        if (delivery) {
            const { result } = await send("Runtime.evaluate", {
                expression: "document.querySelector('main').textContent",
            })
            const scene = ["Afterglow", "Blue hour", "Solstice"][expected >> 2]
            if (!result.value.includes(scene) || !result.value.includes(expected & 2 ? "Play" : "Pause"))
                throw Error(name + ": " + result.value)
            return data
        }
        const { result } = await send("Runtime.evaluate", {
            expression:
                "document.querySelector('aside').hidden && (document.querySelector('canvas').dataset.selection || 'reference')",
        })
        console.log(name, result.value)
        if (result.value !== (probe === "land" ? String(expected) : "reference")) throw Error(name)
        return data
    }
    await verify("running", 1)
    if (wayland) {
        await send("Runtime.evaluate", {
            expression: `for (const name of ["pointermove", "pointerleave", "resize", "visibilitychange"])
                window.addEventListener(name, () => console.log("pause probe", name), true)`,
        })
    }
    await click(72, 132)
    const paused = await verify("paused", 3)
    if (paused !== (await verify("still", 3))) {
        for (const name of ["paused", "still"])
            writeFileSync("/capture/" + name + ".png", captures.get(name))
        throw Error("unstable pause")
    }
    if (wayland) {
        await key("ArrowRight")
        await verify("tide", 7)
        await size(390, 1110)
        await verify("mobile", 7)
        return
    }
    // Freeze the animation clock after testing live motion. Reset starts
    // both implementations at phase zero with no change to application code.
    await send("Runtime.evaluate", {
        expression:
            "{const raf=window.requestAnimationFrame.bind(window); window.requestAnimationFrame=cb=>raf(()=>cb(0))}",
    })
    // Reset through the same control both times, including keyboard focus.
    if (probe === "land" || delivery) await click(1276, 129)
    else {
        await pointer("mouseMoved", 980, 410, 0)
        await key("r")
    }
    await verify("initial", 1)
    if (delivery) {
        // Space activates the focused Reset button in a normal application.
        await click(72, 132)
        await pointer("mouseMoved", 980, 410, 0)
    } else await key(" ")
    await verify("fixed", 3)
    await key("ArrowRight")
    await verify("tide", 7)
    await click(1230, 230)
    await verify("ember", 11)
    await click(877, 638)
    await verify("previous", 7)
    await click(926, 638)
    await verify("next", 11)
    await key("ArrowLeft")
    await verify("left", 7)
    await drag(1151, 487, 1230, 487)
    await verify("speed", 7)
    await drag(1177, 556, 1080, 556)
    await verify("height", 7)
    await drag(1112, 625, 1260, 625)
    await verify("blur", 7)
    await drag(306, 386, 640, 345)
    await verify("moved", 7)
    await click(1264, 579)
    await verify("off", 6)
    await click(1070, 625)
    await verify("disabled", 6)
    await key("g")
    await verify("on", 7)
    await click(1276, 129)
    await verify("reset", 1)
    if (delivery) await click(72, 132)
    else await key(" ")
    await size(390, 1110)
    await verify("mobile", 3)
    await click(195, 600)
    await verify("mobileTide", 7)
    await drag(120, 258, 230, 246)
    await verify("mobileMoved", 7)
    if (probe === "land") {
        await click(357, 37)
        await wait(500)
        const isFull = async () =>
            (await send("Runtime.evaluate", { expression: "!!document.fullscreenElement" })).result
                .value
        if (!(await isFull())) throw Error("fullscreen control")
        await key("f")
        await wait(500)
        if (await isFull()) throw Error("fullscreen shortcut")
        // Exercise the same terminal disconnect used on document removal.
        // A subsequent frame in this isolated probe must create a fresh root.
        await send("Runtime.evaluate", {
            expression: "window.dispatchEvent(new PageTransitionEvent('pagehide'))",
        })
        await pointer("mouseMoved", 260, 60, 0)
        await verify("recreated", 1)
    }
}
async function exerciseOrbit(initial) {
    const pointer = (type, x, y) =>
        send("Input.dispatchMouseEvent", {
            type,
            x,
            y,
            button: "left",
            buttons: type === "mouseReleased" ? 0 : 1,
            clickCount: 1,
        })
    const click = async (x, y) => {
        await pointer("mousePressed", x, y)
        await pointer("mouseReleased", x, y)
    }
    const state = async () => {
        const { result } = await send("Runtime.evaluate", {
            expression:
                "document.querySelector('aside').hidden && Number(document.querySelector('canvas').dataset.selection)",
        })
        console.log("selection", result.value)
        return result.value
    }
    if ((await state()) !== 181) throw Error("initial controls")
    await click(930, 547)
    if (initial === (await shot("lagoon")) || (await state()) !== 1181)
        throw Error("palette action")
    if (!wayland) {
        await replaceDevice()
        if ((await state()) !== 1181)
            throw Error("lost scene on device replacement")
        await shot("restored")
        if (!captures.get("restored").equals(captures.get("lagoon"))) {
            for (const name of ["lagoon", "restored"])
                writeFileSync("/capture/" + name + ".png", captures.get(name))
            throw Error("restored pixels changed")
        }
    }
    await click(1134, 474)
    await shot("guides")
    if ((await state()) !== 1180) throw Error("guide toggle")
    await pointer("mousePressed", 979, 428)
    await pointer("mouseMoved", 1110, 428)
    await pointer("mouseReleased", 1110, 428)
    await shot("drag")
    const changed = await state()
    if (changed <= 1250 || changed > 1360) throw Error("slider drag")
    for (const type of ["keyDown", "keyUp"]) {
        await send("Input.dispatchKeyEvent", { type, key: "ArrowLeft", code: "ArrowLeft" })
    }
    await shot("keyboard")
    if ((await state()) !== changed - 10) throw Error("focused slider keyboard input")
    await click(1084, 547)
    await shot("reset")
    if ((await state()) !== 181) throw Error("reset action")
    await size(390, 1110)
    await shot("mobile")
    await click(90, 685)
    await shot("mobile-lagoon")
    if ((await state()) !== 1181) throw Error("resized layout")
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
