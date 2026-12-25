package applecontract

import (
	"bytes"
	"context"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// A client keys on the contract, so it can start early only when the
// contract is handed on with the module and is what the client declares.
func TestContractIsHandedOnWithTheModule(t *testing.T) {
	graph, err := framework.NewGraph(framework.Declarations{Modules: []framework.Module{{Name: "Base", Kind: framework.Library}}})
	if err != nil {
		t.Fatal(err)
	}
	build := framework.Build{Graph: graph, Role: role.MacOS, Configuration: framework.Release}
	base := build.CompileTask("Base")
	tree := filepath.Join(t.TempDir(), "interface")
	if err := os.Mkdir(tree, 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(tree, "Base.swiftinterface"), []byte("public func f()\n"), 0644); err != nil {
		t.Fatal(err)
	}
	for _, early := range []bool{false, true} {
		tasks := []task.Task{{
			Name: base, Early: []string{"interface", "module"}, Reads: map[string][]string{base: {"module", "interface"}},
			Run: func(_ context.Context, env *task.Env, directory string) (map[string]string, error) {
				outputs := map[string]string{"interface": filepath.Join(directory, "interface.tar")}
				if err := archive.Write(tree, outputs["interface"]); err != nil {
					return nil, err
				}
				if early {
					return outputs, env.Offer(maps.Clone(outputs))
				}
				return outputs, nil
			},
		}}
		Attach(tasks, build)
		if got := tasks[0].Reads[base]; !slices.Equal(got, []string{"module", "contract"}) {
			t.Errorf("a client declares %v", got)
		}
		if !slices.Contains(tasks[0].Early, "contract") {
			t.Errorf("the early outputs are %v", tasks[0].Early)
		}
		var offered map[string]string
		outputs, err := tasks[0].Run(t.Context(), &task.Env{Offer: func(outputs map[string]string) error {
			offered = outputs
			return nil
		}}, t.TempDir())
		if err != nil {
			t.Fatal(err)
		}
		if body, err := os.ReadFile(outputs["contract"]); err != nil || len(body) == 0 {
			t.Errorf("returned the contract %q: %v", body, err)
		}
		if early && offered["contract"] != outputs["contract"] {
			t.Errorf("handed on %v and returned %v", offered, outputs)
		}
	}
}

func TestPatchVersionKeepsClientKey(t *testing.T) {
	original := `// swift-interface-format-version: 1.0
// swift-compiler-version: Apple Swift version 6.4.2 (swiftlang-6.4.2.1.9 clang-2100.4.1.1)
// swift-module-flags: -target arm64-apple-macos27 -enable-library-evolution
// swift-module-flags-ignorable: -strict-memory-safety -interface-compiler-version 6.4.2
package func draw() -> Int
@inlinable public func value() -> Int { 1 }
`
	compare := func(candidate string) bool {
		return bytes.Equal(normalized([]byte(original)), normalized([]byte(candidate)))
	}
	if !compare(strings.ReplaceAll(original, "6.4.2", "6.4.4")) {
		t.Fatal("compiler build metadata invalidated clients")
	}
	for from, to := range map[string]string{
		"6.4.2": "6.5.0", "macos27": "macos28", "draw": "redraw", "{ 1 }": "{ 2 }", "-strict-memory-safety": "",
	} {
		if compare(strings.ReplaceAll(original, from, to)) {
			t.Fatalf("missed change to %s", from)
		}
	}
}
