// Carries the checks' result, or the page's own failure, to the lane.
(() => {
    const report = document.currentScript.dataset.report
    let sent = false
    const lines = []
    for (const level of ["log", "warn", "error"]) {
        const write = console[level]
        console[level] = (...values) => {
            lines.push(values.map(value => value?.stack ?? String(value)).join(" "))
            if (lines.length > 40) lines.shift()
            write.apply(console, values)
        }
    }
    globalThis.nucleusReport = failures => {
        if (sent) return
        sent = true
        const type = failures ? "text/plain" : "application/octet-stream"
        const body = failures && [failures, "The page's last output:", ...lines].join("\n")
        fetch(report, { method: "POST", headers: { "Content-Type": type }, body })
    }
    window.addEventListener("error", event => nucleusReport(event.error?.stack || event.message || "Script failed to load"))
    window.addEventListener("unhandledrejection", event => nucleusReport(event.reason?.stack ?? String(event.reason)))
    const status = document.querySelector("aside")
    new MutationObserver(() => {
        if (!status.hidden && status.textContent.startsWith("Could not")) nucleusReport(status.textContent)
    }).observe(status, { attributes: true, childList: true, subtree: true })
})()
