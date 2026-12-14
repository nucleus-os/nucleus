internal import NucleusGraphics
import NucleusSkiaGraphiteBridge
internal import NucleusSynchronization
internal import TrialShow

private let state = Lock(Studio())

private struct Studio: Sendable {
    var palette = 0
    var running = true
    var time: Float = 0
    var speed: Float = 0.5
    var relief: Float = 0.6
    var frost: Float = 0.35
    var lens = true
    var u: Float = 0.29
    var v: Float = 0.49
    var drag = 0
}

// Only the current synchronous call borrows the canvas. All durable state is Swift data.
@c(showPaint)
public func showPaint(_ target: UnsafeRawPointer, _ input: UnsafeRawPointer) -> Int32 {
    let canvas = unsafe target.assumingMemoryBound(to: nucleus.skia.Canvas.self).pointee
    let event = unsafe input.assumingMemoryBound(to: ShowInput.self).pointee
    return state.withLock { scene in
        let w = event.width, h = event.height
        let narrow = w < 860
        let pad: Float = narrow ? 16 : 34
        let top: Float = narrow ? 74 : 94
        let panel: Float = narrow ? w - 2 * pad : 310
        let side = narrow ? pad : w - pad - panel
        let artW = narrow ? panel : side - pad - 22
        let artH: Float = narrow ? min(490, artW * 1.05) : h - top - 130
        let bottom = top + artH
        let panelY = narrow ? bottom + 16 : top
        let panelH: Float = narrow ? 470 : artH
        let left = side + 24, right = side + panel - 24
        let span = right - left
        let thumb = (span - 16) / 3
        let base = panelY + panelH - 218
        let radius = min(artH, artW) * 0.145
        let mx = event.x, my = event.y
        let down = event.action == 1
        var result: Int32 = 0
        let accent: UInt32 = 0xffbba3ff
        let white: UInt32 = 0xfff7f7fb
        let gray: UInt32 = 0xffaaaab7
        let edge: UInt32 = 0xff303038
        func hit(_ x: Float, _ y: Float, _ width: Float, _ height: Float) -> Bool {
            let hover = mx >= x && mx < x + width && my >= y && my < y + height
            if hover { result |= 1 }
            return hover
        }
        func over(_ x: Float, _ y: Float, _ r: Float) -> Bool { hit(x - r, y - r, 2 * r, 2 * r) }
        func box(
            _ x: Float, _ y: Float, _ width: Float, _ height: Float, _ r: Float, _ argb: UInt32
        ) {
            let color = Color(
                r: Float(argb >> 16 & 255) / 255, g: Float(argb >> 8 & 255) / 255,
                b: Float(argb & 255) / 255, a: Float(argb >> 24) / 255)
            let cmd = PaintCommand(
                kind: .roundedRect, x: x, y: y, w: width, h: height, radius: r, color: color,
                antialias: true)
            unsafe PaintRasterizer.draw(
                commands: [cmd], payload: [], onto: canvas, scaleX: 1, scaleY: 1,
                resolveImage: { _ in nil }, resolveEffect: { _ in nil })
        }
        func text(
            _ string: String, _ x: Float, _ y: Float, _ size: Float, _ color: UInt32 = 0xfff7f7fb,
            _ bold: Int32 = 0, _ align: Int32 = 0
        ) {
            string.withCString { unsafe label($0, x, y, size, color, bold, align) }
        }
        let center = top / 2
        let controlsY = bottom - (narrow ? 36 : 52)
        let end = pad + artW - (narrow ? 32 : 48)
        let reset = over(right - 6, panelY + 35, 18)
        if (reset && down) || event.action == 7 { scene = Studio() }
        let prev = over(end - 49, controlsY, 21)
        let next = over(end, controlsY, 21)
        let pause = over(pad + 38, top + 38, 22)
        if (down && prev) || event.action == 4 { scene.palette = (scene.palette + 2) % 3 }
        if (down && next) || event.action == 5 { scene.palette = (scene.palette + 1) % 3 }
        if (down && pause) || event.action == 6 { scene.running.toggle() }
        if (down && hit(left, base + 88, span, 42)) || event.action == 8 { scene.lens.toggle() }
        let thumbY = panelY + 110
        for i in 0..<3 {
            if hit(left + Float(i) * (thumb + 8), thumbY, thumb, 84) && down { scene.palette = i }
        }
        for i in 0..<3 where i != 2 || scene.lens {
            let y = base + Float(i) * 69 + 15
            if hit(left - 6, y - 16, span + 12, 32) && down { scene.drag = i + 1 }
        }
        if scene.lens && over(pad + artW * scene.u, top + artH * scene.v, radius) && down {
            scene.drag = 4
        }
        if event.action == 2 { scene.drag = 0 }
        if scene.drag != 0 {
            let progress = max(0, min(1, (mx - left) / span))
            switch scene.drag {
            case 1: scene.speed = progress
            case 2: scene.relief = progress
            case 3: scene.frost = progress
            default:
                scene.u = max(0.17, min(0.83, (mx - pad) / artW))
                scene.v = max(0.25, min(0.68, (my - top) / artH))
            }
            result |= 1
        }
        if scene.running { scene.time += event.delta * scene.speed * 2 } else { result |= 2 }
        icon(0, pad + 16, center, 32, accent)
        text("Nucleus", pad + 42, center + 8, 24, white, 1)
        if !narrow {
            box(pad + 153, center - 10, 1, 20, 0, edge)
            text("Rendering lab", pad + 173, center + 6, 17, gray)
        }
        let full = over(w - pad - 17, center, 20)
        if full { result |= 4 }
        icon(6, w - pad - 17, center, 18, full ? white : gray)
        box(w - pad - 156, center - 15, 108, 30, 15, 0xff192621)
        box(w - pad - 141, center - 3, 6, 6, 3, 0xff70e7aa)
        text("WebGPU", w - pad - 125, center + 5, 14, 0xff8ceabe, 1)

        landscape(pad, top, artW, artH, Int32(scene.palette), scene.time, scene.relief, 0)
        if scene.lens {
            glass(pad + artW * scene.u, top + artH * scene.v, radius, scene.frost * 22)
        }
        box(pad + 17, top + 17, 42, 42, 21, pause ? 0x99ffffff : 0x38ffffff)
        icon(scene.running ? 2 : 3, pad + 38, top + 38, 15, white)
        let tx = pad + (narrow ? 20 : 34)
        text("0\(scene.palette+1)   /   03", tx, controlsY - (narrow ? 28 : 42), 13, 0xffe2dced, 1)
        text(
            ["Afterglow", "Blue hour", "Solstice"][scene.palette], tx, controlsY + 9,
            narrow ? 32 : 52, white, 1)
        for i in 0..<2 {
            let x = end - Float(1 - i) * 49
            box(
                x - 20, controlsY - 20, 40, 40, 20, (i == 0 ? prev : next) ? 0x66ffffff : 0x2affffff
            )
            icon(Int32(4 + i), x, controlsY, 16, white)
        }

        box(side, panelY, panel, panelH, 22, edge)
        box(side + 1, panelY + 1, panel - 2, panelH - 2, 21, 0xff19191f)
        text("Scene controls", left, panelY + 42, 20, white, 1)
        icon(1, right - 6, panelY + 35, 17, reset ? white : gray)
        box(left, panelY + 68, span, 1, 0, edge)
        text("Environment", left, panelY + 94, 14, gray)
        for i in 0..<3 {
            let x = left + Float(i) * (thumb + 8)
            if scene.palette == i { box(x - 3, thumbY - 3, thumb + 6, 64, 12, accent) }
            box(x - 1, thumbY - 1, thumb + 2, 60, 10, 0xff19191f)
            landscape(x, thumbY, thumb, 58, Int32(i), 0, 0.6, 1)
            text(
                ["Dusk", "Tide", "Ember"][i], x + thumb / 2, thumbY + 78, 13,
                scene.palette == i ? accent : gray, 1, 1)
        }
        for i in 0..<3 {
            let y = base + Float(i) * 69 + 15
            let value = [scene.speed, scene.relief, scene.frost][i]
            let enabled = i != 2 || scene.lens
            let number =
                i == 0
                ? "\(Int(value*200))%" : i == 1 ? "\(Int(value*100))%" : "\(Int(value*22)) px"
            text(
                ["Motion speed", "Wave height", "Blur radius"][i], left, y - 17, 15,
                enabled ? white : gray)
            text(number, right, y - 17, 14, enabled ? accent : gray, 1, 2)
            box(left, y - 2, span, 4, 2, 0xff39383f)
            if enabled {
                box(left, y - 2, max(1, span * value), 4, 2, accent)
                box(left + span * value - 7, y - 7, 14, 14, 7, white)
            }
        }
        let toggle = hit(left, base + 88, span, 42)
        text("Glass lens", left, base + 113, 15, toggle ? accent : white)
        box(right - 38, base + 96, 38, 22, 11, scene.lens ? accent : edge)
        box(right - (scene.lens ? 19 : 35), base + 99, 16, 16, 8, scene.lens ? 0xff211b2e : white)
        let fy = panelY + panelH + 28
        let metrics = ["Frame rate", "CPU submit", "Queue wait", "GPU cache"]
        func ms(_ n: Float) -> String { "\(Int(n)).\(Int(n*10)%10) ms" }
        let readings = [
            scene.running ? "\(Int(event.fps.rounded())) fps" : "Paused", ms(event.cpu),
            ms(event.queue), "\(Int(event.memory)) MB",
        ]
        let count: Float = narrow ? 2 : 4
        let col = (w - 2 * pad) / count
        for i in 0..<4 {
            let x = pad + Float(i % Int(count)) * col
            let y = fy + Float(i / Int(count)) * 66
            if i % Int(count) != 0 { box(x - 15, y + 4, 1, 40, 0, edge) }
            text(metrics[i], x, y + 13, 14, gray)
            text(readings[i], x, y + 42, 22, white, 1)
        }
        return result
    }
}
