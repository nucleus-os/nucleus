import Nucleus

@main
struct BeaconApp: App {
    var body: some Scene {
        WindowGroup("Beacon") {
            let root = View()
            root.backgroundColor = Color(0.1, 0.3, 0.7, 1)
            return root
        }
    }
}
