// A single SDK product gives SwiftPM a different library order from
// WindowsConsumer. Keep the application entry point live through linking.
import Nucleus

@main
struct WindowsAppConsumer: App {
    var body: some Scene {
        WindowGroup("Application consumer") { Label("Hello") }
    }
}
