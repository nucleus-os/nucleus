import NucleusWindowClientHost

@main
struct NucleusShellThreadSanitizerHarness {
    static func main() {
        runDesktopRenderWakeThreadSanitizerHarness()
    }
}
