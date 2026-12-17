package release

import (
	"bytes"
	"compress/gzip"
	"context"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/environmenttest"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Use the actual digester. A successful exit on removal would let the
// release check approve a binary incompatible with an existing client.
func TestCompatibility(t *testing.T) {
	dir := t.TempDir()
	env := &task.Env{
		Fetch: func(ctx context.Context, producer, mode string) (string, error) {
			return filepath.Join(dir, "length."+mode+".json"), nil
		},
		Execute: func(ctx context.Context, actions []task.Action) error {
			for _, action := range actions {
				if out, err := action.Command.Exec().CombinedOutput(); err != nil {
					return fmt.Errorf("%s: %w: %s", action.Name, err, out)
				}
			}
			return nil
		},
	}
	// The Linux role's toolchain runs in the root its release check uses.
	var owner string
	var tools *process.Root
	switch runtime.GOOS {
	case "linux":
		owner = role.Linux
		env.Environment = environmenttest.Trees(t, linuxroot.Compile.Trees()...)
		root, err := linuxroot.Compile.Root(t.Context(), env)
		if err != nil {
			t.Fatal(err)
		}
		tools = root.Write(dir)
	case "darwin":
		owner = role.MacOS
	default:
		t.Skip("native SDK role required")
	}
	run := func(tool string, args ...string) (string, error) {
		command := process.Command{
			Path: linuxroot.SwiftBin + "/" + tool, Args: args, Dir: dir, Env: linuxroot.SwiftVariables(), Isolated: true, Root: tools,
		}
		if owner == role.MacOS {
			command = process.Command{Path: "/usr/bin/xcrun", Args: append([]string{"--sdk", "macosx", tool}, args...), Dir: dir, Env: os.Environ()}
		}
		out, err := command.Exec().CombinedOutput()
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
			err := compare(t.Context(), env, tools, "check", owner, "report", dir, dir)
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
