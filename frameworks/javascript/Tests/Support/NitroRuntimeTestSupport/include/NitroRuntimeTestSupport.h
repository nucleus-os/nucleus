#pragma once

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/// What a test runtime's registry holds beside Nitro's built-in classes.
typedef enum {
  /// Nothing.
  NitroRuntimeTestClassesNone,
  /// `test.Vault`, which a script creates by name, and `test.Receipt`, which
  /// a vault's `issue(value)` returns.
  NitroRuntimeTestClassesRegistered,
  /// `Receipt` for transfer only. No class is created by name.
  NitroRuntimeTestClassesTransferable,
} NitroRuntimeTestClasses;

/// Runs a script in a new Hermes runtime that has Nitro installed with a
/// registry of `classes`, then the microtasks and the dispatched work it
/// left, and destroys the runtime.
///
/// The script's `receiveReceipt()` returns a receipt of value 7 that a second
/// runtime, whose registry holds every class, created and still holds.
///
/// Returns the script's completion value as a string, or the error it threw
/// with `threw` set. The caller frees the string.
char* _Nonnull NitroRuntimeTestEvaluate(const char* _Nonnull script, NitroRuntimeTestClasses classes, bool* _Nonnull threw);

#ifdef __cplusplus
}
#endif
