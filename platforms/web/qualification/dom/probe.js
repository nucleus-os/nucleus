// This script runs only in the opt-in binding comparison.
async function runApplication(module) {
    let crossings = 0
    let extras
    await instantiateApplication(module, (imports) => {
        // Fail if the typed build invokes capabilities
        // outside the application's audited runtime.
        const extra = []
        for (const item of WebAssembly.Module.imports(module)) {
            if (item.module !== "wasi_snapshot_preview1" || Object.hasOwn(runtime, item.name))
                continue
            extra.push(item.name)
            runtime[item.name] = () => {
                throw Error("unsupported SDK call " + item.name)
            }
        }
        extras = extra
        for (const [name, call] of Object.entries(imports.javascript_kit)) {
            if (typeof call !== "function") continue
            imports.javascript_kit[name] = (...args) => {
                crossings++
                return call(...args)
            }
        }
    })
    const api = instance.exports
    api._initialize()
    const hits = api.domProbe()
    const before = crossings
    if (api.domProbe() !== hits) throw Error("inconsistent listener identity")
    const perBatch = crossings - before
    await new Promise((resolve) => requestAnimationFrame(resolve))
    stdout.push(...new TextEncoder().encode(JSON.stringify({ hits, perBatch, extras })))
}
