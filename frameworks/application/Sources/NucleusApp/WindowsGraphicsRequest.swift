#if os(Windows)
/// The graphics API an application's windows draw and present through,
/// chosen once for the life of its process.
public enum WindowsGraphicsPath: String, Sendable {
    /// Vulkan 1.4 with Win32 presentation.
    case vulkan
    /// Direct3D 12 through Dawn with DXGI presentation.
    case direct3D12 = "direct3d12"
}

/// A required path never falls back. Preferences reorder only the paths
/// shipped by the product.
public enum WindowsGraphicsRequest: Sendable {
    /// Try preferences in order, followed by the remaining packaged paths.
    case automatic(preferences: [WindowsGraphicsPath] = [])
    /// Fail launch if this path cannot present every initial window.
    case required(WindowsGraphicsPath)
}
#endif
