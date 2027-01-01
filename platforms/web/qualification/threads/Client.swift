import Nucleus

@main
struct WorkerApplication: App {
    var body: some Scene {
        WindowGroup("Worker check") { InteractionPanel() }
    }
}
