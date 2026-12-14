async function instantiateApplication(module, observe = null) {
    const imports = { wasi_snapshot_preview1: runtime }
    const { SwiftRuntime } = await import("data:text/javascript;base64," + bindings)
    const bridge = new SwiftRuntime()
    imports.javascript_kit = bridge.wasmImports
    // PackageToJS also traps these surviving intrinsics in a non-BridgeJS build.
    imports.bjs = Object.create(null)
    for (const entry of WebAssembly.Module.imports(module)) {
        if (entry.module === "bjs")
            imports.bjs[entry.name] = () => {
                throw Error("unexpected BridgeJS call " + entry.name)
            }
    }
    if (observe) observe(imports)
    instance = await WebAssembly.instantiate(module, imports)
    bridge.setInstance(instance)
    return bridge
}
