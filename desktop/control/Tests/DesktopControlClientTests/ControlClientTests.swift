import DesktopControlClient
import Testing

@Suite struct ControlSocketTests {
    @Test func anExplicitOverrideWins() {
        let path = ControlSocket.defaultPath(environment: [
            "BITMEADOW_CONTROL_SOCKET": "/run/custom.sock",
            "XDG_RUNTIME_DIR": "/run/user/1000",
        ])
        #expect(path == "/run/custom.sock")
    }

    @Test func insideASessionItsRuntimeDirectoryNamesTheSocket() {
        #expect(
            ControlSocket.defaultPath(environment: [
                "XDG_RUNTIME_DIR": "/run/user/1000/bitmeadow-7",
                "BITMEADOW_SESSION_RUNTIME_DIR": "/run/user/1000/bitmeadow-7",
                "BITMEADOW_SESSION_ID": "7",
            ]) == "/run/user/1000/bitmeadow-7/control.sock")
    }

    @Test func outsideASessionItsIDNamesTheSocket() {
        #expect(
            ControlSocket.defaultPath(environment: [
                "XDG_RUNTIME_DIR": "/run/user/1000",
                "BITMEADOW_SESSION_ID": "7",
            ]) == "/run/user/1000/bitmeadow-7/control.sock")
    }

    @Test func noRuntimeDirectoryYieldsNoPath() {
        #expect(ControlSocket.defaultPath(environment: [:]) == nil)
        #expect(
            ControlSocket.defaultPath(
                environment: ["XDG_RUNTIME_DIR": "/run/user/1000"]) == nil)
        #expect(
            ControlSocket.defaultPath(
                environment: ["XDG_RUNTIME_DIR": "", "BITMEADOW_SESSION_ID": "7"]) == nil)
    }

    @Test func noResolvablePathFailsBeforeConnecting() {
        #expect(throws: ControlClientError.noSocketPath) {
            try ControlClient(environment: [:])
        }
    }

    @Test func absentSocketReportsItsPath() {
        let client = ControlClient(path: "/nonexistent/bitmeadow-test.sock")
        do {
            _ = try client.send(.version)
            Issue.record("expected a connection failure")
        } catch {
            guard case .cannotConnect(let path, _) = error else {
                Issue.record("expected cannotConnect, got \(error)")
                return
            }
            #expect(path == "/nonexistent/bitmeadow-test.sock")
        }
    }

    @Test func overlongSocketPathIsRejected() {
        let long = "/tmp/" + String(repeating: "n", count: 200) + ".sock"
        let client = ControlClient(path: long)
        #expect(throws: ControlClientError.socketPathTooLong(long)) {
            try client.send(.version)
        }
    }
}
