package plan

import (
	"archive/tar"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// DifferencesDirectory holds, in a run's directory, both copies of every
// output a reproduction rebuilt differently: for each task, SLOT.stored and
// SLOT.rebuilt.
const DifferencesDirectory = "differences"

// diverge fails a reproduction that rebuilt the named outputs of t
// differently from its stored product. It keeps both copies of each in the
// run's directory, the rebuilt one out of the directory t executed in, and
// names the entries they disagree on. The stored product then serves the
// task's consumers: each of them is rebuilt from verified inputs, so one run
// finds every task that does not reproduce, and each failure is that task's
// own.
func (p *planner) diverge(ctx context.Context, t task.Task, result *Result, stored product.VerifiedProduct, executed string, rebuilt map[string]string, slots []string) error {
	session, err := p.open(ctx)
	if err != nil {
		return err
	}
	directory := filepath.Join(session.Dir(), DifferencesDirectory, t.Name)
	if err := os.MkdirAll(directory, 0755); err != nil {
		return err
	}
	shown := directory
	if relative, err := filepath.Rel(p.Workspace, directory); err == nil {
		shown = relative
	}
	var text strings.Builder
	fmt.Fprintf(&text, "rebuilt outputs differ from the stored product; %s holds both:", shown)
	var kept error
	for _, slot := range slots {
		descriptor := stored.Outputs[slot]
		fmt.Fprintf(&text, "\n  %s: stored %s, rebuilt %s", slot, descriptor.Digest, result.Outputs[slot])
		after, before := filepath.Join(directory, slot+".rebuilt"), filepath.Join(directory, slot+".stored")
		if err := take(executed, rebuilt[slot], after); err != nil {
			kept = errors.Join(kept, fmt.Errorf("keep the rebuilt %s: %w", slot, err))
			continue
		}
		if err := p.materialize(ctx, descriptor, before); err != nil {
			kept = errors.Join(kept, fmt.Errorf("keep the stored %s: %w", slot, err))
			continue
		}
		for _, line := range entryDifferences(before, after) {
			fmt.Fprintf(&text, "\n    %s", line)
		}
	}
	outputs := make(map[string]string, len(stored.Outputs))
	for slot, output := range stored.Outputs {
		outputs[slot] = output.Digest.String()
	}
	p.mu.Lock()
	p.remote[t.Name] = stored
	result.Diverged, result.Outputs = slots, outputs
	p.mu.Unlock()
	return errors.Join(errors.New(text.String()), kept)
}

// entryDifferences names the entries two archives of one output disagree
// on, for a person to start from: the first few, then how many more. It
// names none of an output that is not an archive.
func entryDifferences(stored, rebuilt string) []string {
	before, err := entries(stored)
	if err != nil {
		return nil
	}
	after, err := entries(rebuilt)
	if err != nil {
		return nil
	}
	var lines []string
	for name, sum := range before {
		switch other, found := after[name]; {
		case !found:
			lines = append(lines, name+" is only in the stored output")
		case other != sum:
			lines = append(lines, name+" differs")
		}
	}
	for name := range after {
		if _, found := before[name]; !found {
			lines = append(lines, name+" is only in the rebuilt output")
		}
	}
	if len(lines) == 0 {
		return []string{"every entry agrees; the archives order or pad them differently"}
	}
	slices.Sort(lines)
	const shown = 12
	if len(lines) > shown {
		lines = append(lines[:shown], fmt.Sprintf("and %d more", len(lines)-shown))
	}
	return lines
}

// entries digests each entry of a tar archive: everything its header says
// of it, and its bytes.
func entries(path string) (map[string]string, error) {
	file, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	reader := tar.NewReader(file)
	found := map[string]string{}
	for {
		header, err := reader.Next()
		if errors.Is(err, io.EOF) {
			return found, nil
		}
		if err != nil {
			return nil, err
		}
		sum := sha256.New()
		fmt.Fprintf(sum, "%d %o %d %d %q %q %d %q %d %d %d %v\n", header.Typeflag, header.Mode, header.Uid, header.Gid,
			header.Uname, header.Gname, header.ModTime.UnixNano(), header.Linkname, header.Size,
			header.Devmajor, header.Devminor, header.PAXRecords)
		if _, err := io.Copy(sum, reader); err != nil {
			return nil, err
		}
		found[header.Name] = hex.EncodeToString(sum.Sum(nil))
	}
}
