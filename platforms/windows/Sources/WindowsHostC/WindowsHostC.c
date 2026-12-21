#include "WindowsHostC.h"

HINSTANCE nucleus_windows_instance(void) { return GetModuleHandleW(NULL); }
