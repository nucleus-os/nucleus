// Emscripten instantiates the same Wasm module on every pthread. Only the
// document binds JavaScriptKit. Any attempt to use it here must fail.
if (ENVIRONMENT_IS_PTHREAD) {
    let crossings = 0
    Module['importCount'] = () => crossings
    const original = getWasmImports
    getWasmImports = () => {
        const imports = original()
        for (const module of new Set(Object.values(imports))) {
            for (const [name, call] of Object.entries(module)) {
                if (typeof call === "function") module[name] = (...args) => {
                    ++crossings
                    return call(...args)
                }
            }
        }
        const forbidden = new Proxy({}, {
            get: (_, name) => () => { throw Error("Document call on render worker: " + name) },
        })
        imports.javascript_kit = imports.bjs = forbidden
        return imports
    }
}
