package import NucleusUI

/// Fabric image projection onto the same retained request/cache lifecycle used
/// by native `ImageView`. The image fills a host view that carries the
/// component's view props and receives its input.
@MainActor
package final class ReactImageComponentView: ReactBaseComponentView {
    package let imageView: ImageView
    private var currentSource: String?

    init(tag: Int, componentName: String, nativeID: String) {
        let imageView = ImageView()
        imageView.isHitTestingEnabled = false
        let hostView = ReactHostView(reactTag: tag)
        hostView.addSubview(imageView)
        self.imageView = imageView
        super.init(
            tag: tag, componentName: componentName, nativeID: nativeID, hostView: hostView)
    }

    package override func apply(_ snapshot: MountComponentSnapshot) {
        super.apply(snapshot)
        guard case .image(_, let nextSource) = snapshot else { return }
        imageView.frame = Rect(origin: .zero, size: view.frame.size)
        imageView.requestBackingScaleFactor = environment.backingScaleFactor
        if nextSource != currentSource {
            currentSource = nextSource
            imageView.source =
                nextSource
                .flatMap(Self.localFilePath(from:))
                .map(ImageRequestSource.resource)
        }
        imageView.layoutIfNeeded()
    }

    package override func updateEnvironment(_ environment: ReactSurfaceEnvironment) {
        super.updateEnvironment(environment)
        imageView.requestBackingScaleFactor = environment.backingScaleFactor
        imageView.layoutIfNeeded()
    }

    private static func localFilePath(from source: String) -> String? {
        if source.hasPrefix("file://") {
            return String(source.dropFirst("file://".count))
        }
        if source.hasPrefix("/") {
            return source
        }
        return nil
    }
}
