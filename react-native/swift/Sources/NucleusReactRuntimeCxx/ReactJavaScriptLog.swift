import CxxStdlib
import NucleusReactRuntimeCxxBridge

/// The level of a line of JavaScript `console` output.
package enum ReactJavaScriptLogLevel: Sendable, Equatable {
    case trace
    case info
    case warning
    case error

    init(_ level: nucleus.react.JavaScriptLogLevel) {
        switch level {
        case .Trace: self = .trace
        case .Info: self = .info
        case .Warning: self = .warning
        case .Error: self = .error
        @unknown default: self = .info
        }
    }
}

/// One frame of a JavaScript stack: where a function was executing, in the
/// bundle as evaluated or, once symbolicated, in its source.
package struct ReactJavaScriptStackFrame: Sendable, Equatable {
    package var file: String
    package var methodName: String
    package var lineNumber: Int?
    package var column: Int?

    package init(file: String, methodName: String, lineNumber: Int?, column: Int?) {
        self.file = file
        self.methodName = methodName
        self.lineNumber = lineNumber
        self.column = column
    }

    /// `methodName (file:line:column)`, as a JavaScript stack prints it.
    package var description: String {
        var location = file.isEmpty ? "<unknown>" : file
        if let lineNumber {
            location += ":\(lineNumber)"
            if let column { location += ":\(column)" }
        }
        return "\(methodName.isEmpty ? "<anonymous>" : methodName) (\(location))"
    }
}

/// An uncaught exception, or one JavaScript reported. React's component
/// stack, when it has one, ends the message.
package struct ReactJavaScriptException: Sendable, Equatable {
    package var message: String
    package var stack: [ReactJavaScriptStackFrame]
    package var isFatal: Bool

    /// The message, then a line per frame of `stack`.
    package func formatted(stack frames: [ReactJavaScriptStackFrame]) -> String {
        ([(isFatal ? "Fatal: " : "") + message] + frames.map { "    at \($0.description)" })
            .joined(separator: "\n")
    }
}

/// What JavaScript logs: a line of `console` output or a reported exception.
package enum ReactJavaScriptLog: Sendable, Equatable {
    case console(ReactJavaScriptLogLevel, String)
    case exception(ReactJavaScriptException)

    init(_ entry: nucleus.react.JavaScriptLogEntry) {
        guard entry.isException else {
            self = .console(ReactJavaScriptLogLevel(entry.level), String(entry.message))
            return
        }
        self = .exception(
            ReactJavaScriptException(
                message: String(entry.message),
                stack: entry.stack.map { frame in
                    ReactJavaScriptStackFrame(
                        file: String(frame.file),
                        methodName: String(frame.methodName),
                        lineNumber: frame.lineNumber < 0 ? nil : Int(frame.lineNumber),
                        column: frame.column < 0 ? nil : Int(frame.column))
                },
                isFatal: entry.isFatal))
    }
}
