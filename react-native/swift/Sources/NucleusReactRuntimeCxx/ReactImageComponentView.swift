internal import Foundation
package import NucleusReactRuntimeCxxBridge
package import NucleusUI

/// An `<Image>`'s source and styling, as Fabric resolves them.
package struct ReactImageProps: Sendable, Equatable {
    /// The source Fabric chose for the view's size and scale; empty when the
    /// image has none.
    package var uri = ""
    /// The headers a remote source's request sends.
    package var headers: [RemoteImageRequest.Header] = []
    package var cachePolicy = ImageCachePolicy.useCache
    /// The size the chosen source states, in points; zero when unstated.
    package var sourceSize = Size.zero
    /// `defaultSource`, shown until `uri` loads; empty when absent.
    package var defaultSource = ""
    package var contentMode = ImageContentMode.cover
    package var tintColor: Color?
    package var blurRadius = 0.0

    package init() {}

    init(_ content: nucleus.react.ImageContent) {
        uri = String(content.uri)
        headers = content.headers.map {
            RemoteImageRequest.Header(name: String($0.name), value: String($0.value))
        }
        cachePolicy =
            switch content.cache {
            case .Reload: .reload
            case .OnlyIfCached: .cacheOnly
            // The pipeline's cache has no expiry, so React Native's default
            // and `force-cache` both answer from it when they can.
            default: .useCache
            }
        sourceSize = Size(width: content.sourceWidth, height: content.sourceHeight)
        defaultSource = String(content.defaultSource)
        contentMode =
            switch content.resizeMode {
            case .Contain: .contain
            case .Stretch: .stretch
            case .Center: .center
            case .Repeat: .tile
            case .None: .topLeft
            default: .cover
            }
        tintColor = content.tintColor.value.map { Color(react: $0) }
        blurRadius = content.blurRadius
    }

    /// How the image pipeline loads the source.
    var requestSource: ImageRequestSource? {
        Self.requestSource(for: uri, headers: headers, cachePolicy: cachePolicy)
    }

    /// How the image pipeline loads `uri`: a file or `data:` URI is read
    /// directly, an `http` or `https` URL is fetched with `headers` and
    /// answered by the cache as `cachePolicy` says. Any other URI names
    /// nothing this host can load.
    static func requestSource(
        for uri: String,
        headers: [RemoteImageRequest.Header] = [],
        cachePolicy: ImageCachePolicy = .useCache
    ) -> ImageRequestSource? {
        if uri.hasPrefix("http://") || uri.hasPrefix("https://") {
            return .remote(
                RemoteImageRequest(url: uri, headers: headers, cachePolicy: cachePolicy))
        }
        if uri.hasPrefix("data:") || uri.hasPrefix("/") {
            return .resource(uri)
        }
        if uri.hasPrefix("file://") {
            let path = String(uri.dropFirst("file://".count))
            return .resource(path.removingPercentEncoding ?? path)
        }
        return nil
    }
}

/// An `<Image>`: its source loads through the image pipeline every
/// `ImageView` uses, sized for the view and the display scale, and its load
/// events reach JavaScript as React Native's iOS image reports them.
@MainActor
package final class ReactImageComponentView: ReactBaseComponentView {
    package let imageView: ImageView
    /// `defaultSource`, beneath `imageView` until the source loads.
    private let defaultImageView: ImageView
    private weak var touchHandler: ReactSurfaceTouchHandler?
    private var props = ReactImageProps()

    init(
        tag: Int, componentName: String, nativeID: String,
        touchHandler: ReactSurfaceTouchHandler
    ) {
        let imageView = ImageView()
        let defaultImageView = ImageView()
        for view in [defaultImageView, imageView] {
            view.isHitTestingEnabled = false
        }
        let hostView = ReactHostView(reactTag: tag)
        hostView.addSubview(defaultImageView)
        hostView.addSubview(imageView)
        self.imageView = imageView
        self.defaultImageView = defaultImageView
        self.touchHandler = touchHandler
        super.init(
            tag: tag, componentName: componentName, nativeID: nativeID, hostView: hostView)
        imageView.onLoadStateChange = { [weak self] state in
            self?.loadStateChanged(state)
        }
    }

    package override func apply(_ snapshot: MountComponentSnapshot) {
        super.apply(snapshot)
        guard case .image(_, let next) = snapshot else { return }
        let frame = Rect(origin: .zero, size: view.frame.size)
        for image in [defaultImageView, imageView] {
            image.frame = frame
            image.requestBackingScaleFactor = environment.backingScaleFactor
            image.contentMode = next.contentMode
            image.tint = next.tintColor.map { .fixed($0) }
            image.blurRadius = next.blurRadius
        }
        imageView.imageSize = next.sourceSize
        let sourceChanged =
            next.uri != props.uri || next.headers != props.headers
            || next.cachePolicy != props.cachePolicy
        if sourceChanged {
            imageView.source = next.requestSource
        }
        if next.defaultSource != props.defaultSource {
            defaultImageView.source = ReactImageProps.requestSource(for: next.defaultSource)
        }
        props = next
        if sourceChanged, !next.uri.isEmpty, imageView.source == nil, let sink = touchHandler?.sink
        {
            sink.dispatchImageEvent(
                .error(Self.message(for: .invalidRequest, uri: next.uri)), tag: tag, uri: next.uri)
            sink.dispatchImageEvent(.loadEnd, tag: tag, uri: next.uri)
        }
        defaultImageView.isHidden = imageView.loadState == .loaded
        imageView.layoutIfNeeded()
        defaultImageView.layoutIfNeeded()
    }

    package override func updateEnvironment(_ environment: ReactSurfaceEnvironment) {
        super.updateEnvironment(environment)
        for image in [defaultImageView, imageView] {
            image.requestBackingScaleFactor = environment.backingScaleFactor
            image.layoutIfNeeded()
        }
    }

    private func loadStateChanged(_ state: ImageLoadState) {
        defaultImageView.isHidden = state == .loaded
        guard let sink = touchHandler?.sink else { return }
        switch state {
        case .idle:
            break
        case .loading:
            sink.dispatchImageEvent(.loadStart, tag: tag, uri: props.uri)
        case .loaded:
            let size = imageView.resource?.pixelSize ?? imageView.resource?.decodeSize ?? .zero
            sink.dispatchImageEvent(.load(size), tag: tag, uri: props.uri)
            sink.dispatchImageEvent(.loadEnd, tag: tag, uri: props.uri)
        case .failed(let failure):
            // A request replaced by the next one is not a failure to report.
            guard failure != .cancelled else { return }
            sink.dispatchImageEvent(
                .error(Self.message(for: failure, uri: props.uri)), tag: tag, uri: props.uri)
            sink.dispatchImageEvent(.loadEnd, tag: tag, uri: props.uri)
        }
    }

    private static func message(for failure: ImageRequestFailure, uri: String) -> String {
        switch failure {
        case .unresolved: "Could not load image \(uri)"
        case .undecodable: "\(uri) is not an image"
        case .invalidRequest: "Unsupported image source \(uri)"
        case .registrationFailed, .capacityExceeded: "Could not register image \(uri)"
        case .cancelled, .shutdown: "Image load of \(uri) ended"
        }
    }
}
