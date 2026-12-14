#if os(macOS)
import Metal
#endif
import Nucleus

@main
struct SDKConsumer: App {
    private let title = TextRun(text: "Nucleus SDK Consumer", font: .systemFont(ofSize: 14))

    var body: some Scene {
        WindowGroup(title.text) {
            ConsumerView()
        }
    }
}

#if os(Linux)
/// On Linux the consumer is plain NucleusUI: its build links Skia from the
/// SDK's artifact bundle and the host's system libraries.
@MainActor
private final class ConsumerView: View {
    private let marker = View()

    override init() {
        super.init()
        backgroundColor = Color(0.12, 0.48, 0.70, 1)
        marker.backgroundColor = Color(0.9, 0.5, 0.1, 1)
        addSubview(marker)
    }

    override func layout() {
        marker.frame = Rect(x: 16, y: 16, width: 64, height: 64)
    }
}
#else
@MainActor
private final class ConsumerView: View {
    private let image = ExternalImageView()
    private var displayedSize: ExternalImageView.PixelSize?
    private var producer: Producer?

    override init() {
        super.init()
        addSubview(image)
        requestFrames { [weak self] _ in
            self?.renderIfNeeded()
        }
    }

    override func layout() {
        image.frame = bounds
    }

    private func renderIfNeeded() {
        guard let device = image.metalDevice, let size = image.pixelSize,
            size.width > 0, size.height > 0, size != displayedSize
        else { return }

        do {
            let producer = try self.producer ?? Producer(device: device)
            self.producer = producer
            try producer.present(size: size, on: image)
            displayedSize = size
        } catch {
            fatalError("SDK consumer could not present a Metal frame: \(error)")
        }
    }
}

@MainActor
private final class Producer {
    private let device: any MTLDevice
    private let queue: any MTL4CommandQueue
    private let residency: any MTLResidencySet
    private var inFlight: [MetalImageFrame] = []

    init(device: any MTLDevice) throws {
        self.device = device
        guard let queue = device.makeMTL4CommandQueue() else {
            throw FrameFailure.allocation
        }
        self.queue = queue
        residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
        queue.addResidencySet(residency)
    }

    func present(size: ExternalImageView.PixelSize, on view: ExternalImageView) throws {
        inFlight.removeAll { frame in
            guard frame.event.signaledValue >= frame.releaseValue else { return false }
            residency.removeAllocation(frame.texture)
            return true
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: size.width, height: size.height,
            mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        guard let allocator = device.makeCommandAllocator(),
            let buffer = device.makeCommandBuffer(),
            let texture = device.makeTexture(descriptor: descriptor),
            let event = device.makeSharedEvent()
        else { throw FrameFailure.allocation }

        let pass = MTL4RenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0.12, 0.48, 0.70, 1)
        buffer.beginCommandBuffer(allocator: allocator)
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else {
            throw FrameFailure.encoder
        }
        encoder.endEncoding()
        buffer.endCommandBuffer()
        let frame = MetalImageFrame(texture: texture, event: event, readyValue: 1, releaseValue: 2)
        try view.present(frame)
        residency.addAllocation(texture)
        residency.commit()
        queue.commit([buffer])
        queue.signalEvent(event, value: frame.readyValue)
        inFlight.append(frame)
    }

    private enum FrameFailure: Error {
        case allocation
        case encoder
    }
}
#endif
