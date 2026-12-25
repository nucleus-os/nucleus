package plan

import (
	"os"
	"path/filepath"
	"testing"
)

func TestDiskOwnership(t *testing.T) {
	root := t.TempDir()
	work := filepath.Join(root, "work")
	outputs := filepath.Join(root, "outputs")
	task := filepath.Join(work, "compiler")
	for _, dir := range []string{task, outputs} {
		if err := os.MkdirAll(dir, 0700); err != nil {
			t.Fatal(err)
		}
	}
	data := make([]byte, 1<<20)
	path := filepath.Join(task, "object")
	if err := os.WriteFile(path, data, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Link(path, filepath.Join(outputs, "held")); err != nil {
		t.Fatal(err)
	}
	roots := []string{work, outputs}
	first := diskUsage(t.Context(), "running", roots)
	if first.Incomplete || first.Bytes["work/compiler"] <= first.Bytes["outputs"] {
		t.Fatal(first)
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	last := diskUsage(t.Context(), "retained", roots)
	if last.Incomplete || last.Bytes["outputs"] <= last.Bytes["work/compiler"] {
		t.Fatal(last)
	}
}
