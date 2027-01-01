#include <emscripten.h>
#include <emscripten/threading.h>
#include <pthread.h>

// Count Emscripten's JS proxies on this pthread only. The asynchronous
// bootstrap below is a positive control for the pinned toolchain.
EM_JS(void, prepareWorker, (), {
    const proxy = proxyToMainThread;
    let calls = 0;
    proxyToMainThread = (...args) => {
        ++calls;
        if (calls === 2)
            Module['firstProxy'] = [args[0], args[2], new Error().stack].join(' ');
        return proxy(...args);
    };
    Module['proxyCount'] = () => calls;
    self.addEventListener('message', function receive(event) {
        if (!event.data.renderPort) return;
        event.stopImmediatePropagation();
        self.removeEventListener('message', receive, true);
        const port = event.data.renderPort;
        import('/worker.js').then(worker => worker.run(Module, port))
            .catch(error => port.postMessage({error: String(error), stack: error.stack}));
    }, true);
});

static void *run(void *) {
    prepareWorker();
    // Only this one-time handoff needs Emscripten's pthread-to-Worker map.
    MAIN_THREAD_ASYNC_EM_ASM({
        const channel = new MessageChannel();
        PThread.pthreads[$0].postMessage({renderPort: channel.port2}, [channel.port2]);
        Module['connected'](channel.port1);
    }, pthread_self());
    emscripten_exit_with_live_runtime();
}

extern "C" EMSCRIPTEN_KEEPALIVE int startWorker() {
    pthread_t thread;
    if (pthread_create(&thread, nullptr, run, nullptr))
        return 0;
    pthread_detach(thread);
    return 1;
}
