import Foundation
import NucleusReactRuntime

@MainActor
public func makeReactView() -> ReactView {
    ReactView(bundle: .developmentServer(entryPoint: "index"), moduleName: "App")
}

public func makeBytecodeBundle() -> ReactBundle {
    .bytecode(at: URL(fileURLWithPath: "/tmp/main.hbc"))
}
