import Testing

#if os(Linux)
import LinuxReactor
#endif

/// Runs the suite with the main actor on the main thread, as a host runs it:
/// the main actor's runtime belongs to that thread. On Linux an async main
/// would park the main thread and drain the main actor on workers.
@main
enum Runner {
    #if os(Linux)
    @MainActor
    static func main() {
        LinuxMainRunLoop.run { await Testing.__swiftPMEntryPoint() as CInt }
    }
    #else
    static func main() async {
        await Testing.__swiftPMEntryPoint() as Never
    }
    #endif
}
