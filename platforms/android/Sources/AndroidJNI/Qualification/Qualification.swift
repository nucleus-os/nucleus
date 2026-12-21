import AndroidCore

extension AndroidHost {
    /// Hold a reference draw until revocation at queue (0), submission (1) or presentation (2).
    public func armSurfaceLoss(_ stage: Int32) -> Bool {
        withActiveOwner(operation: "AndroidHost.armSurfaceLoss", neutral: false) {
            core.renderChannel.armSurfaceLoss(stage)
        }
    }

    public func eventQueueSmokeValue() -> Int32 {
        withActiveOwner(
            operation: "AndroidHost.eventQueueSmokeValue",
            neutral: -1
        ) {
            core.drainEventQueueSmokeValue()
        }
    }

    /// Asset smoke read by path. The Java String is marshalled by swift-java; it is
    /// re-bridged to a C string for the NDK AAssetManager read in AndroidAssetProvider.
    public func assetSmokeValue(_ path: String) -> Int32 {
        withActiveOwner(operation: "AndroidHost.assetSmokeValue", neutral: -1) {
            guard let manager = unsafe core.assetManager() else { return -1 }
            let provider = unsafe AndroidAssetProvider(manager: manager)
            let value: Int32
            do {
                value = try path.withCString {
                    try unsafe provider.smokeValue(path: $0)
                }
            } catch {
                core.setError(
                    AndroidErrorCode(
                        rawValue: assetProviderErrorCode(error)) ?? .none)
                return -1
            }
            _ = core.recordAssetSmoke(value)
            return value
        }
    }

    /// Select a linked application before attaching a surface. Duplicate the returned eventfd
    /// to service its input holds on the UI looper. Failure returns -1.
    /// Request Vulkan synchronization validation only with the layer packaged.
    public func selectApplication(_ name: String, _ validation: Bool) -> Int32 {
        withActiveOwner(operation: "AndroidHost.selectApplication", neutral: -1) {
            core.renderChannel.selectApplication(name, validation: validation)
        }
    }

    /// Arm one qualification hold on the active generation, or release it with zero.
    public func referenceStall(_ stage: Int32) -> Bool {
        withActiveOwner(operation: "AndroidHost.referenceStall", neutral: false) {
            core.renderChannel.referenceStall(stage)
        }
    }

    /// Whether the qualification scene is waiting for input on the UI looper.
    public func referenceHeld() -> Bool {
        withActiveOwner(operation: "AndroidHost.referenceHeld", neutral: false) {
            core.renderChannel.referenceHeld
        }
    }

    /// Resume the held qualification frame after checking input delivery.
    public func releaseReferenceFrame() -> Bool {
        withActiveOwner(operation: "AndroidHost.releaseReferenceFrame", neutral: false) {
            core.renderChannel.releaseReferenceFrame()
            return true
        }
    }

    public func runtimeSmokeValue() -> Int32 {
        withActiveOwner(operation: "AndroidHost.runtimeSmokeValue", neutral: -1) {
            core.runtimeSmokeValue()
        }
    }

    public func runtimeVerificationValue() -> Int32 {
        withActiveOwner(
            operation: "AndroidHost.runtimeVerificationValue",
            neutral: -1
        ) {
            core.runtimeVerificationValue()
        }
    }

    public func renderSmokeValue() -> Int32 {
        withActiveOwner(operation: "AndroidHost.renderSmokeValue", neutral: -1) {
            core.renderSmokeValue()
        }
    }

    public func diagnosticValue(_ code: Int32) -> Int64 {
        withActiveOwner(operation: "AndroidHost.diagnosticValue", neutral: -1) {
            core.diagnosticValue(code)
        }
    }
}
