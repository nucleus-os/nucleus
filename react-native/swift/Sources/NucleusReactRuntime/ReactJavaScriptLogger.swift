import NucleusDiagnostics
import NucleusReactRuntimeCxx

/// Writes what an application's JavaScript logs to the host log: `console`
/// output at its level, and each exception JavaScript reports with its stack.
/// From a development server the stack is first symbolicated against the
/// server's source map, so its frames name the application's sources; a
/// bytecode bundle's stack names the bundle.
struct ReactJavaScriptLogger: Sendable {
    let moduleName: String
    let server: ReactDevelopmentServer?

    private var logger: NucleusLogger { NucleusLogger(subsystem: "react-native") }

    /// Called on the JavaScript thread.
    func log(_ entry: ReactJavaScriptLog) {
        switch entry {
        case .console(let level, let message):
            let line = "\(moduleName): \(message)"
            switch level {
            case .trace: logger.debug(line)
            case .info: logger.info(line)
            case .warning: logger.warning(line)
            case .error: logger.error(line)
            }
        case .exception(let exception):
            guard let server else {
                logger.error("\(moduleName): \(exception.formatted(stack: exception.stack))")
                return
            }
            let logger = logger
            let moduleName = moduleName
            Task {
                do {
                    let stack = try await server.symbolicate(exception.stack)
                    logger.error("\(moduleName): \(exception.formatted(stack: stack))")
                } catch {
                    logger.error(
                        "\(moduleName): \(exception.formatted(stack: exception.stack))\n"
                            + "(not symbolicated: \(error))")
                }
            }
        }
    }
}
