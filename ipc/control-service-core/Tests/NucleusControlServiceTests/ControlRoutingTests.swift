import NucleusControlProtocol
import Testing

@testable import NucleusControlService

@Suite struct ControlRoutingTests {
    @Test func unavailableOwnersProduceStableTypedFailure() {
        let route = ControlRouting.route(
            .outputs,
            configurationVersion: "fixture",
            compositorAvailability: .init(available: false),
            hasElevatedCapability: false)
        #expect(
            route
                == .local(
                    .error(
                        ControlFailure(
                            code: .ownerUnavailable,
                            message: "request owner is unavailable"))))
    }

    @Test func configurationMutationRequiresCapability() {
        #expect(
            ControlRouting.route(
                .replaceConfiguration("{}"),
                configurationVersion: "fixture",
                compositorAvailability: .init(available: true),
                hasElevatedCapability: false) == .unauthorized)
        #expect(
            ControlRouting.route(
                .replaceConfiguration("{}"),
                configurationVersion: "fixture",
                compositorAvailability: .init(available: true),
                hasElevatedCapability: true)
                == .configuration(.replace(source: "{}")))
    }

    @Test func actionsRouteOnlyToTheRenderOwner() {
        #expect(
            ControlRouting.route(
                .action(.closeWindow),
                configurationVersion: "fixture",
                compositorAvailability: .init(available: true),
                hasElevatedCapability: false)
                == .compositor(.action(.closeWindow)))
    }

    @Test func observationRoutesToTheCompositorAndItsStream() {
        for request in [
            ControlRequest.windows, .frames, .activateWindow(7),
            .capture(ControlCaptureRequest(output: .init(rawValue: 1), source: .writeback)),
            .record(ControlRecordRequest(output: .init(rawValue: 1))),
        ] {
            #expect(
                ControlRouting.route(
                    request, configurationVersion: "fixture",
                    compositorAvailability: .init(available: true),
                    hasElevatedCapability: false) == .compositor(request))
        }
        #expect(
            ControlRouting.route(
                .watch(ControlWatch(framesPerSecond: 30)), configurationVersion: "fixture",
                compositorAvailability: .init(available: true),
                hasElevatedCapability: false) == .watch(ControlWatch(framesPerSecond: 30)))
        #expect(
            ControlRouting.route(
                .watch(ControlWatch()), configurationVersion: "fixture",
                compositorAvailability: .init(available: false),
                hasElevatedCapability: false) == ControlRouting.unavailable)
    }
}
