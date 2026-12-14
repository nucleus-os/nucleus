// Tracy client compiled as a single translation unit (#include "TracyClient.cpp"
// resolved through the header search path into the pinned third-party/tracy
// submodule so its protocol matches the tracy-capture receiver).
//
// Co-located in the TracyBridge module so the ___tracy_* symbols live in the
// same library as TraceBridge.cpp, which the Swift side links directly.
//
// The whole client is inert unless TRACY_ENABLE is defined, which Collider's
// traced configurations define (`collider run --profile` builds one)
// to compile it in. Without the flag TracyClient.cpp is empty.
#include "TracyClient.cpp"
