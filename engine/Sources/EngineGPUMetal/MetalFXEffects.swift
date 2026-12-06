// MetalFX temporal upscaling (optionally denoising) and frame interpolation. MetalFX encodes its
// own work into the frame's command buffer; `fxFence` orders it against the passes around it.

#if canImport(Metal)
public import EngineGPU
internal import EngineMath
internal import Metal
internal import MetalFX
internal import simd

extension Matrix4x4<Float> {
    var simd: simd_float4x4 {
        simd_float4x4(columns[0], columns[1], columns[2], columns[3])
    }
}

extension MetalDevice {
    public mutating func makeUpscaler(_ descriptor: UpscalerDescriptor) throws(GPUError)
        -> Upscaler?
    {
        let entry: UpscalerEntry
        if descriptor.denoise {
            guard MTLFXTemporalDenoisedScalerDescriptor.supportsMetal4FX(device) else { return nil }
            let d = MTLFXTemporalDenoisedScalerDescriptor()
            d.colorTextureFormat = descriptor.colorFormat.metal
            d.depthTextureFormat = descriptor.depthFormat.metal
            d.motionTextureFormat = descriptor.motionFormat.metal
            d.diffuseAlbedoTextureFormat = descriptor.albedoFormat.metal
            d.specularAlbedoTextureFormat = descriptor.albedoFormat.metal
            d.normalTextureFormat = descriptor.normalFormat.metal
            d.roughnessTextureFormat = descriptor.roughnessFormat.metal
            if let hit = descriptor.specularHitFormat {
                d.isSpecularHitDistanceTextureEnabled = true
                d.specularHitDistanceTextureFormat = hit.metal
            }
            d.outputTextureFormat = descriptor.outputFormat.metal
            d.inputWidth = descriptor.inputWidth
            d.inputHeight = descriptor.inputHeight
            d.outputWidth = descriptor.outputWidth
            d.outputHeight = descriptor.outputHeight
            d.isAutoExposureEnabled = false
            guard let scaler = d.makeTemporalDenoisedScaler(device: device, compiler: compiler)
            else { return nil }
            entry = .denoised(scaler)
        } else {
            guard MTLFXTemporalScalerDescriptor.supportsMetal4FX(device) else { return nil }
            let d = MTLFXTemporalScalerDescriptor()
            d.colorTextureFormat = descriptor.colorFormat.metal
            d.depthTextureFormat = descriptor.depthFormat.metal
            d.motionTextureFormat = descriptor.motionFormat.metal
            d.outputTextureFormat = descriptor.outputFormat.metal
            d.inputWidth = descriptor.inputWidth
            d.inputHeight = descriptor.inputHeight
            d.outputWidth = descriptor.outputWidth
            d.outputHeight = descriptor.outputHeight
            d.isAutoExposureEnabled = false
            guard let scaler = d.makeTemporalScaler(device: device, compiler: compiler) else {
                return nil
            }
            entry = .temporal(scaler)
        }
        let handle = upscalers.insert(entry)
        return Upscaler(
            handle: handle, info: .init(denoises: descriptor.denoise), retirement: retirement)
    }

    public mutating func makeInterpolator(
        _ descriptor: InterpolatorDescriptor, upscaler: UpscalerHandle?
    ) throws(GPUError) -> Interpolator? {
        guard MTLFXFrameInterpolatorDescriptor.supportsMetal4FX(device) else { return nil }
        let d = MTLFXFrameInterpolatorDescriptor()
        d.colorTextureFormat = descriptor.colorFormat.metal
        d.outputTextureFormat = descriptor.outputFormat.metal
        d.depthTextureFormat = descriptor.depthFormat.metal
        d.motionTextureFormat = descriptor.motionFormat.metal
        d.inputWidth = descriptor.inputWidth
        d.inputHeight = descriptor.inputHeight
        d.outputWidth = descriptor.outputWidth
        d.outputHeight = descriptor.outputHeight
        if let upscaler {
            switch upscalers[upscaler] {
            case .denoised(let s): d.scaler = s
            case .temporal(let s): d.scaler = s
            }
        }
        guard let interpolator = d.makeFrameInterpolator(device: device, compiler: compiler) else {
            return nil
        }
        let handle = interpolators.insert(interpolator)
        return Interpolator(handle: handle, info: .init(), retirement: retirement)
    }

    func optionalTexture(_ handle: TextureHandle) -> (any MTLTexture)? {
        handle.isNone ? nil : textures[handle].texture
    }

    public mutating func upscale(_ upscaler: UpscalerHandle, _ i: UpscaleInputs) {
        precondition(inFrame, "upscale outside a frame")
        switch upscalers[upscaler] {
        case .denoised(let s):
            s.colorTexture = textures[i.color].texture
            s.depthTexture = textures[i.depth].texture
            s.motionTexture = textures[i.motion].texture
            s.outputTexture = textures[i.output].texture
            s.diffuseAlbedoTexture = optionalTexture(i.diffuseAlbedo)
            s.specularAlbedoTexture = optionalTexture(i.specularAlbedo)
            s.normalTexture = optionalTexture(i.normal)
            s.roughnessTexture = optionalTexture(i.roughness)
            if !i.specularHitDistance.isNone {
                s.specularHitDistanceTexture = textures[i.specularHitDistance].texture
            }
            s.jitterOffsetX = i.jitter.x
            s.jitterOffsetY = i.jitter.y
            s.motionVectorScaleX = i.motionScale.x
            s.motionVectorScaleY = i.motionScale.y
            s.shouldResetHistory = i.reset
            s.isDepthReversed = i.depthReversed
            s.preExposure = 1
            s.worldToViewMatrix = i.worldToView.simd
            s.viewToClipMatrix = i.viewToClip.simd
            s.fence = fxFence
            s.encode(commandBuffer: commandBuffer)
        case .temporal(let s):
            s.colorTexture = textures[i.color].texture
            s.depthTexture = textures[i.depth].texture
            s.motionTexture = textures[i.motion].texture
            s.outputTexture = textures[i.output].texture
            s.jitterOffsetX = i.jitter.x
            s.jitterOffsetY = i.jitter.y
            s.motionVectorScaleX = i.motionScale.x
            s.motionVectorScaleY = i.motionScale.y
            s.reset = i.reset
            s.isDepthReversed = i.depthReversed
            s.preExposure = 1
            s.fence = fxFence
            s.encode(commandBuffer: commandBuffer)
        }
        waitForFX = true
    }

    public mutating func interpolate(_ interpolator: InterpolatorHandle, _ i: InterpolateInputs) {
        precondition(inFrame, "interpolate outside a frame")
        let f = interpolators[interpolator]
        f.colorTexture = textures[i.color].texture
        f.prevColorTexture = textures[i.previousColor].texture
        f.depthTexture = textures[i.depth].texture
        f.motionTexture = textures[i.motion].texture
        f.outputTexture = textures[i.output].texture
        f.motionVectorScaleX = i.motionScale.x
        f.motionVectorScaleY = i.motionScale.y
        f.jitterOffsetX = i.jitter.x
        f.jitterOffsetY = i.jitter.y
        f.deltaTime = i.deltaTime
        f.nearPlane = i.near
        f.farPlane = i.far
        f.fieldOfView = i.fovYDegrees
        f.aspectRatio = i.aspect
        f.shouldResetHistory = i.reset
        f.isDepthReversed = i.depthReversed
        f.worldToViewMatrix = i.worldToView.simd
        f.viewToClipMatrix = i.viewToClip.simd
        f.fence = fxFence
        f.encode(commandBuffer: commandBuffer)
        waitForFX = true
    }
}
#endif
