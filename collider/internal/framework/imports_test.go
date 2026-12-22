package framework

import (
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/environmenttest"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	digest "github.com/opencontainers/go-digest"
)

// Exercise the driver's actual conditional evaluator with a real compiled
// dependency. Hiding its search path must also hide it from canImport.
func TestCompilerImportEvidence(t *testing.T) {
	owner, tree := role.Linux, ""
	if runtime.GOOS == "darwin" {
		owner = role.MacOS
	} else {
		tree = environmenttest.Tree(t, linuxroot.Swift)
	}
	root, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	baseline, err := role.Load(root)
	if err != nil {
		t.Fatal(err)
	}
	chain, err := hostToolchain(owner, baseline.MacOS.Xcode, root, tree)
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
	for _, form := range []string{"@testable import Base", "@_implementationOnly import Base", "@_exported import Base", "internal import struct Base.Value"} {
		write("Attributed.swift", form+"\n")
		flags := append(slices.Clone(chain.swiftTarget), "-swift-version", "6", "-I", d, "-module-name", "Consumer")
		run(false, append(slices.Clone(flags), "-typecheck", "Attributed.swift")...)
		run(false, importArguments(flags, []string{"Attributed.swift"}, "observed")...)
		raw, err := os.ReadFile(filepath.Join(d, "observed"))
		if err != nil || !slices.Contains(strings.Fields(string(raw)), "Base") {
			t.Fatalf("%s: %s %v", form, raw, err)
		}
	}

	// An interface may carry a dependency in a public signature even
	// when the source used no re-export. Load just the printed interface,
	// with the build's binaries and the implementation dependency absent.
	write("Face.swift", "public import Base\npublic func echo(_ v: Base.Value) -> Base.Value { v }\n")
	run(false, append(slices.Clone(chain.swiftTarget), "-swift-version", "6", "-I", d, "-module-name", "Face", "-enable-library-evolution", "-emit-module-interface-path", "Face.swiftinterface", "-emit-module", "Face.swift")...)
	client := t.TempDir()
	if err := os.Rename(filepath.Join(d, "Face.swiftinterface"), filepath.Join(client, "Face.swiftinterface")); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(client, "Client.swift"), []byte("import Face\n"), 0644); err != nil {
		t.Fatal(err)
	}
	cmd := exec.CommandContext(t.Context(), chain.swiftc, append(slices.Clone(chain.swiftTarget), "-typecheck", "-module-cache-path", filepath.Join(client, "cache"), "-I", client, "Client.swift")...)
	cmd.Dir, cmd.Env = client, chain.variables
	if out, err := cmd.CombinedOutput(); err == nil || !strings.Contains(string(out), "Base") {
		t.Fatalf("expected a missing signature dependency: %v %s", err, out)
	}
}

func TestHeaderImportEvidenceWithWindowsPaths(t *testing.T) {
	c := compilation{
		variant: variant{Role: role.Windows, Configuration: "sdk"},
		Module:  "Loader",
		Dependencies: []dependency{
			{Module: "VulkanC", Kind: SystemLibrary},
			{Module: "Trace", Kind: CLibrary},
			{Module: "Unused", Kind: CLibrary},
		},
	}
	// A native separator, a Make-escaped separator, and a forward slash
	// are all valid in Clang's output. Include a path with a space and
	// an unrelated header whose name resembles another module.
	for _, separator := range []string{`\`, `\\`, "/"} {
		t.Run(separator, func(t *testing.T) {
			dir := t.TempDir()
			header := func(module string) string {
				return strings.Join([]string{"C:", "nucleus build", "imports", c.compileTask(module), "include", "bridge.h"}, separator)
			}
			data := "Loader.o: " + header("VulkanC") + " \\\n " + header("Trace") + " " + header("UnusedExtra")
			if err := os.WriteFile(filepath.Join(dir, "headers-0.d"), []byte(data), 0644); err != nil {
				t.Fatal(err)
			}
			if err := c.headerReads(dir, 1); err != nil {
				t.Fatal(err)
			}
			got, err := os.ReadFile(filepath.Join(dir, "header-imports"))
			if err != nil {
				t.Fatal(err)
			}
			if !slices.Equal(strings.Fields(string(got)), []string{"VulkanC", "Trace"}) {
				t.Fatalf("header imports = %q; expected VulkanC and Trace", got)
			}
		})
	}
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
		if slices.Contains(b.CompileDependencies(m), "Native") || !slices.Contains(b.linkDependencies(m), "Native") {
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
