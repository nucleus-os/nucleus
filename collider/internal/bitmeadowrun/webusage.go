package bitmeadowrun

import (
	"fmt"
	"net/http"
	"os"
	"strconv"
	"strings"
)

// Linux x86_64 exposes user and system CPU time in /proc in units of
// USER_HZ (100 Hz). Include reaped children and follow the threads that
// created the renderer, GPU and other processes in this disposable profile.
func browserTicks(pid string, seen map[string]bool) (int64, error) {
	if seen[pid] {
		return 0, nil
	}
	seen[pid] = true
	dir := "/proc/" + pid
	data, err := os.ReadFile(dir + "/stat")
	if err != nil {
		return 0, err
	}
	line := string(data)
	fields := strings.Fields(line[strings.LastIndexByte(line, ')')+1:])
	if len(fields) < 15 {
		return 0, fmt.Errorf("incomplete process accounting for %s", pid)
	}
	var ticks int64
	for _, value := range fields[11:15] {
		n, err := strconv.ParseInt(value, 10, 64)
		if err != nil {
			return 0, err
		}
		ticks += n
	}
	threads, err := os.ReadDir(dir + "/task")
	if err != nil {
		return 0, err
	}
	for _, thread := range threads {
		data, err := os.ReadFile(dir + "/task/" + thread.Name() + "/children")
		if os.IsNotExist(err) {
			continue
		}
		if err != nil {
			return 0, err
		}
		for _, child := range strings.Fields(string(data)) {
			n, err := browserTicks(child, seen)
			if os.IsNotExist(err) {
				continue
			}
			if err != nil {
				return 0, err
			}
			ticks += n
		}
	}
	return ticks, nil
}

func writeBrowserUsage(w http.ResponseWriter, pid int64) {
	seen := make(map[string]bool)
	ticks, err := browserTicks(strconv.FormatInt(pid, 10), seen)
	if err != nil || len(seen) < 3 {
		http.Error(w, fmt.Sprintf("incomplete Chromium process tree (%d processes, %v)", len(seen), err), 503)
		return
	}
	w.Header().Set("Content-Type", "text/plain")
	fmt.Fprint(w, ticks*10)
}
