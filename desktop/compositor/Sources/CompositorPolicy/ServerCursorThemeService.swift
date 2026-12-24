package import CompositorServer
import ThemeAssetIO

@MainActor
package final class ServerCursorThemeService {
    private struct Key: Hashable, Sendable {
        var name: String
        var size: UInt32
    }

    private let server: NucleusCompositorServer
    private let fallback: XCursorImage
    private let io: BoundedThemeAssetIO<Key, XCursorImage>
    private var requestGeneration: UInt64 = 0
    /// The size of the desktop's cursors, in points.
    private static let points = 24.0
    /// The sizes the cursor that shows was read at.
    private var loadedSizes: [UInt32] = []

    package init(
        server: NucleusCompositorServer,
        loader: CursorImageLoader = CursorImageLoader()
    ) {
        self.server = server
        fallback = loader.defaultCursor()
        io = Self.makeIO { key in
            loader.load(name: key.name, size: key.size)
        }
    }

    init(
        server: NucleusCompositorServer,
        fallback: XCursorImage,
        resolver: @escaping @Sendable (String, UInt32) -> XCursorImage
    ) {
        self.server = server
        self.fallback = fallback
        io = Self.makeIO { key in resolver(key.name, key.size) }
    }

    private static func makeIO(
        resolver: @escaping @Sendable (Key) -> XCursorImage
    ) -> BoundedThemeAssetIO<Key, XCursorImage> {
        BoundedThemeAssetIO(
            label: "dev.nucleus.theme-cursors",
            maximumPending: 256,
            maximumConcurrent: 2,
            maximumCompletedEntries: 256,
            maximumCompletedCost: 16 * 1_024 * 1_024,
            cost: { $0.pixels.count },
            processor: resolver)
    }

    package func applyDefault() {
        applyNamed("default")
    }

    package func applyNamed(_ name: String) {
        let resolved = name.isEmpty ? "default" : name
        guard resolved != server.cursor.themeName else { return }
        apply([fallback], name: resolved)
        load(resolved)
    }

    /// Draw the theme's cursor again for the displays there are now. The one
    /// that shows stays until its new pictures are read.
    package func displaysChanged() {
        guard let name = server.cursor.themeName, sizes() != loadedSizes else { return }
        load(name)
    }

    /// Read `name` at the size each display shows it at.
    private func load(_ name: String) {
        requestGeneration &+= 1
        let generation = requestGeneration
        let sizes = sizes()
        loadedSizes = sizes
        Task { [weak self, io] in
            var images: [XCursorImage] = []
            for size in sizes {
                if let image = await io.resolve(Key(name: name, size: size)) {
                    images.append(image)
                }
            }
            // Another name, or a client's cursor, may show by now.
            guard let self, !images.isEmpty, requestGeneration == generation,
                server.cursor.themeName == name
            else { return }
            apply(images, name: name)
            server.updateCursor()
        }
    }

    private func sizes() -> [UInt32] {
        let scales = server.layout.displays.map(\.fractionalScale)
        return Set((scales.isEmpty ? [1] : scales).map { UInt32((Self.points * $0).rounded()) })
            .sorted()
    }

    private func apply(_ images: [XCursorImage], name: String) {
        server.cursor.applyTheme(
            name: name,
            images: images.map {
                CursorImage(
                    pixels: [UInt8]($0.pixels), width: $0.width, height: $0.height,
                    hotPixelX: $0.hotSpotX, hotPixelY: $0.hotSpotY,
                    scale: Double($0.nominalSize) / Self.points)
            })
    }
}
