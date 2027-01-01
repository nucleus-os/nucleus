// Emscripten instantiates the same Wasm module on every pthread. Only the
// document binds JavaScriptKit. Any attempt to use it here must fail.
if (ENVIRONMENT_IS_PTHREAD) {
    const original = getWasmImports
    getWasmImports = () => {
        const imports = original()
        const forbidden = new Proxy({}, {
            get: (_, name) => () => { throw Error("Document call on render worker: " + name) },
        })
        imports.javascript_kit = imports.bjs = forbidden
        return imports
    }
}
