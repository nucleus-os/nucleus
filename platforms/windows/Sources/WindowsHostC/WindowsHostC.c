#include "WindowsHostC.h"

HINSTANCE bitmeadow_windows_instance(void) { return GetModuleHandleW(NULL); }
