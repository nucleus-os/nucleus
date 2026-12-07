#pragma once

#include <functional>
#include <string>
#include <vector>

namespace nucleus::react {

// The levels React Native's `console` polyfill passes to `nativeLoggingHook`.
enum class JavaScriptLogLevel {
  Trace,
  Info,
  Warning,
  Error,
};

// One frame of a JavaScript exception's stack, as React Native parses it.
// `lineNumber` and `column` are -1 when the frame does not name them.
struct JavaScriptStackFrame {
  std::string file;
  std::string methodName;
  int lineNumber{-1};
  int column{-1};
};

// A line of `console` output, or an exception `ExceptionsManager` reports.
struct JavaScriptLogEntry {
  JavaScriptLogLevel level{JavaScriptLogLevel::Info};
  std::string message;
  // Exceptions only: the error's parsed stack, and whether the error was
  // fatal. React's component stack, when it has one, ends the message.
  bool isException{false};
  std::vector<JavaScriptStackFrame> stack;
  bool isFatal{false};
};

using JavaScriptLogHandler = std::function<void(const JavaScriptLogEntry &entry)>;

} // namespace nucleus::react
