import BitmeadowWindowClientHost

@main
struct BitmeadowShellThreadSanitizerHarness {
    static func main() {
        runDesktopRenderWakeThreadSanitizerHarness()
    }
}
