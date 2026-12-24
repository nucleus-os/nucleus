import { documentServices } from "./services.js"

// Project the scene's semantic nodes into the owned region. The editing
// element also serves as its accessible textbox. Never mirror secure values.
export function bindDocument(app, root, typeSize, schedule) {
    const nodes = new Map()
    let projecting = false
    function focusNode(node) {
        if (document.activeElement === node) return
        projecting = true
        try { node.focus({ preventScroll: true }) } finally { projecting = false }
    }
    function dispatch(kind, target, data = {}) {
        if (scope.signal.aborted) return false
        const previous = binding.current
        binding.current = Object.assign(data, { kind, target })
        try {
            app._webEvent()
        } finally {
            binding.current = previous
        }
        schedule()
        return data.handled
    }
    function edit(node, id) {
        let composing = false
        let previous = ""
        function selection() {
            if (projecting || document.activeElement !== node || (!composing && node.value !== previous)) return
            dispatch("selection", id, { start: node.selectionStart, end: node.selectionEnd,
                backwards: node.selectionDirection === "backward", composing, length: node.value.length })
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
        return (text, start, end, backwards) => {
            if (composing) return
            previous = text
            if (node.value !== text) node.value = text
            const direction = backwards ? "backward" : "forward"
            if (node.selectionStart !== start || node.selectionEnd !== end ||
                (start !== end && node.selectionDirection !== direction))
                node.setSelectionRange(start, end, direction)
        }
    }
    const services = documentServices()
    let cursor = "default", surface
    const binding = {
        cursor(shape) {
            cursor = shape
            if (surface) surface.style.cursor = shape
        },
        fullscreen(active) {
            if (scope.signal.aborted || !document.fullscreenEnabled) return
            const target = document.documentElement
            if (active === (document.fullscreenElement === target)) return
            const request = active ? target.requestFullscreen() : document.exitFullscreen()
            request.catch(error => console.warn("Fullscreen request declined", error))
        },
        clipboard: services.clipboard,
        removeNode(id) {
            nodes.get(id)?.node.remove()
            nodes.delete(id)
        },
        live(id, mode) {
            nodes.get(id)?.node.setAttribute("aria-live", mode)
        },
        option(parent, id, name, selected, position, total, top, height) {
            const list = nodes.get(parent)
            if (!list) return
            let option = list.items.get(id)
            if (!option) {
                option = document.createElement("span")
                option.id = root.id + "-option-" + id
                option.setAttribute("role", "option")
                option.onclick = () => {
                    dispatch("focus", id)
                    dispatch("select", id)
                }
                list.items.set(id, option)
            }
            if (option.textContent !== name) option.textContent = name
            for (const [key, value] of [["selected", selected], ["posinset", position], ["setsize", total]]) {
                const attr = "aria-" + key
                if (option.getAttribute(attr) !== String(value)) option.setAttribute(attr, value)
            }
            Object.assign(option.style, { position: "absolute", left: 0, width: "100%", top: top + "px", height: height + "px" })
        },
        options(parent, ids) {
            const list = nodes.get(parent)
            if (!list) return
            const visible = new Set(ids ? ids.split(" ") : [])
            for (const [id, item] of list.items) {
                if (visible.has(id)) continue
                item.remove()
                list.items.delete(id)
            }
            let before = list.node.firstChild, active
            for (const id of visible) {
                const item = list.items.get(id)
                if (item !== before) list.node.insertBefore(item, before)
                before = item.nextSibling
                if (item.getAttribute("aria-selected") === "true") active = item.id
            }
            if (!active) list.node.removeAttribute("aria-activedescendant")
            else if (list.node.getAttribute("aria-activedescendant") !== active)
                list.node.setAttribute("aria-activedescendant", active)
        },
        project(id, role, name, focused, enabled, secure, x, y, width, height) {
            const tag = { textField: "input", staticText: "span", button: "button", image: "div", list: "div" }[role]
            if (!tag || secure) return this.removeNode(id)
            if (!nodes.has(id)) {
                const node = document.createElement(tag)
                const sync = tag === "input" ? edit(node, id) : null
                if (tag === "button") node.onclick = () => dispatch("press", id)
                node.onfocus = () => { if (!projecting) dispatch("focus", id) }
                root.append(node)
                nodes.set(id, { node, sync, items: role === "list" ? new Map() : undefined })
            }
            const { node } = nodes.get(id)
            if (role === "list") {
                node.setAttribute("role", "listbox")
                node.setAttribute("aria-label", name)
                node.tabIndex = enabled ? 0 : -1
                node.style.overflow = "clip"
            } else if (tag === "div") {
                node.setAttribute("role", "img")
                node.setAttribute("aria-label", name)
                node.hidden = !name
            } else if (tag === "input") node.setAttribute("aria-label", name)
            else if (node.textContent !== name) node.textContent = name
            if (tag !== "span") node.disabled = !enabled
            Object.assign(node.style, {
                left: x + "px", top: y + "px", width: width + "px", height: height + "px",
            })
            if (focused) focusNode(node)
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
        syncEditor(id, text, start, end, backwards, focus) {
            const item = nodes.get(id)
            if (!item?.sync) return
            if (focus) focusNode(item.node)
            item.sync(text, start, end, backwards)
        },
    }
    const scope = new AbortController()
    const options = { signal: scope.signal }
    const motion = matchMedia("(prefers-reduced-motion: reduce)")
    function environment() {
        dispatch("environment", "", {
            scale: typeSize.getBoundingClientRect().width / 16,
            reduced: motion.matches,
        })
    }
    const metrics = new ResizeObserver(environment)
    document.addEventListener("fullscreenchange", () => {
        dispatch("fullscreen", "", { active: document.fullscreenElement === document.documentElement })
    }, options)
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
                time: event.timeStamp, code: event.code, key: event.key,
                ctrl: event.ctrlKey, meta: event.metaKey, shift: event.shiftKey, alt: event.altKey,
            })) event.preventDefault()
        }, options)
    }
    return {
        binding,
        attach(canvas, signal) {
            signal = AbortSignal.any([scope.signal, signal])
            surface = canvas
            canvas.style.cursor = cursor
            metrics.observe(typeSize)
            motion.addEventListener("change", environment, { signal })
            environment()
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
            for (const type of ["pointerdown", "pointermove", "pointerup", "pointercancel", "lostpointercapture", "pointerleave"]) {
                canvas.addEventListener(type, (event) => {
                    const id = event.pointerId
                    if (type === "pointerdown") {
                        if (event.button !== 0) return
                        event.preventDefault()
                        canvas.setPointerCapture(id)
                    } else if (type === "pointerleave") {
                        if (event.pointerType === "touch" || active.has(id)) return
                    } else if (type !== "pointermove" && !active.has(id)) return
                    const sample = {
                        ...position(event), id, tool: event.pointerType,
                        pressed: Boolean(event.buttons & 1), pressure: event.pressure,
                    }
                    if (type === "pointerdown" || (type === "pointermove" && active.has(id)))
                        active.set(id, sample)
                    else active.delete(id)
                    dispatch(type === "lostpointercapture" ? "pointercancel" : type, "", sample)
                    if (event.pointerType !== "touch" && type !== "pointermove") {
                        canvas.style.cursor = cursor === "grab" && active.has(id) ? "grabbing" : cursor
                    }
                }, { signal })
            }
            signal.addEventListener("abort", () => {
                if (surface === canvas) surface = undefined
                for (const sample of active.values()) dispatch("pointercancel", "", sample)
                active.clear()
            }, { once: true })
        },
        detach() {
            metrics.disconnect()
            services.close()
            scope.abort()
            root.replaceChildren()
            nodes.clear()
        },
    }
}
