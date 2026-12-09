package execution

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/graph"
	"github.com/nucleus-os/nucleus/collider/internal/process"
)

func TestRunRecordsFailuresAndIndependentOutput(t *testing.T) {
	dir, err := Run(context.Background(), t.TempDir(), []Action{
		{Task: graph.Task{Name: "compile"}, Command: process.Command{Path: "/usr/bin/false"}},
		{Task: graph.Task{Name: "link", Dependencies: []string{"compile"}}},
		{Task: graph.Task{Name: "check"}, Command: process.Command{Path: "/usr/bin/printf", Args: []string{"checked"}}},
	}, nil)
	if err == nil {
		t.Fatal("expected a failed run")
	}
	for name, expected := range map[string][]string{
		"plan.json":     {"task-0003.log", "compile"},
		"events.jsonl":  {`"state":"failed"`, `"state":"blocked"`, `"state":"passed"`},
		"summary.json":  {`"state": "failed"`},
		"task-0003.log": {"checked"},
	} {
		data, err := os.ReadFile(filepath.Join(dir, name))
		if err != nil {
			t.Fatal(err)
		}
		for _, fragment := range expected {
			if !strings.Contains(string(data), fragment) {
				t.Errorf("%s is missing %q", name, fragment)
			}
		}
	}
}
