export function bind() {
    globalThis.launched = () => { globalThis.starts = (globalThis.starts ?? 0) + 1 }
}
