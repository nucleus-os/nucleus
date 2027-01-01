// Local to Emscripten's factory. Only the document can start a Worker,
// using the same verified bundle as the page, including this Wasm glue.
function Worker(url, options) {
    return Module['createWorker'](options)
}
if (ENVIRONMENT_IS_PTHREAD) {
    Module['runRenderer'] = port => self.runRenderer(Module, port)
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
