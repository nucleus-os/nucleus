import Nucleus

@main
private struct StudioApp: App {
    var body: some Scene {
        WindowGroup(StudioView.windowTitle) { StudioView() }
    }
}
