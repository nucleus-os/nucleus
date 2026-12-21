import Nucleus

#if canImport(AndroidCore) || canImport(AndroidJNI) || canImport(Renderer) || canImport(SwiftJava)
#error("implementation modules must stay private")
#endif

@main
struct Probe: App {
    var body: some Scene {
        WindowGroup("SDK Consumer") {
            Label("Standalone")
        }
    }
}
