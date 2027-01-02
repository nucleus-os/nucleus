#pragma once

#include <JavaScriptExecutionCxx/Runtime.hpp>
#include <functional>
#include <string>

/// How a case ended: null when it passed, or why it failed, as a string that
/// lasts for the call.
using NitroUpstreamTestCompletion = std::function<void(const char* _Nullable)>;

/// The classes of the fork's two test modules, from their generated tables.
bitmeadow::javascript::ClassTable NitroUpstreamTestClasses() noexcept;

/// Gives a runtime what upstream's cases expect of their host beside Nitro:
/// the platform whose exclusions hold, `gc()`, and
/// `destroyOnBackgroundThread(function)`.
void NitroUpstreamTestInstall(bitmeadow::javascript::Runtime runtime) noexcept;

/// The milliseconds the bundle gives the case `name`, `fallback` when it
/// names none, or zero when what it names is no time.
unsigned NitroUpstreamTestTimeout(bitmeadow::javascript::Runtime runtime, const std::string& name, unsigned fallback) noexcept;

/// Starts the case `name` of the bundle the runtime evaluated. `completion`
/// runs once on the runtime's thread: when the case settles, or before this
/// returns when the case could not start.
void NitroUpstreamTestStart(bitmeadow::javascript::Runtime runtime, const std::string& name,
                            NitroUpstreamTestCompletion completion) noexcept;
