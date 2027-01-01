package import BitmeadowSessionProtocol
internal import BitmeadowUI

@MainActor
extension ShellHost {
    /// Bring up the native Swift product and drive it until the compositor
    /// disconnects or a process signal requests exit.
    package func run(
        readinessReporter: SessionReadinessReporter? = nil
    ) async {
        client.onOutputsChanged = { [weak self] in
            self?.outputsChanged()
        }
        client.onGlobalChanged = { [weak self] kind in
            self?.waylandGlobalChanged(kind)
        }

        let initialEnvironment = setupEnvironment()
        setupRenderContext(environment: initialEnvironment)
        setupInput()
        setupProduct()
        setupForeignToplevel()
        setupServices()
        reconcileWallpaperSurfaces()
        reconcileBarSurfaces()

        guard nativePublicationContext != nil,
            inputScene != nil,
            surfaceRegistry != nil,
            productController != nil
        else {
            Self.log.error("bitmeadow-shell: native runtime bring-up failed")
            endScene()
            engine.stop()
            await engine.termination.wait()
            return
        }

        Self.log.info(
            "bitmeadow-shell: entering reactor loop outputs=\(client.outputs.count)")
        self.readinessReporter = readinessReporter
        running = true
        await loop()
        engine.stop()
        await engine.termination.wait()
    }

    /// End the shell's scene: the lifecycle event its views observe. Everything
    /// else the shell holds, its surfaces, swapchains, bus connections, and
    /// authentication helper included, releases with the host. A session lock
    /// the shell holds stays held: the compositor keeps it until another
    /// client unlocks.
    func endScene() {
        do {
            try inputScene?.disconnect()
        } catch {
            Self.log.error("bitmeadow-shell: native scene teardown failed: \(error)")
        }
    }
}
