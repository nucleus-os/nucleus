package compile_test

import (
	"context"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/compile"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// A check loads the public interfaces alone, as a client outside the checkout
// would, and refuses one that imports an implementation module.
func TestAnInterfaceIsLoadedAsAClientLoadsIt(t *testing.T) {
	for _, test := range []struct {
		name, text, record string
		refused            []string
	}{
		{
			name:   "public and system imports",
			text:   "// swift-module-flags: -module-name Face\npublic import Base\nimport Swift\npublic import Darwin.C\n",
			record: `{"imports":["Base","Darwin","Swift"]}`,
		},
		{
			name:    "an implementation import",
			text:    "import Base\n@_exported import Detail\n",
			refused: []string{"Face", "Detail"},
		},
	} {
		t.Run(test.name, func(t *testing.T) {
			b := newBench(t)
			held := map[string]string{}
			for module, text := range map[string]string{"Base": "import Swift\n", "Face": test.text} {
				tree, path := t.TempDir(), filepath.Join(t.TempDir(), module+".tar")
				b.write(filepath.Join(tree, module+".swiftinterface"), text)
				b.write(filepath.Join(tree, module+".private.swiftinterface"), text)
				if err := archive.Write(tree, path); err != nil {
					t.Fatal(err)
				}
				held["framework."+module] = path
			}
			b.env.Fetch = func(_ context.Context, producer, slot string) (string, error) { return held[producer], nil }
			ran := false
			b.env.Execute = func(_ context.Context, actions []task.Action) error {
				ran = true
				if len(actions) != 1 || actions[0].Name != "t.load" {
					t.Errorf("ran %v", actions)
				}
				args := actions[0].Command.Args
				entries, err := os.ReadDir(args[slices.Index(args, "-I")+1])
				var staged []string
				for _, entry := range entries {
					staged = append(staged, entry.Name())
				}
				if err != nil || !slices.Equal(staged, []string{"Base.swiftinterface", "Face.swiftinterface"}) {
					t.Errorf("the client finds %v (%v)", staged, err)
				}
				if got := args[len(args)-1]; got != native(".work/task/Consumer.swift") {
					t.Errorf("the client is %s", got)
				}
				return nil
			}
			outputs, err := compile.Run(t.Context(), b.env, b.directory, compile.Plan{
				Task: "t",
				Exposure: &compile.Exposure{
					Module: "Face", To: "public", Implementation: []string{"Detail"},
					Interfaces: []compile.Import{
						{Module: "Base", Producer: "framework.Base", Slot: "interface"}, {Module: "Face", Producer: "framework.Face", Slot: "interface"},
					},
				},
				Files:   []compile.File{{Path: "Consumer.swift", Contents: "import Face\n"}},
				Sources: compile.Source{Directory: compile.Task, Files: []string{"Consumer.swift"}},
				Commands: []compile.Command{{Name: "load", Path: "/swiftc", Args: []string{
					"-I", compile.Task + "/public", "-module-cache-path", compile.Task + "/cache", compile.Sources,
				}}},
			}, compile.Host{Compiler: func(context.Context) ([]byte, error) {
				t.Error("leased the shared module cache")
				return nil, nil
			}})
			if len(test.refused) > 0 {
				if err == nil || ran || slices.ContainsFunc(test.refused, func(name string) bool { return !strings.Contains(err.Error(), name) }) {
					t.Fatalf("the check gave %v and ran its command: %v", err, ran)
				}
				return
			}
			if err != nil || !ran || len(outputs) != 1 {
				t.Fatalf("the check wrote %v (%v)", outputs, err)
			}
			if data, err := os.ReadFile(outputs["record"]); err != nil || string(data) != test.record {
				t.Errorf("recorded %s (%v), want %s", data, err, test.record)
			}
		})
	}
}
