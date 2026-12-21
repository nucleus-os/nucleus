// UI Automation's interfaces, which the WinSDK module leaves out, as C
// declares them: through their vtables, which WindowsUI calls and fills.
#ifndef WINDOWS_UIC_H
#define WINDOWS_UIC_H

#include <windows.h>
#if __has_feature(modules)
// UI Automation's headers are no module of their own, so they read the
// whole Windows SDK module rather than only what windows.h imports.
#pragma clang module import WinSDK
#endif
// The SDK declares C vtables only for C-style interfaces.
#define CINTERFACE
#include <UIAutomation.h>
#undef CINTERFACE

#endif
