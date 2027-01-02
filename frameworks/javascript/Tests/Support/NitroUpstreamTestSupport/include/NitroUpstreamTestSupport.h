#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Runs `count` cases of upstream's bundle, in order, through upstream's
/// runner: one new Hermes runtime with Nitro and the fixture modules'
/// classes, and a watchdog of `timeoutMs` over each case. The run stops at
/// the first case that fails.
///
/// Returns NULL when every case passed. Otherwise returns the failure, which
/// starts with the failing case's name, as a NUL-terminated string the caller
/// frees.
char* _Nullable NitroUpstreamTestRunCases(const char* _Nonnull bundle, const char* _Nonnull const* _Nonnull names, uint32_t count,
                                          uint32_t timeoutMs);

#ifdef __cplusplus
}
#endif
