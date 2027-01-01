import Foundation
import AppHostBundle
import BitmeadowConfig
import BitmeadowDiagnostics
import LinuxAccessibility
import LinuxEnvironment
import LinuxReactor
import RenderModel
import Renderer
package import BitmeadowSessionProtocol
import ShellAuth
internal import ShellProduct
internal import ShellServices
import WindowClientProcessC
package import BitmeadowUI
import UIEmbedder
internal import BitmeadowWindowClientHost
package import WindowClientInput
import WindowClientPasteboard
internal import WindowClientRender
import WindowClientRuntime
internal import BitmeadowWindowClientWayland
import Tracy

#if canImport(FoundationInternationalization)
import FoundationInternationalization
#endif

#if canImport(Glibc)
import Glibc
#endif

// The shell composition root. Wires the whole out-of-process pipeline:
//
//   Wayland client  ──connect──▶ compositor
//        │ binds layer-shell, foreign-toplevel, …
//        ▼
//   native BitmeadowUI product  ──WindowScene publication──▶ retained store
//        │                                                   │
//        ▼                                                   ▼
//   layer/lock Wayland surfaces ──NativeSurfaceRegistry──▶ BitmeadowWindowClientRenderEngine
//                                                           │ DMA-BUF + syncobj
//                                                           ▼
//                                                     compositor
@MainActor
package final class ShellHost {
    enum ReactorKind: UInt64 {
        case display = 1
        case exitSignal
        case renderWake
        case authenticationResponse
        case authenticationProcess
        case systemBus
        case accessibility
        case environment
        case pasteboardTransfer
        case dragTransfer
        case configService
        case shellPolicy
    }

    static let reactorKindShift: UInt64 = 56
    static let reactorInstanceMask =
        (UInt64(1) << reactorKindShift) - 1

    static func reactorToken(
        _ kind: ReactorKind,
        instance: UInt64 = 0
    ) -> UInt64 {
        precondition(
            instance <= reactorInstanceMask,
            "shell reactor instance space exhausted")
        return (kind.rawValue << reactorKindShift) | instance
    }

    let client: BitmeadowDesktopConnection
    let engine: BitmeadowWindowClientRenderEngine
    let desktopHost: BitmeadowDesktopHost
    let renderWake: BitmeadowDesktopRenderWakeSink
    let reactor: LinuxHostReactor
    let resourceHost: SwiftResourceHost
    let retainedStore: RetainedTreeStore
    let hostBundle: BitmeadowAppHostBundle
    let textSystem: TextSystem
    let iconSourceResolver = ShellIconSourceResolver()
    let actionDispatcher: ShellActionDispatcher
    let notifications = NotificationService()

    var nativePublicationContext: WindowScenePublicationContext?
    var surfaceRegistry: NativeSurfaceRegistry?
    var productController: ShellProductController?
    var wallpaperSurfaces: [UInt32: NativeWallpaperSurface] = [:]
    var barSurfaces: [UInt32: NativeBarSurface] = [:]
    var feedbackSurface: NativeFeedbackSurface?
    var notificationSurface: NativeNotificationSurface?
    let wallpaperPath: String
    var wallpaperFailureReported = false

    /// The seat and the scene its input is routed into.
    ///
    /// The authoritative native scene and its Wayland input adapter.
    var seat: BitmeadowDesktopSeat?
    var pasteboardAdapter: BitmeadowDesktopPasteboardAdapter?
    var dragDropAdapter: BitmeadowDesktopDragDropAdapter?
    package internal(set) var inputScene: WindowScene?
    package internal(set) var inputRouter: BitmeadowDesktopInputRouter?
    var accessibilityAdapter: AtSPIService?
    var accessibilityBridge: AtSPIBridge?
    var environmentAdapter: PortalEnvironmentAdapter?

    /// Session lock. Nothing here locks on its own — no idle timer, no lid
    /// switch — and `lock()` refuses without an authenticator, because the
    /// compositor is deliberately fail-closed and a lock the shell cannot
    /// release would strand the session.
    package internal(set) var lockController: ShellLockController?
    var authenticator: PamAuthenticator?

    let power = ShellPowerMonitor(nowNanoseconds: monotonicNowNs)
    var toplevels: BitmeadowDesktopForeignToplevelManager?
    var idleNotification: BitmeadowDesktopIdleNotification?
    var running = false
    let exitSignalFD: Int32
    var renderWorkDue = true
    var nextClockUpdateNanoseconds: UInt64?
    var startupFrameDiagnosticsRemaining = 8
    var readinessReporter: SessionReadinessReporter?
    var liveConfiguration: ShellConfiguration
    var configurationEpoch: ConfigurationServiceEpoch
    var configurationGeneration: ConfigurationGeneration
    let configurationChannel: ConfigurationClientChannel?
    let policyChannel: ShellPolicyChannel?
    var policyReady = false
    /// The session was locked when this shell replaced one that died.
    var startsLocked = false
    var startupReadiness = BitmeadowWindowClientStartupReadinessTracker()
    let clockFormatStyle: Date.FormatStyle

    /// Bar height in logical px (reserved as work area via the layer-shell exclusive zone).
    package var barHeight: UInt32 = 28

    package init?(
        socketName: String? = nil,
        waylandDescriptor: Int32? = nil,
        configuration: SessionConfiguration = .defaults,
        liveConfiguration: ShellConfiguration =
            BitmeadowConfiguration.defaults.shellProjection,
        configurationEpoch: ConfigurationServiceEpoch =
            ConfigurationServiceEpoch(high: 0, low: 0),
        configurationGeneration: ConfigurationGeneration =
            ConfigurationGeneration(rawValue: 0),
        configurationChannel: ConfigurationClientChannel? = nil,
        policyChannel: ShellPolicyChannel? = nil
    ) async {
        // Block process-exit signals before Vulkan/Wayland initialization can
        // create worker threads; they inherit the mask and signalfd remains the
        // sole delivery path.
        let exitSignalFD = bitmeadow_window_client_create_exit_signal_fd()
        guard exitSignalFD >= 0 else { return nil }
        var closeLocalSignalFD = true
        defer { if closeLocalSignalFD { close(exitSignalFD) } }
        let clockFormatStyle = ShellFormatting.clockStyle()
        let actionDispatcher = ShellActionDispatcher()
        guard let renderWake = BitmeadowDesktopRenderWakeSink() else { return nil }
        guard
            let desktopHost = await BitmeadowDesktopHost(
                configuration: .init(
                    waylandSocketName: socketName,
                    connectedWaylandFileDescriptor:
                        waylandDescriptor,
                    enableVulkanValidation:
                        configuration.enableVulkanValidation),
                asyncRenderWakeSink: renderWake)
        else {
            return nil
        }
        self.exitSignalFD = exitSignalFD
        self.desktopHost = desktopHost
        self.client = desktopHost.wayland
        self.reactor = desktopHost.reactor
        self.engine = desktopHost.renderer
        self.renderWake = renderWake
        self.clockFormatStyle = clockFormatStyle
        self.actionDispatcher = actionDispatcher
        self.liveConfiguration = liveConfiguration
        self.configurationEpoch = configurationEpoch
        self.configurationGeneration = configurationGeneration
        self.configurationChannel = configurationChannel
        self.policyChannel = policyChannel
        self.resourceHost = desktopHost.resourceHost
        self.retainedStore = desktopHost.retainedStore
        self.hostBundle = desktopHost.applicationHost
        self.textSystem = desktopHost.textSystem
        self.wallpaperPath = ShellFormatting.wallpaperPath(
            configuredPath: configuration.wallpaperPath,
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
        closeLocalSignalFD = false
    }

    deinit {
        close(exitSignalFD)
    }
}
