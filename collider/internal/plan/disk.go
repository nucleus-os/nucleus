package plan

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/layout"
)

// Linux sweeps sample allocated bytes separately from the admission guard.
// One du walk counts a hard link only at its first owner. Never follow
// links into a source checkout. Disappearing scratch can truncate a sample.
type diskSample struct {
	Phase      string           `json:"phase"`
	At         time.Time        `json:"at"`
	Bytes      map[string]int64 `json:"bytes"`
	Incomplete bool             `json:"incomplete,omitempty"`
}

func diskUsage(ctx context.Context, phase string, roots []string) diskSample {
	sample := diskSample{Phase: phase, At: time.Now().UTC(), Bytes: map[string]int64{}}
	args := []string{"-B1", "--max-depth=1", "--null", "--"}
	for _, root := range roots {
		if _, err := os.Stat(root); !os.IsNotExist(err) {
			args = append(args, root)
		}
	}
	if len(args) == 4 {
		return sample
	}
	ctx, cancel := context.WithTimeout(ctx, 25*time.Second)
	defer cancel()
	data, err := exec.CommandContext(ctx, "/usr/bin/du", args...).Output()
	sample.Incomplete = err != nil
	for record := range bytes.SplitSeq(data, []byte{0}) {
		size, path, ok := strings.Cut(string(record), "\t")
		if !ok {
			continue
		}
		n, err := strconv.ParseInt(size, 10, 64)
		if err != nil {
			sample.Incomplete = true
			continue
		}
		for _, root := range roots {
			if path == root || filepath.Dir(path) == root {
				key := filepath.Base(root)
				if path != root {
					key += "/" + filepath.Base(path)
				}
				sample.Bytes[key] = n
				break
			}
		}
	}
	return sample
}

// monitorDisk writes each snapshot immediately, including one after the
// final task while the checkout still owns its work directories.
func (p *planner) monitorDisk() func() {
	account, err := cache.Root()
	if err != nil {
		return func() {}
	}
	file, err := os.Create(filepath.Join(p.session.Dir(), "disk.jsonl"))
	if err != nil {
		return func() {}
	}
	roots := []string{account, filepath.Join(p.Workspace, ".bitmeadow", "trees"), layout.WorkRoot(p.Workspace), filepath.Join(p.Workspace, ".bitmeadow", "outputs"), p.session.Dir()}
	return observeDisk(file, roots)
}

func observeDisk(file io.WriteCloser, roots []string) func() {
	done := make(chan struct{})
	stop := make(chan struct{})
	go func() {
		defer close(done)
		defer file.Close()
		writer := json.NewEncoder(file)
		tick := time.NewTicker(time.Minute)
		defer tick.Stop()
		for {
			select {
			case <-stop:
				writer.Encode(diskUsage(context.Background(), "retained", roots))
				return
			case <-tick.C:
				writer.Encode(diskUsage(context.Background(), "running", roots))
			}
		}
	}()
	return func() { close(stop); <-done }
}
