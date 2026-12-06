import Metal
import Nucleus

@main
struct SDKConsumer: App {
    var body: some Scene {
        WindowGroup("Nucleus SDK Consumer") {
            ConsumerView()
        }
    }
}

@MainActor
private final class ConsumerView: View {
    private let image = ExternalImageView()
    private var displayedSize: ExternalImageView.PixelSize?
    private var producer: Producer?
    private let verifyPresentation = CommandLine.arguments.contains("--verify-presentation")
    private var verificationFrames: [MetalImageFrame] = []
    private var verificationStart: UInt64?
    private var verified = false

    override init() {
        super.init()
        addSubview(image)
        requestFrames { [weak self] time in
            self?.renderIfNeeded(at: time.predictedPresentationNanoseconds)
        }
    }

    override func layout() {
        image.frame = bounds
    }

    private func renderIfNeeded(at now: UInt64) {
        if verifyPresentation && !verified {
            let start = verificationStart ?? now
            verificationStart = start
            precondition(
                now < start || now - start < 10_000_000_000,
                "SDK consumer did not observe a released producer frame")
            if verificationFrames.count == 2, let first = verificationFrames.first,
                first.event.signaledValue >= first.releaseValue
            {
                verified = true
                verificationFrames.removeAll()
                print("SDK presentation verified: backing pixel size and producer release")
            }
        }
        guard let device = image.metalDevice, let size = image.pixelSize,
            size.width > 0, size.height > 0,
            size != displayedSize
                || (verifyPresentation && !verified && verificationFrames.count < 2)
        else { return }

        do {
            let producer = try self.producer ?? Producer(device: device)
            self.producer = producer
            let frame = try producer.present(size: size, on: image)
            if verifyPresentation && !verified && verificationFrames.count < 2 {
                guard let association = window?.surfaceAssociation else {
                    preconditionFailure("SDK consumer window has no backing association")
                }
                let scale = Double(association.transform.backingScaleFactor.value)
                let expectedWidth = Int((image.bounds.width * scale).rounded())
                let expectedHeight = Int((image.bounds.height * scale).rounded())
                precondition(
                    frame.texture.width == expectedWidth && frame.texture.height == expectedHeight,
                    "SDK producer texture does not match the window's backing pixels")
                verificationFrames.append(frame)
            }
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

    func present(size: ExternalImageView.PixelSize, on view: ExternalImageView) throws
        -> MetalImageFrame
    {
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
        return frame
    }

    private enum FrameFailure: Error {
        case allocation
        case encoder
    }
}
