package trace

import (
	"context"
	"os/exec"
	"strconv"
	"strings"
	"time"

	"golang.org/x/sys/unix"
)

// Processor names the machine's processor model, or nothing when the
// machine reports none.
func Processor() string {
	name, err := unix.Sysctl("machdep.cpu.brand_string")
	if err != nil {
		return ""
	}
	return strings.TrimSpace(name)
}

func memoryKB() (int64, int64) {
	total, err := unix.SysctlUint64("hw.memsize")
	if err != nil {
		return 0, 0
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "/usr/bin/vm_stat")
	cmd.Env = []string{"LC_ALL=C"}
	data, err := cmd.Output()
	if err != nil {
		return int64(total / 1024), 0
	}
	// Free and speculative pages are immediately reusable. Don't count
	// inactive pages that may need writeback or double-count purgeable pages.
	var pages int64
	for line := range strings.Lines(string(data)) {
		label, value, _ := strings.Cut(line, ":")
		if label == "Pages free" || label == "Pages speculative" {
			count, err := strconv.ParseInt(strings.TrimSuffix(strings.TrimSpace(value), "."), 10, 64)
			if err != nil {
				return int64(total / 1024), 0
			}
			pages += count
		}
	}
	return int64(total / 1024), pages * int64(unix.Getpagesize()) / 1024
}
