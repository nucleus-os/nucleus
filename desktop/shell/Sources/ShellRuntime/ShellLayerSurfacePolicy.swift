internal import BitmeadowWindowClientWayland

extension BitmeadowDesktopLayerSurfaceConfiguration {
    static func shellBar(
        height: UInt32,
        namespace: String
    ) -> BitmeadowDesktopLayerSurfaceConfiguration {
        BitmeadowDesktopLayerSurfaceConfiguration(
            layer: .top,
            anchor: [.top, .left, .right],
            width: 0,
            height: height,
            exclusiveZone: Int32(height),
            keyboard: .none,
            namespace: namespace)
    }

    static func shellWallpaper(
        namespace: String
    ) -> BitmeadowDesktopLayerSurfaceConfiguration {
        BitmeadowDesktopLayerSurfaceConfiguration(
            layer: .background,
            anchor: .all,
            width: 0,
            height: 0,
            exclusiveZone: -1,
            keyboard: .none,
            namespace: namespace)
    }

    /// It has the keyboard while it shows, so Escape closes it, and reaches
    /// applications when it does not.
    static func shellFeedback(
        width: UInt32,
        height: UInt32,
        marginTop: Int32,
        marginLeft: Int32,
        namespace: String
    ) -> BitmeadowDesktopLayerSurfaceConfiguration {
        BitmeadowDesktopLayerSurfaceConfiguration(
            layer: .overlay,
            anchor: [.top, .left],
            width: width,
            height: height,
            exclusiveZone: -1,
            keyboard: .exclusive,
            namespace: namespace,
            marginTop: marginTop,
            marginLeft: marginLeft)
    }

    static func shellNotifications(
        width: UInt32,
        height: UInt32,
        namespace: String
    ) -> BitmeadowDesktopLayerSurfaceConfiguration {
        BitmeadowDesktopLayerSurfaceConfiguration(
            layer: .overlay,
            anchor: [.top, .right],
            width: width,
            height: height,
            exclusiveZone: -1,
            keyboard: .onDemand,
            namespace: namespace,
            marginTop: 16,
            marginRight: 16)
    }
}
