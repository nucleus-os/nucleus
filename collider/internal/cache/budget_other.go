//go:build !linux

package cache

// environments is the budget's share for the Linux environment's trees,
// which only a Linux host holds.
const environments = 0

// emulator is the budget's share for the Android emulator, which only a
// Linux host runs.
const emulator = 0
