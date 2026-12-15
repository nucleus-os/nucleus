package release

import (
	"bytes"
	"compress/gzip"
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Use the actual digester. A successful exit on removal would let the
// release check approve a binary incompatible with an existing client.
func TestCompatibility(t *testing.T) {
	var bin, owner string
	switch runtime.GOOS {
	case "linux":
		chain, err := role.FindLinuxToolchain(t.Context())
		if err != nil {
			t.Skip(err)
		}
		bin, owner = chain.Bin, role.Linux
	case "darwin":
		path, err := exec.CommandContext(t.Context(), "/usr/bin/xcrun", "--find", "swiftc").Output()
		if err != nil {
			t.Skip(err)
		}
		bin, owner = filepath.Dir(strings.TrimSpace(string(path))), role.MacOS
	default:
		t.Skip("native SDK role required")
	}
	dir := t.TempDir()
	run := func(tool string, args ...string) (string, error) {
		cmd := exec.CommandContext(t.Context(), filepath.Join(bin, tool), args...)
		cmd.Dir = dir
		out, err := cmd.CombinedOutput()
		return string(out), err
	}
	must := func(tool string, args ...string) {
		t.Helper()
		if out, err := run(tool, args...); err != nil {
			t.Fatalf("%s: %v: %s", tool, err, out)
		}
	}
	for _, method := range []string{"distance", "length"} {
		if err := os.WriteFile(filepath.Join(dir, "Fixture.swift"), []byte("public func "+method+"() -> Int { 1 }\n"), 0644); err != nil {
			t.Fatal(err)
		}
		must("swiftc", "-enable-library-evolution", "-emit-module", "Fixture.swift")
		for _, mode := range []string{"api", "abi"} {
			args := []string{"-dump-sdk", "-module", "Fixture", "-I", dir, "-abort-on-module-fail", "-o", method + "." + mode + ".json"}
			if mode == "abi" {
				args = append(args, "-abi")
			}
			must("swift-api-digester", args...)
		}
	}
	env := &task.Env{
		Fetch: func(ctx context.Context, producer, mode string) (string, error) {
			return filepath.Join(dir, "length."+mode+".json"), nil
		},
		Execute: func(ctx context.Context, actions []task.Action) error {
			for _, action := range actions {
				c := action.Command
				cmd := exec.CommandContext(ctx, c.Path, c.Args...)
				cmd.Dir, cmd.Env = c.Dir, c.Env
				if out, err := cmd.CombinedOutput(); err != nil {
					return fmt.Errorf("%s: %w: %s", action.Name, err, out)
				}
			}
			return nil
		},
	}
	if err := os.Mkdir(filepath.Join(dir, "abi"), 0755); err != nil {
		t.Fatal(err)
	}
	// Change one baseline at a time so a failure in the first check cannot
	// disguise a missing second check.
	for _, changed := range []string{"api", "abi", "recorded"} {
		t.Run(changed, func(t *testing.T) {
			for _, mode := range contracts {
				method := "length"
				if mode == changed {
					method = "distance"
				}
				data, err := os.ReadFile(filepath.Join(dir, method+"."+mode+".json"))
				if err != nil {
					t.Fatal(err)
				}
				var buf bytes.Buffer
				w := gzip.NewWriter(&buf)
				if _, err := w.Write(data); err != nil {
					t.Fatal(err)
				}
				if err := w.Close(); err != nil {
					t.Fatal(err)
				}
				if err := os.WriteFile(filepath.Join(dir, "abi", owner+"."+mode+".json.gz"), buf.Bytes(), 0644); err != nil {
					t.Fatal(err)
				}
			}
			err := compare(t.Context(), env, "check", owner, "report", dir, dir)
			if changed == "recorded" {
				if err != nil {
					t.Fatal(err)
				}
			} else if err == nil || !strings.Contains(err.Error(), "distance") || !strings.Contains(err.Error(), "check."+changed) {
				t.Fatalf("expected diagnostic naming distance, got %v", err)
			}
		})
	}
}

func TestFacadeCompatibility(t *testing.T) {
	one := []byte(`{"ABIRoot":{"children":[{"kind":"Import","moduleName":"Shapes"}]}}`)
	both := []byte(`{"ABIRoot":{"children":[{"kind":"Import","moduleName":"Shapes"},{"kind":"Import","moduleName":"Drawing"}]}}`)
	if err := checkModules(one, both); err != nil {
		t.Fatal(err)
	}
	if err := checkModules(both, one); err == nil || !strings.Contains(err.Error(), "Drawing") {
		t.Fatalf("expected the missing facade, got %v", err)
	}
	for _, bad := range []string{"", "{}", "null"} {
		if err := checkModules([]byte(bad), one); err == nil {
			t.Fatalf("accepted invalid baseline %q", bad)
		}
	}
}
