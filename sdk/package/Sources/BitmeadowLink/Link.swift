// The SDK's archive is already compiled. On Linux nothing else tells the
// linker which Swift libraries it uses, so these imports do. On macOS its
// objects name theirs, and this target's settings name the system's.

#if os(Linux)
import CxxStdlib
import Dispatch
import Foundation
import Glibc
import Observation
import Synchronization
#endif
