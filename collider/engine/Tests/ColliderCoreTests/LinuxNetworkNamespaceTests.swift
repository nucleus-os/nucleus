import ColliderCore
import ColliderRuntime
import SystemPackage
import Testing

private func requirements(
    platform: ExecutionPlatform = .linuxX86_64Native,
    network: ActionNetworkAccess = .none
) -> ActionRequirements {
    ActionRequirements(networkAccess: network, executionPlatform: platform)
}

@Test func linuxCommandsWithoutDeclaredNetworkRunInANamespace() {
    #expect(LinuxNetworkNamespace.applies(to: requirements()))
    #expect(!LinuxNetworkNamespace.applies(to: requirements(network: .contentAddressed)))
    #expect(!LinuxNetworkNamespace.applies(to: requirements(platform: .macOSARM64Native)))
}

@Test func theNamespaceUnsharesOnlyTheNetworkAndKeepsRealPaths() {
    let command = CommandSpec(
        executable: .path("/opt/swift/usr/bin/swift"),
        arguments: ["build", "--package-path", "/checkout"],
        workingDirectory: "/checkout",
        environment: ["PATH": "/usr/bin"],
        output: .logged)
    let wrapped = LinuxNetworkNamespace().wrapping(command, requirements: requirements())

    #expect(wrapped.executable == .path("/usr/bin/bwrap"))
    #expect(
        wrapped.arguments == [
            "--dev-bind", "/", "/", "--unshare-net", "--die-with-parent",
            "--chdir", "/checkout", "--",
            "/opt/swift/usr/bin/swift", "build", "--package-path", "/checkout",
        ])
    #expect(wrapped.environment == command.environment)
    #expect(wrapped.workingDirectory == command.workingDirectory)
}
