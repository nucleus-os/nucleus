package trace

import (
	"os"
	"strconv"
	"strings"

	"golang.org/x/sys/unix"
)

// Sample reads the machine's pressure now. What a platform does not report
// stays zero: Linux reports every field, macOS the free space.
func Sample(checkout, cache string) Pressure {
	var pressure Pressure
	if data, err := os.ReadFile("/proc/loadavg"); err == nil {
		if fields := strings.Fields(string(data)); len(fields) > 0 {
			pressure.Load1, _ = strconv.ParseFloat(fields[0], 64)
		}
	}
	if data, err := os.ReadFile("/proc/meminfo"); err == nil {
		for line := range strings.Lines(string(data)) {
			if rest, ok := strings.CutPrefix(line, "MemAvailable:"); ok {
				if fields := strings.Fields(rest); len(fields) > 0 {
					pressure.MemoryAvailableKB, _ = strconv.ParseInt(fields[0], 10, 64)
				}
			}
		}
	}
	pressure.CPUStall = stall("/proc/pressure/cpu")
	pressure.MemoryStall = stall("/proc/pressure/memory")
	pressure.IOStall = stall("/proc/pressure/io")
	pressure.CheckoutFreeKB = freeKB(checkout)
	pressure.CacheFreeKB = freeKB(cache)
	return pressure
}

// Machine names the system and kernel a run executes on, as the machine
// reports them: Linux in its os-release file, macOS in its system version.
// What a platform does not report stays empty.
func Machine() (system, kernel string) {
	var name unix.Utsname
	if unix.Uname(&name) == nil {
		kernel = unix.ByteSliceToString(name.Sysname[:]) + " " + unix.ByteSliceToString(name.Release[:])
	}
	if data, err := os.ReadFile("/etc/os-release"); err == nil {
		for line := range strings.Lines(string(data)) {
			if value, ok := strings.CutPrefix(line, "PRETTY_NAME="); ok {
				system = strings.Trim(strings.TrimSpace(value), `"`)
			}
		}
	}
	if data, err := os.ReadFile("/System/Library/CoreServices/SystemVersion.plist"); err == nil {
		if _, rest, ok := strings.Cut(string(data), "<key>ProductVersion</key>"); ok {
			if _, rest, ok = strings.Cut(rest, "<string>"); ok {
				version, _, _ := strings.Cut(rest, "</string>")
				system = "macOS " + strings.TrimSpace(version)
			}
		}
	}
	return system, kernel
}

// stall is the share of the last ten seconds in which some task waited on
// the resource, from the kernel's pressure stall information.
func stall(path string) float64 {
	data, err := os.ReadFile(path)
	if err != nil {
		return 0
	}
	for line := range strings.Lines(string(data)) {
		if !strings.HasPrefix(line, "some ") {
			continue
		}
		for field := range strings.FieldsSeq(line) {
			if value, ok := strings.CutPrefix(field, "avg10="); ok {
				percent, _ := strconv.ParseFloat(value, 64)
				return percent / 100
			}
		}
	}
	return 0
}

func freeKB(path string) int64 {
	if path == "" {
		return 0
	}
	var stat unix.Statfs_t
	if err := unix.Statfs(path, &stat); err != nil {
		return 0
	}
	return int64(stat.Bavail) * int64(stat.Bsize) / 1024
}
