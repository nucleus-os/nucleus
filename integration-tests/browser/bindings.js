// What the checks need from the page: the canvas's pixels, when frames stop,
// whether the page makes progress, which shaders drew, and ways to resize
// the canvas and to lose the GPU device.
export function bind(signal) {
    const canvas = () => document.querySelector("canvas")
    const channel = globalThis.browserChannel
    const drawn = new Set(), pending = new Map()
    let next = 0, frames = 0
    channel.onmessage = ({ data }) => {
        if (data.frame) return ++frames
        if (data.shader) return drawn.add(data.shader)
        const request = pending.get(data.id)
        pending.delete(data.id)
        if (data.error) request.reject(Error(data.error))
        else request.resolve(data.image)
    }
    function read(rect) {
        const id = ++next
        const request = Promise.withResolvers()
        pending.set(id, request)
        channel.postMessage({ id, rect })
        return request.promise
    }
    signal.addEventListener("abort", () => channel.close(), { once: true })
    const images = []
    globalThis.browserCheck = {
        sleep: time => new Promise(resolve => setTimeout(resolve, time)),
        frames: () => frames,
        async pixel(x, y) {
            const { data } = await read({ x, y, width: canvas().clientWidth })
            return Array.from(data)
        },
        // Keep the whole of the last frame, to compare another with.
        async keep() {
            images.push(await read())
            return images.length - 1
        },
        // In how many pixels two of those differ, by how much and where.
        difference(first, second) {
            const a = images[first], b = images[second]
            if (a.width !== b.width || a.height !== b.height)
                return { pixels: Infinity, most: 255, summary:`${a.width}x${a.height} and ${b.width}x${b.height}` }
            let pixels = 0, most = 0, left = a.width, top = a.height, right = 0, bottom = 0
            for (let i = 0; i < a.data.length; i += 4) {
                let largest = 0
                for (let c = 0; c < 4; c++) largest = Math.max(largest, Math.abs(a.data[i + c] - b.data[i + c]))
                if (!largest) continue
                const x = i / 4 % a.width, y = Math.floor(i / 4 / a.width)
                pixels++
                most = Math.max(most, largest)
                left = Math.min(left, x), top = Math.min(top, y)
                right = Math.max(right, x + 1), bottom = Math.max(bottom, y + 1)
            }
            const summary = `${pixels} pixels by up to ${most}, within (${left}, ${top}) to (${right}, ${bottom})`
            return { pixels, most, summary }
        },
        // The fragment shaders that drew, by the names of their entry points.
        shaders: () => Array.from(drawn).filter(Boolean),
        // Count independent document turns with new worker submissions.
        watch() {
            let previous = frames, advances = 0
            const timer = setInterval(() => {
                if (previous !== frames) advances++
                previous = frames
            }, 0)
            return () => { clearInterval(timer); return advances }
        },
        // Give the canvas a size in points, or nothing to have it fill the page.
        resize(width, height) {
            canvas().style.width = width ? width + "px" : ""
            canvas().style.height = height ? height + "px" : ""
        },
        loseDevice() { channel.postMessage({ lose: true }) },
        finish(failures) { globalThis.bitmeadowReport(failures) },
    }
}
