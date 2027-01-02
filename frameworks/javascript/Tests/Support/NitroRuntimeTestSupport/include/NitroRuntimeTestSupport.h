#pragma once

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Runs a script in a new Hermes runtime that has Nitro installed, then the
/// microtasks and the dispatched work it left, and destroys the runtime.
///
/// Returns the script's completion value as a string, or the error it threw
/// with `threw` set. The caller frees the string.
char* _Nonnull NitroRuntimeTestEvaluate(const char* _Nonnull script, bool* _Nonnull threw);

#ifdef __cplusplus
}
#endif
