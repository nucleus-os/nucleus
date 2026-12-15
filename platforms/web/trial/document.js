import { documentServices } from "./services.js"

// Project the scene's semantic nodes into the owned region. The editing
// element also serves as its accessible textbox. Never mirror secure values.
export function bindDocument(app, root, schedule) {
    const nodes = new Map()
    let projecting = false
    function dispatch(kind, target, data = {}) {
        const adapter = globalThis.nucleusDocument
        adapter.current = Object.assign(data, { kind, target })
        try {
            app._webEvent()
        } finally {
            adapter.current = null
        }
        schedule()
        return data.handled
    }
    function edit(node, id) {
        let composing = false
        let previous = ""
        function selection() {
            if (!projecting && !composing && document.activeElement === node && node.value === previous)
                dispatch("selection", id, { start: node.selectionStart, end: node.selectionEnd })
        }
        node.addEventListener("selectionchange", selection)
        // Chromium can defer selectionchange beyond the next animation
        // frame. Publish the keyboard selection before Swift projects it.
        node.addEventListener("keyup", selection)
        node.addEventListener("keydown", (event) => {
            if (event.isComposing || composing || !(event.ctrlKey || event.metaKey)) return
            const key = event.key.toLowerCase()
            if (key === "a") {
                event.preventDefault()
                node.select()
                selection()
                return
            }
            if (key !== "z" && key !== "y") return
            // The Swift editor owns history even when updating the DOM value
            // resets the browser's native undo stack.
            event.preventDefault()
            dispatch(key === "y" || event.shiftKey ? "redo" : "undo", id)
        })
        node.addEventListener("compositionstart", () => {
            selection()
            composing = true
        })
        node.addEventListener("compositionupdate", (event) => dispatch("mark", id, { text: event.data }))
        node.addEventListener("compositionend", (event) => {
            composing = false
            previous = node.value
            dispatch(event.data ? "commit" : "cancel", id, { text: event.data })
        })
        node.addEventListener("beforeinput", (event) => {
            if (event.inputType === "historyUndo" || event.inputType === "historyRedo") {
                event.preventDefault()
                dispatch(event.inputType === "historyUndo" ? "undo" : "redo", id)
            }
        })
        node.addEventListener("input", () => {
            if (composing || previous === node.value) return
            // Derive the replacement in UTF-16, including browser paste, cut
            // and deletion. Keep surrogate pairs intact at both boundaries.
            const next = node.value
            let start = 0, end = previous.length, stop = next.length
            while (start < end && previous[start] === next[start]) start++
            const low = (s, i) => s.charCodeAt(i) >= 0xdc00 && s.charCodeAt(i) <= 0xdfff
            if (low(previous, start) || low(next, start)) start--
            while (end > start && stop > start && previous[end - 1] === next[stop - 1]) {
                end--
                stop--
            }
            if (low(previous, end) || low(next, stop)) {
                end++
                stop++
            }
            previous = next
            dispatch("selection", id, { start, end })
            dispatch("commit", id, { text: next.slice(start, stop) })
        })
        return (text, start, end) => {
            if (composing) return
            previous = text
            if (node.value !== text) node.value = text
            if (node.selectionStart !== start || node.selectionEnd !== end)
                node.setSelectionRange(start, end)
        }
    }
    const services = documentServices()
    // Another tab may save between our restore and our next edit. Compare
    // the bounded snapshot while holding the same origin lock as writers.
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
    globalThis.nucleusDocument = {
        clipboard: services.clipboard,
        notebook(action, text) {
            const controller = new AbortController()
            const result = action === "import"
                ? services.load("/survey.txt", AbortSignal.any([controller.signal, AbortSignal.timeout(15000)]))
                : notebookFile(action, text, controller.signal)
            return { result, cancel: () => controller.abort() }
        },
        removeNode(id) {
            nodes.get(id)?.node.remove()
            nodes.delete(id)
        },
        project(id, role, name, focused, enabled, secure, x, y, width, height) {
            const tag = { textField: "input", staticText: "span", button: "button", image: "div" }[role]
            if (!tag || secure) return this.removeNode(id)
            if (!nodes.has(id)) {
                const node = document.createElement(tag)
                const sync = tag === "input" ? edit(node, id) : null
                if (tag === "button") node.onclick = () => dispatch("press", id)
                node.onfocus = () => { if (!projecting) dispatch("focus", id) }
                root.append(node)
                nodes.set(id, { node, sync })
            }
            const { node } = nodes.get(id)
            if (tag === "div") {
                node.setAttribute("role", "img")
                node.setAttribute("aria-label", name)
                node.hidden = !name
            } else if (tag === "input") node.setAttribute("aria-label", name)
            else if (node.textContent !== name) node.textContent = name
            if (tag !== "span") node.disabled = !enabled
            Object.assign(node.style, {
                left: x + "px", top: y + "px", width: width + "px", height: height + "px",
            })
            if (focused && document.activeElement !== node) {
                projecting = true
                try { node.focus({ preventScroll: true }) } finally { projecting = false }
            }
        },
        order(ids) {
            let before = root.firstChild
            for (const id of ids.split(" ")) {
                const item = nodes.get(id)
                if (!item) continue
                if (item.node !== before) root.moveBefore(item.node, before)
                before = item.node.nextSibling
            }
        },
        syncEditor(id, text, start, end) {
            nodes.get(id)?.sync?.(text, start, end)
        },
    }
    const scope = new AbortController()
    const options = { signal: scope.signal }
    document.addEventListener("visibilitychange", () => {
        dispatch(document.hidden ? "background" : "active")
    }, options)
    for (const type of ["keydown", "keyup"]) {
        root.addEventListener(type, (event) => {
            if (event.defaultPrevented || event.isComposing || event.key === "Tab" || event.key === "Dead") return
            const command = event.ctrlKey || event.metaKey
            // Keep browser Find, clipboard gestures and text input on the DOM path.
            if (command && ["f", "c", "v", "x", "a"].includes(event.key.toLowerCase())) return
            if (event.target instanceof HTMLInputElement && !command && event.key !== "Enter") return
            if (event.target instanceof HTMLButtonElement && ["Enter", " "].includes(event.key)) return
            if (dispatch(type, "", {
                time: event.timeStamp, code: event.code,
                ctrl: event.ctrlKey, meta: event.metaKey, shift: event.shiftKey, alt: event.altKey,
            })) event.preventDefault()
        }, options)
    }
    return {
        attach(canvas, signal) {
            const active = new Map()
            const position = (event) => {
                const rect = canvas.getBoundingClientRect()
                return {
                    x: (event.clientX - rect.left) * Math.max(320, rect.width) / rect.width,
                    y: event.clientY - rect.top, time: event.timeStamp,
                }
            }
            canvas.addEventListener("wheel", (event) => {
                if (event.ctrlKey) return
                event.preventDefault()
                const page = event.deltaMode === WheelEvent.DOM_DELTA_PAGE
                dispatch("wheel", "", {
                    ...position(event), lines: event.deltaMode === WheelEvent.DOM_DELTA_LINE,
                    dx: event.deltaX * (page ? canvas.clientWidth : 1),
                    dy: event.deltaY * (page ? canvas.clientHeight : 1),
                })
            }, { signal, passive: false })
            for (const type of ["pointerdown", "pointermove", "pointerup", "pointercancel", "lostpointercapture"]) {
                canvas.addEventListener(type, (event) => {
                    const id = event.pointerId
                    if (type === "pointerdown") {
                        if (event.button !== 0) return
                        event.preventDefault()
                        canvas.setPointerCapture(id)
                    } else if (type !== "pointermove" && !active.has(id)) return
                    const sample = {
                        ...position(event), id, tool: event.pointerType,
                        pressed: Boolean(event.buttons & 1), pressure: event.pressure,
                    }
                    if (type === "pointerdown" || (type === "pointermove" && active.has(id)))
                        active.set(id, sample)
                    else active.delete(id)
                    dispatch(type === "lostpointercapture" ? "pointercancel" : type, "", sample)
                }, { signal })
            }
            signal.addEventListener("abort", () => {
                for (const sample of active.values()) dispatch("pointercancel", "", sample)
                active.clear()
            }, { once: true })
        },
        detach() {
            services.close()
            scope.abort()
            root.replaceChildren()
            nodes.clear()
            delete globalThis.nucleusDocument
        },
    }
}
