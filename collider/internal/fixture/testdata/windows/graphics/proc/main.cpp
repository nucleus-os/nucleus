#include <dawn/dawn_proc.h>
#include <cstdio>
#include <cstring>

static unsigned calls;
static WGPUInstance countCall(const WGPUInstanceDescriptor *) {
  ++calls;
  return nullptr;
}

int main() {
  DawnProcTable table{};
  std::memcpy(table.version, dawnProcGetVersion(), sizeof(table.version));
  table.createInstance = countCall;
  dawnProcSetProcs(&table);
  wgpuCreateInstance(nullptr);
  dawnProcSetProcs(nullptr);
  if (calls != 1)
    return 1;
  std::puts("Dawn procedure dispatch ok");
  return 0;
}
