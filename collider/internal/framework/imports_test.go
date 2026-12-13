package framework

import (
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/role"
	digest "github.com/opencontainers/go-digest"
)

// Exercise the driver's actual conditional evaluator with a real compiled
// dependency. Hiding its search path must also hide it from canImport.
func TestCompilerImportEvidence(t *testing.T) {
	owner := role.Linux
	if runtime.GOOS == "darwin" {
		owner = role.MacOS
	} else if _, err := role.FindLinuxToolchain(t.Context()); err != nil {
		t.Skip(err)
	}
	root, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	chain, err := newToolchain(t.Context(), owner, root)
	if err != nil {
		t.Fatal(err)
	}
	d := t.TempDir()
	write := func(name, s string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(d, name), []byte(s), 0644); err != nil {
			t.Fatal(err)
		}
	}
	run := func(fail bool, args ...string) {
		t.Helper()
		cmd := exec.CommandContext(t.Context(), chain.swiftc, args...)
		cmd.Dir, cmd.Env = d, chain.variables
		out, err := cmd.CombinedOutput()
		if (err != nil) != fail || (fail && !strings.Contains(string(out), "MissingGenerated")) {
			t.Fatalf("%v: %v %s", args, err, out)
		}
	}
	write("Base.swift", "public struct Value {}")
	run(false, append(slices.Clone(chain.swiftTarget), "-enable-testing", "-emit-module", "-module-name", "Base", "Base.swift")...)
	write("Consumer.swift", `#if canImport(Base)
@_exported public import struct Base.Value
#endif
#if os(Linux)
import Glibc
#else
import Darwin
#endif
#if NEVER
import Inactive
#endif
`)
	write("Generated.swift", "#if GENERATED\nimport MissingGenerated\n#endif\n")
	files := []string{"Consumer.swift", "Generated.swift"}
	for _, visible := range []bool{false, true} {
		flags := append(slices.Clone(chain.swiftTarget), "-swift-version", "6", "-module-name", "Consumer", "-parse-as-library")
		if visible {
			flags = append(flags, "-I", d)
		}
		run(false, append(append(slices.Clone(flags), "-typecheck"), files...)...)
		run(false, importArguments(flags, files, "observed")...)
		data, err := os.ReadFile(filepath.Join(d, "observed"))
		if err != nil {
			t.Fatal(err)
		}
		system := "Glibc"
		if owner == role.MacOS {
			system = "Darwin"
		}
		got := strings.Fields(string(data))
		if slices.Contains(got, "Base") != visible || !slices.Contains(got, system) || slices.Contains(got, "MissingGenerated") || slices.Contains(got, "Inactive") {
			t.Fatalf("visible %v: %v", visible, got)
		}
	}
	run(true, append(slices.Clone(chain.swiftTarget), "-typecheck", "-DGENERATED", "Generated.swift")...)
}

func TestDirectImportsOnCachedEvidence(t *testing.T) {
	d := Declarations{Modules: []Module{
		{Name: "Base"}, {Name: "Middle", Imports: Imports("Base")}, {Name: "Native", Kind: CLibrary},
		{Name: "Consumer", Imports: []Import{{Name: "Middle"}, Only("Base", Linux), {Name: "Native", Use: LinkOnly}}},
	}}
	graph, err := NewGraph(d)
	if err != nil {
		t.Fatal(err)
	}
	m := graph.Module("Consumer")
	raw := []byte("Base\nMiddle\n")
	file := filepath.Join(t.TempDir(), "imports")
	if err := os.WriteFile(file, raw, 0644); err != nil {
		t.Fatal(err)
	}
	outputs := map[string]string{"imports": digest.FromBytes(raw).String()}
	for _, owner := range []string{role.Linux, role.MacOS} {
		b := Build{Graph: graph, Configuration: Release, Role: owner}
		if slices.Contains(b.reachable(m, false), "Native") || !slices.Contains(b.dependencies(m), "Native") {
			t.Fatal("link-only access")
		}
		check := b.compile(m).Verify
		err := check(outputs, func(string) (string, error) { return file, nil })
		if owner == role.Linux && err != nil {
			t.Fatal(err)
		}
		if owner == role.MacOS && (err == nil || !strings.Contains(err.Error(), "Base")) {
			t.Fatalf("transitive import: %v", err)
		}
		if err := check(nil, nil); err == nil {
			t.Fatal("missing evidence accepted")
		}
	}
}
