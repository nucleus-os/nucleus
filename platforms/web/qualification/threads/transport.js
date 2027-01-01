// The bootstrap's one asynchronous proxy is a positive control.
if (ENVIRONMENT_IS_PTHREAD) {
    Module['runRenderer'] = async port => {
        const worker = await import('/worker.js')
        await worker.run(Module, port)
    }
    Module['observeWorker'] = () => {
        const proxy = proxyToMainThread
        let calls = 0
        proxyToMainThread = (...args) => {
            ++calls
            if (calls === 2) Module['firstProxy'] = [args[0], args[2], new Error().stack].join(' ')
            return proxy(...args)
        }
        Module['proxyCount'] = () => calls
    }
}
