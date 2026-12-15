#include <emscripten.h>
#include <malloc.h>

extern "C" EMSCRIPTEN_KEEPALIVE unsigned allocatedBytes() { return mallinfo().uordblks; }
