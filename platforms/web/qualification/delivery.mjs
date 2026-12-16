// Exercise the published bytes in the isolated Chrome harness. Only the
// HTTP origin changes during an update. Old immutable assets stay live.
import { createServer } from "node:http"
import { once } from "node:events"
import { existsSync, readFileSync } from "node:fs"
import { setTimeout as wait } from "node:timers/promises"

function release(name) {
    const path = "/public/apps/" + name + "/"
    if (!existsSync(path)) return
    const html = readFileSync(path + "index.html", "utf8")
    const generation = html.match(/src="\.\/([a-f0-9]{64})\/site.js"/)[1]
    return { html, generation, path, title: html.match(/<title>([^<]+)<\/title>/)[1] }
}

const initial = release("sdk")
const update = release("update")
let current = initial
let hits = 0, cancelled = false

export async function serve() {
    const server = createServer((req, res) => {
        const [fault, key, file] = req.url.split("/").slice(3)
        if (!key)
            return res.writeHead(200, { "Content-Type": "text/html", "Cache-Control": "no-store" }).end(current.html)
        const version = [initial, update].find(item => item?.generation === key)
        if (!version || !["app.wasm", "site.js"].includes(file) ||
            (fault === "missing" && file === "app.wasm")) return res.writeHead(404).end()
        hits++
        if (fault === "pending" && file === "app.wasm") {
            res.on("close", () => cancelled = true)
            res.writeHead(200, { "Content-Type": "application/wasm" })
            return res.flushHeaders()
        }
        // A complete, valid application from another generation must also
        // fail. A parser error alone cannot demonstrate integrity checking.
        const source = fault === "wrong-" + file ? update : version
        const data = readFileSync(source.path + source.generation + "/" + file)
        if (fault === file) data[0] ^= 1
        res.writeHead(200, {
            "Content-Type": file === "site.js" ? "text/javascript" :
                fault === "mime" ? "application/octet-stream" : "application/wasm",
            "Cache-Control": "public,max-age=31536000,immutable",
        }).end(data)
    }).listen(8787, "127.0.0.1")
    await once(server, "listening")
    return () => server.close()
}

export async function exercise({ send, size, shot, wayland, pageURL, edit, replay }) {
    async function evaluate(expression) {
        const { result } = await send("Runtime.evaluate", { expression, returnByValue: true })
        return result.value
    }
    async function until(condition, message) {
        for (let i = 0; i < 100; i++) {
            if (await condition()) return
            await wait(75)
        }
        throw Error(message + ": " + await evaluate("document.body.innerText"))
    }
    async function open(route = "live") {
        // Direct landmark navigation bypasses Orca's automatic Say All
        // on load. The plain URL remains the default for deployment tests.
        const url = pageURL + route + "/" + (edit ? "#semantics" : "")
        await evaluate("window.previousDocument = true")
        await send("Page.navigate", { url })
        await until(async () => {
            const state = await evaluate(`!window.previousDocument && location.href === "${url}" &&
                document.querySelector("aside")?.textContent`)
            if (!state) return false
            if (route !== "live") {
                if (!state.startsWith("Could not")) return false
                const script = route.endsWith("site.js")
                if (script !== state.includes("verified application")) throw Error("Unexpected failure " + state)
                if (await evaluate("document.querySelector('main').childElementCount"))
                    throw Error("Accepted input after failed verification")
                return true
            }
            if (!state.startsWith("Preparing")) throw Error(state)
            return evaluate(`document.title === "${current.title}" && document.querySelector("aside").hidden`)
        }, route + " startup")
    }
    await size(1340, 820)
    if (initial.title === "Landscape" && !wayland) {
        // Observe real device acquisition and submission without app hooks.
        await send("Page.enable")
        await send("Page.addScriptToEvaluateOnNewDocument", { source: `
            const request = GPUAdapter.prototype.requestDevice
            window.devices = []
            GPUAdapter.prototype.requestDevice = async function (...args) {
                const device = await request.apply(this, args)
                devices.push(device)
                const submit = device.queue.submit.bind(device.queue)
                device.queue.submit = commands => {
                    submit(commands)
                    window.submitted = device
                }
                return device
            }
        ` })
    }
    await open()
    const first = await shot("studio")
    if (replay) {
        if (initial.title !== "Landscape") throw Error("Select Landscape for the effects replay")
        return replay()
    }
    if (edit) {
        if (initial.title !== "FieldNotes") throw Error("Select Field Notes for the editing replay")
        return edit()
    }
    const has = text => evaluate(`document.querySelector("main").textContent.includes(${JSON.stringify(text)})`)
    async function click(button, expected) {
        const point = await evaluate(`[...document.querySelectorAll("button")].find(node =>
            node.textContent.trim() === ${JSON.stringify(button)})?.getBoundingClientRect().toJSON()`)
        if (!point) throw Error("Missing " + button + " in " + await evaluate("document.querySelector('main').textContent"))
        for (const type of ["mousePressed", "mouseReleased"])
            await send("Input.dispatchMouseEvent", { type, x: point.x + point.width / 2,
                y: point.y + point.height / 2, button: "left", clickCount: 1 })
        await until(() => has(expected), button)
        if (first === await shot("changed")) throw Error("No visual response to " + button)
    }
    switch (initial.title) {
        case "Counter": {
            const published = () => evaluate("document.querySelector('main input')?.value === 'Public'")
            await until(published, "initial plaintext")
            await click("Count 0", "Count 1")
            const tree = await send("Accessibility.getFullAXTree")
            if (await evaluate("!!document.querySelector('main input') || document.body.innerHTML.includes('Private sentinel')") ||
                JSON.stringify(tree).includes("Private sentinel"))
                throw Error("Secure field leaked into DOM or accessibility tree")
            await click("Count 1", "Count 2")
            await until(published, "restored plaintext")
            console.log("Secure field removal and republication passed")
            break
        }
        case "Landscape":
            await click("Pause", "Play")
            await click("Next scene", "Blue hour")
            await click("Ember", "Solstice")
            if (!wayland) {
                const paused = await shot("paused")
                if (!await evaluate("window.devices?.length === 1 && submitted === devices[0]"))
                    throw Error("Missing initial device submission")
                await evaluate("window.devices[0].destroy()")
                await until(() => evaluate("devices.length === 2 && submitted === devices[1]"), "new device submission")
                if (paused !== await shot("restored")) throw Error("Paused landscape changed after recovery")
                console.log("Landscape recovered on a new device with identical pixels")
            }
            await click("Fullscreen", "Solstice")
            await until(() => evaluate("!!document.fullscreenElement"), "enter fullscreen")
            await click("Fullscreen", "Solstice")
            await until(() => evaluate("!document.fullscreenElement"), "exit fullscreen")
            await click("Reset", "Afterglow")
            break
        case "OrbitStudio": await click("Next palette", "Lagoon"); break
        case "Pelagia":
            if (first === await shot("motion")) throw Error("No animation")
            await click("Pause", "Play")
            await click("Next", "02    /    03")
            break
        case "FieldNotes": await click("Import", "Moon jelly"); break
    }
    await size(390, 820)
    await until(() => evaluate("document.querySelector('canvas').width === 390"), "resize")
    await shot("mobile")
    console.log(initial.title, "cold load, input and resize passed")
    if (wayland) return
    const cold = hits
    await open()
    if (cold !== 2 || hits !== cold) throw Error("Unexpected asset requests " + cold + " / " + hits)
    if (initial.title === "FieldNotes") await until(() => has("Moon jelly"), "restore")
    console.log("Warm load reused both assets")
    if (update) {
        if (initial.generation === update.generation || initial.title === update.title)
            throw Error("Select a distinct update")
        current = update
        await open()
        current = initial
        await open()
        if (hits !== cold + 2) throw Error("Rollback missed cache")
        await open("wrong-site.js")
        await open("wrong-app.wasm")
        console.log("Update, rollback and cross-generation rejection passed")
    }
    for (const route of ["site.js", "app.wasm", "missing", "mime"]) await open(route)
    const before = hits
    await send("Page.navigate", { url: pageURL + "pending/" })
    await until(() => hits === before + 2, "pending request")
    // Navigation alone may park a live document in the back-forward cache.
    await evaluate("dispatchEvent(new PageTransitionEvent('pagehide', { persisted: true }))")
    await wait(120)
    if (cancelled) throw Error("Lost a suspended application")
    await evaluate("dispatchEvent(new PageTransitionEvent('pagehide', { persisted: false }))")
    await until(() => cancelled, "uncancelled startup")
    console.log("Script, Wasm, missing asset and cancellation checks passed")
}
