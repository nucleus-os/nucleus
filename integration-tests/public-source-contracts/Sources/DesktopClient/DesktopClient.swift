import BitmeadowDesktop

public func makeDesktopConfiguration() -> BitmeadowDesktopHostConfiguration {
    BitmeadowDesktopHostConfiguration()
}

/// Construct an event without acquiring a window or a display connection.
public func makeDesktopInput(surface: SurfaceID) -> ApplicationInputEvent {
    ApplicationInputEvent(kind: .keyDown, surfaceID: surface, key: .unknown, text: "é")
}

@MainActor
public func makeDesktopHost(
    wakeSink: any AsyncRenderWakeSink
) async -> BitmeadowDesktopHost? {
    await BitmeadowDesktopHost(
        configuration: makeDesktopConfiguration(),
        asyncRenderWakeSink: wakeSink
    )
}
