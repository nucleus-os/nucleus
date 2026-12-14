// Desktop diagnosis only. A debugger break-in thread cannot enter a child
// that is stuck holding the Wine loader lock. Walk our own child's stacks
// from here instead, without changing its executable or its DLLs.
#include <Windows.h>
#include <DbgHelp.h>
#include <TlHelp32.h>
#include <cstdio>

static void trace(HANDLE process, DWORD id) {
  std::printf("Thread %04lx\n", id);
  HANDLE thread = OpenThread(THREAD_SUSPEND_RESUME | THREAD_GET_CONTEXT |
                                 THREAD_QUERY_INFORMATION,
                             FALSE, id);
  if (!thread || SuspendThread(thread) == DWORD(-1)) {
    std::printf("Cannot suspend thread: %lu\n", GetLastError());
    if (thread)
      CloseHandle(thread);
    return;
  }
  CONTEXT context{};
  context.ContextFlags = CONTEXT_FULL;
  if (GetThreadContext(thread, &context)) {
    STACKFRAME64 frame{};
    frame.AddrPC = {context.Rip, 0, AddrModeFlat};
    frame.AddrStack = {context.Rsp, 0, AddrModeFlat};
    frame.AddrFrame = {context.Rbp, 0, AddrModeFlat};
    for (unsigned i = 0; i < 48; ++i) {
      if (!StackWalk64(IMAGE_FILE_MACHINE_AMD64, process, thread, &frame,
                       &context, nullptr, SymFunctionTableAccess64,
                       SymGetModuleBase64, nullptr) ||
          !frame.AddrPC.Offset)
        break;
      auto pc = frame.AddrPC.Offset;
      IMAGEHLP_MODULE64 module{};
      module.SizeOfStruct = sizeof(module);
      SymGetModuleInfo64(process, pc, &module);
      std::printf("  %016llx %s+%llx\n", pc, module.ModuleName,
                  pc - module.BaseOfImage);
    }
  } else {
    std::printf("Cannot read thread context: %lu\n", GetLastError());
  }
  ResumeThread(thread);
  CloseHandle(thread);
}

int main() {
  setvbuf(stdout, nullptr, _IONBF, 0);
  STARTUPINFOA startup{};
  startup.cb = sizeof(startup);
  PROCESS_INFORMATION child{};
  char command[] = "Z:\\tmp\\app\\probe.exe";
  if (!CreateProcessA(nullptr, command, nullptr, nullptr, TRUE, 0, nullptr,
                      nullptr, &startup, &child)) {
    std::printf("Cannot launch scheduling probe: %lu\n", GetLastError());
    return 1;
  }
  CloseHandle(child.hThread);
  DWORD status = 1;
  DWORD wait = WaitForSingleObject(child.hProcess, 8000);
  if (wait == WAIT_OBJECT_0) {
    GetExitCodeProcess(child.hProcess, &status);
  } else if (wait != WAIT_TIMEOUT) {
    std::printf("Cannot wait for child: %lu\n", GetLastError());
  } else if (SymInitialize(child.hProcess, nullptr, TRUE)) {
    std::printf("Stalled child %04lx, primary thread %04lx\n",
                child.dwProcessId, child.dwThreadId);
    HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
    THREADENTRY32 entry{};
    entry.dwSize = sizeof(entry);
    if (snapshot != INVALID_HANDLE_VALUE && Thread32First(snapshot, &entry)) {
      do {
        if (entry.th32OwnerProcessID == child.dwProcessId)
          trace(child.hProcess, entry.th32ThreadID);
      } while (Thread32Next(snapshot, &entry));
    } else {
      std::printf("Cannot enumerate threads: %lu\n", GetLastError());
    }
    if (snapshot != INVALID_HANDLE_VALUE)
      CloseHandle(snapshot);
    SymCleanup(child.hProcess);
  } else {
    std::printf("Cannot initialize symbols: %lu\n", GetLastError());
  }
  CloseHandle(child.hProcess);
  return status;
}
