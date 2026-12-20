import Glibc
import LinuxReactor
import Testing

/// Runs the suite under the run loop that resumes a reactor's waits. An async
/// main would park the main thread and drain the main actor on workers.
@main
enum Runner {
    @MainActor
    static func main() {
        LinuxMainRunLoop.run { await Testing.__swiftPMEntryPoint() as CInt }
    }
}
