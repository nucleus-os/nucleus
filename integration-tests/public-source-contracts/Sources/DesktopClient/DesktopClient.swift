import NucleusDesktop

public func makeDesktopConfiguration() -> NucleusDesktopHostConfiguration {
    NucleusDesktopHostConfiguration()
}

/// Construct an event without acquiring a window or a display connection.
public func makeDesktopInput(surface: SurfaceID) -> ApplicationInputEvent {
    ApplicationInputEvent(kind: .keyDown, surfaceID: surface, key: .unknown, text: "é")
}

@MainActor
public func makeDesktopHost(
    wakeSink: any AsyncRenderWakeSink
) async -> NucleusDesktopHost? {
    await NucleusDesktopHost(
        configuration: makeDesktopConfiguration(),
        asyncRenderWakeSink: wakeSink
    )
}
