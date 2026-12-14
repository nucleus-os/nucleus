#include <ShlObj.h>
#include <Shlwapi.h>
#include <Windows.h>
#include <dbghelp.h>
#include <shellapi.h>
#include <timeapi.h>
#include <wct.h>
#ifndef DESKTOP_CONTROL
static_assert(WINAPI_FAMILY == WINAPI_FAMILY_GAMES);
static_assert(WINAPI_PARTITION_GAMES && !WINAPI_PARTITION_DESKTOP);
auto allowed = &GetCurrentProcess;
auto arguments = &CommandLineToArgvW;
auto symbol = &SymFromAddr;
auto initialize = &SymInitialize;
auto options = &SymGetOptions;
auto setOptions = &SymSetOptions;
#else
auto check01 = &SetUserObjectInformationA;
auto check02 = &GetConsoleMode;
auto check03 = &GetConsoleOutputCP;
auto check04 = &SetConsoleOutputCP;
auto check05 = &timeBeginPeriod;
auto check06 = &timeEndPeriod;
auto check07 = &timeGetDevCaps;
auto check08 = &OpenThreadWaitChainSession;
auto check09 = &GetThreadWaitChain;
auto check10 = &PathIsRelativeA;
auto check11 = &PathIsRelativeW;
auto check12 = &GetPhysicallyInstalledSystemMemory;
auto check13 = &SHGetKnownFolderPath;
auto check14 = &QueryInterruptTimePrecise;
auto check15 = &QueryUnbiasedInterruptTimePrecise;
auto check16 = &GetNamedPipeHandleStateA;
auto check17 = &GetNamedPipeHandleStateW;
auto check18 = &PathFindFileNameW;
#endif
