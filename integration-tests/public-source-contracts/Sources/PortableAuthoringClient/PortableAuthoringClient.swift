import Nucleus

@MainActor
public func makePortableViewHierarchy() -> View {
    let scene = WindowScene(inMemoryWindows: [])
    return scene.uiContext.construct {
        let root = View()
        root.addSubview(View())
        return root
    }
}

public func runPortableApplicationBody() throws(UIError) {
    try Application.run {}
}
