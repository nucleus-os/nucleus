function require(ok, message, state) {
    if (!ok) throw Error(message + " " + JSON.stringify(state))
}

async function cpu() {
    const start = performance.now()
    const result = await fetch(globalThis.reportURL + "/usage")
    const value = await result.text()
    if (!result.ok) throw Error(value)
    // The process walk occurs between request and response. Compare CPU
    // deltas over that sampling interval, which straddles the gate.
    return { at: (start + performance.now()) / 2, ms: Number(value) }
}

function usage(before, after) {
    const interval = after.at - before.at
    const cores = (after.ms - before.ms) / interval
    require(Number.isFinite(cores) && interval > 0, "Invalid CPU sample", { before, after })
    return { interval, cores }
}

function summarize(frames, start, stop, cores, period) {
    const motion = frames.slice(0, -1)
    const times = motion.map(f => f.timing)
    const p95 = values => values.sort((a, b) => a - b)[Math.ceil(values.length * 0.95) - 1]
    const missed = times.slice(1).reduce((n, t, i) =>
        n + Math.max(0, Math.round((t.sample - times[i].sample) / period) - 1), 0)
    return {
        input: times[0].submit - start,
        interrupt: frames.at(-1).timing.submit - stop,
        encode: p95(times.map(t => t.submit - t.begin)),
        gpu: p95(times.map(t => t.gpu)),
        completion: p95(times.map(t => t.done - t.submit)),
        missed, cores,
    }
}

export async function compare(app, port, wait, canvas, region, measure, onWake) {
    const gate = new Int32Array(new SharedArrayBuffer(8))
    const raf = () => new Promise(requestAnimationFrame)
    let peak = 0
    function memory() {
        peak = Math.max(peak, app.HEAPU8.buffer.byteLength)
        return app.HEAPU8.buffer.byteLength
    }
    function press(x) {
        const start = performance.now()
        app._motionInput(start, x)
        region.querySelector("button").click()
        return start
    }
    async function publish(time, options = {}) {
        require(app._prepareUIFrame(), "No publication capacity")
        const { width, height } = canvas
        const status = app._uiFrame(width, height, 1, width, height, !!options.target, time)
        require(status === 0, "Publication failed", status)
        const ticket = app._submittedUIFrame()
        const response = wait()
        port.postMessage({ width, height, ticket, origin: performance.timeOrigin, ...options },
            options.target ? [options.target] : [])
        const result = await response
        require(result.accepted && app._completeUIFrame(result.ticket, true), "Stale result")
        memory()
        return result
    }

    const target = canvas.transferControlToOffscreen()
    const initial = await publish(await raf(), { target, gate, measure })
    const record = {}
    if (measure) {
        record.startup = initial.frame.timing.submit
        // Measure the browser's own callback interval on this desktop.
        const deltas = []
        let then = await raf()
        while (deltas.length < 30) {
            const now = await raf()
            deltas.push(now - then)
            then = now
        }
        record.period = deltas.sort((a, b) => a - b)[15]
        // Measure fresh-profile startup activity separately on the static
        // first frame. Use the same fixed warmup regardless of CPU usage.
        record.idle = []
        let previous = await cpu()
        for (let i = 0; i < 10; ++i) {
            await new Promise(resolve => setTimeout(resolve, 250))
            const current = await cpu()
            record.idle.push(usage(previous, current))
            previous = current
        }
    }

    async function trial(busy) {
        require(!document.hidden, "Invisible comparison")
        const allocated = app._allocationRequests()
        const start = press(0)
        const first = await publish(await raf(), { start: true })
        require(first.frame.moving, "No published motion", first.frame)
        const before = measure && await cpu()
        Atomics.store(gate, 1, 0)
        const begin = performance.now()
        Atomics.store(gate, 0, 1)
        // The busy turn never yields to the document event loop. A worker
        // counts only frames begun and completed wholly inside this gate.
        if (busy) {
            if (measure) {
                while (performance.now() - begin < 250) {}
            } else {
                while (Atomics.load(gate, 1) < 6 && performance.now() - begin < 5000) {}
            }
        } else if (measure) {
            await new Promise(resolve => setTimeout(resolve, 250))
        } else {
            while (Atomics.load(gate, 1) < 6 && performance.now() - begin < 5000) await raf()
        }
        Atomics.store(gate, 0, 0)
        const elapsed = performance.now() - begin
        const cost = measure && usage(before, await cpu())
        const stop = press(72)
        const interrupted = publish(await raf(), { finish: true })
        // Credit stays with the leased frame. These edits must reach Swift
        // now and coalesce into just one publication after the fence.
        for (let i = 1; i <= 64; ++i) {
            press(144 + i)
            require(!app._prepareUIFrame(), "Admitted an extra frame")
        }
        const { frames, frame, callbacks, submissions } = await interrupted
        require(!frame.moving && frame.x === 72, "Incorrect interruption", frame)
        const latest = await publish(await raf())
        require(!latest.frame.moving && latest.frame.x === 208, "Lost latest edit", latest.frame)
        const during = frames.filter(f => f.during)
        const result = {
            busy, callbacks, submissions, completed: during.length,
            positions: new Set(during.map(f => f.x)).size,
            scrolls: new Set(during.map(f => f.stripe)).size,
            imports: frames.reduce((n, f) => n + f.calls, 0),
            workerAllocations: frames.reduce((n, f) => n + f.allocations, 0),
            documentAllocations: app._allocationRequests() - allocated,
        }
        require(result.positions >= 3 && result.scrolls >= 3 && callbacks >= submissions &&
            submissions >= during.length && during.length === Atomics.load(gate, 1),
            "No independent pixels", { result, frames })
        if (!measure) {
            // Store semantic evidence only. The number of callbacks and
            // allocation requests depends on when the browser runs us.
            require(during.length >= 6, "Incomplete progress check", result)
            return { busy, interrupted: frame.x, recovered: latest.frame.x }
        }
        Object.assign(result, summarize(frames, start, stop, cost.cores, record.period))
        result.interval = cost.interval
        result.duration = elapsed
        result.frames = frames
        return result
    }

    const trials = []
    if (measure) await trial(false)
    const warm = memory()
    for (let i = 0; i < (measure ? 3 : 1); ++i) {
        for (const busy of i % 2 ? [true, false] : [false, true]) trials.push(await trial(busy))
    }
    require(app._motionCompletions() === 0, "Interrupted spring completed")
    if (!measure) {
        press(0)
        let wake = Promise.withResolvers()
        onWake(ticket => wake.resolve(ticket))
        let current = await publish(await raf(), { start: true })
        let retirements = 0
        while (current.frame.moving) {
            require(await wake.promise === current.ticket, "Unexpected retirement")
            require(++retirements <= 2, "Repeated retirement")
            wake = Promise.withResolvers()
            current = await publish(await raf(), { settle: true })
        }
        record.completions = app._motionCompletions()
        require(retirements > 0 && record.completions === 1, "No terminal acknowledgement")
    }
    const closed = wait()
    port.postMessage({ close: true })
    const hardware = await closed
    if (!measure) {
        const { vendor, architecture, stats } = hardware
        return { vendor, architecture, inFlight: stats.inFlight, ...record, trials }
    }
    const failed = []
    if (record.startup > 5000 || peak > 256 * 2 ** 20 || peak - warm > 16 * 2 ** 20)
        failed.push("startup or memory")
    for (const [i, t] of trials.entries()) {
        if (t.busy && t.completed * 2 < trials[i ^ 1].completed) failed.push("progress " + i)
        if (t.input < 0 || t.input > 100 || t.interrupt < 0 || t.interrupt > 100) failed.push("input " + i)
        if (t.encode > 8 || t.gpu > 8 || t.cores > 2 || t.cores < 0) failed.push("cost " + i)
    }
    require(failed.length === 0, "Exceeded budgets", {
        failed, ...record, warm, peak, trials: trials.map(({ frames, ...summary }) => summary),
    })
    return { ...hardware, ...record, warm, peak, trials }
}
