package cache

// environments is the budget's share for the Linux environment's trees,
// which a Linux host assembles and keeps extracted.
const environments = 10 << 30

// emulator is the budget's share for the Android emulator and its system
// image, which only a Linux host runs and keeps extracted.
const emulator = 10 << 30
