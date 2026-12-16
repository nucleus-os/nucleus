// Resolve shaped runs separately so the DOM and native solvers receive
// integral advances at the same rounding boundary.
function replay(trace, widths) {
    const numbers = trace.trim().split(/\s+/).map(Number)
    let index = 0
    const read = () => numbers[index++]
    const count = read(), wrap = read(), steps = read()
    const specs = Array.from({length: count}, () => ({
        parent: read(), width: read(), height: read(), kind: read()
    }))
    const frames = []
    let nodes = []
    function size(id, width, height) {
        const {kind, parent} = specs[id]
        const view = nodes[id]
        view.style.height = height + "px"
        if (kind === 10) {
            view.style.width = widths[width] + "px"
        } else if (kind === 8) {
            view.style.width = width + "%"
        } else if (id && specs[parent].kind === 5) {
            // Intrinsic contribution to max-content. The cell itself
            // stretches to fill the resulting shared track.
            if (kind === 3) view.firstChild.style.width = width + "px"
        } else if (kind === 4) {
            view.style.flex = "1 0 0px"
        } else {
            view.style.width = width + "px"
        }
    }
    for (let step = 0; step < steps; step++) {
        const action = read(), viewport = read(), changes = read()
        if (action === 1) {
            for (const [id, {parent, width, height, kind}] of specs.entries()) {
                const view = document.createElement("div")
                view.style.flexDirection = kind === 2 ? "column" : "row"
                if (wrap) view.style.flexWrap = "wrap"
                if (kind === 5) {
                    view.style.display = "grid"
                    view.style.gridTemplateColumns = "max-content 1fr 1fr"
                    view.style.columnGap = "8px"
                } else if (kind === 9) {
                    view.style.gridColumnEnd = "span 2"
                } else if (kind === 7) {
                    view.style.columnGap = "8px"
                } else if (id && specs[parent].kind === 7) {
                    view.style.flex = "1 1 auto"
                    if (id === 1) {
                        view.style.minWidth = "90px"
                        view.style.maxWidth = "110px"
                    }
                } else if (kind === 3 && specs[parent].kind === 5) {
                    view.append(document.createElement("div"))
                }
                nodes.push(view)
                size(id, width, height)
                ;(id ? nodes[parent] : document.body).append(view)
            }
        } else if (action === 2) {
            nodes[0].remove()
            nodes = []
            frames.push(0)
            continue
        } else if (action === 3) {
            nodes[0].prepend(nodes.at(-1))
        } else if (action === 4) {
            nodes.at(-1).remove()
        } else if (action === 5 || action === 6) {
            nodes[0].append(nodes.at(-1))
        }
        nodes[0].style.width = viewport + "px"
        for (let j = 0; j < changes; j++) size(read(), read(), read())
        const rects = nodes.filter(n => n.isConnected).map(n => n.getBoundingClientRect())
        frames.push(rects.length)
        for (const [id, rect] of rects.entries()) {
            const parent = rects[specs[id].parent]
            frames.push(rect.x - parent.x, rect.y - parent.y, rect.width, rect.height)
        }
    }
    if (nodes.length || index !== numbers.length) throw Error("incomplete replay")
    return frames.join(" ")
}

async function check() {
    const binary = Uint8Array.from(atob(font), c => c.charCodeAt(0))
    const face = await new FontFace("LayoutFixture", binary).load()
    document.fonts.add(face)
    const context = document.createElement("canvas").getContext("2d")
    context.font = "16px LayoutFixture"
    context.fontKerning = "normal"
    // Native shaping uses design units. Keep font hinting out of this comparison.
    context.textRendering = "geometricPrecision"
    const advances = labels.map(label => context.measureText(label).width)
    const widths = advances.map(Math.round)
    const geometry = Object.fromEntries(Object.entries(traces).map(([name, trace]) => [name, replay(trace, widths)]))
    document.body.textContent = "passed:" + btoa(JSON.stringify({geometry, advances, widths}))
}

check()
