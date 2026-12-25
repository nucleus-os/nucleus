package winroot

import (
	"bytes"
	"crypto/sha256"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/winlayout"
)

// compilerProbe compares independently planned jobs, without consulting
// the store or interpreting the driver's diagnostic command listing.
type compilerProbe struct {
	command process.Command
	tool    func(string) string
	layout  winlayout.Layout
	maps    []string
}

func (p compilerProbe) run(t *testing.T, tool string, args []string, failure bool, diagnostic string) {
	t.Helper()
	cmd := p.command
	cmd.Path, cmd.Args = p.tool(tool), args
	start := time.Now()
	output, err := cmd.Exec().CombinedOutput()
	t.Logf("%s %s %s", tool, args[0], time.Since(start).Round(time.Millisecond))
	if (err != nil) != failure || !bytes.Contains(output, []byte(diagnostic)) {
		t.Fatalf("%s: expected failure=%t diagnostic=%q, got %v\n%s", tool, failure, diagnostic, err, output)
	}
}

func (p compilerProbe) flags(sdk, direct bool) []string {
	var flags []string
	if p.layout.SDK != "" {
		flags = p.layout.SwiftFlags()
		if direct {
			flags = slices.DeleteFunc(flags, func(flag string) bool { return flag == "-use-ld=lld" })
			flags = append(flags, "-autolink-library", "oldnames", "-autolink-library", "msvcrt", "-Xcc", "-D_MT", "-Xcc", "-D_DLL")
		}
	} else if direct {
		flags = append(flags, "-target", "x86_64-unknown-linux-gnu")
	}
	// Swift records the ordered frontend options in every interface.
	if direct {
		flags = append(flags, "-disable-objc-interop")
	}
	flags = append(flags, "-enable-library-evolution")
	if p.layout.SDK != "" {
		flags = append(flags, "-static", "-debug-info-format=codeview")
	}
	flags = append(flags, p.maps...)
	flags = append(flags, "-swift-version", "6", "-O", "-g", "-module-name", "Probe",
		"-package-name", "Nucleus", "-module-cache-path", "cache", "-I", "Headers")
	frontend := []string{"-disable-incremental-llvm-codegen", "-no-clang-module-breadcrumbs", "-experimental-package-interface-load"}
	if sdk {
		frontend = append(frontend, "-allow-non-resilient-access", "-package-cmo")
	} else {
		flags = append(flags, "-enable-testing")
	}
	if direct {
		flags = append(flags, "-no-auto-bridging-header-chaining", "-dwarf-version=4")
		return append(flags, frontend...)
	}
	for _, flag := range frontend {
		flags = append(flags, "-Xfrontend", flag)
	}
	return flags
}

func (p compilerProbe) compareBuild(t *testing.T, sdk, direct bool) map[string][32]byte {
	t.Helper()
	dir := p.command.Dir
	for name, source := range map[string]string{
		"Headers/module.modulemap": "module Native { header \"Generated.h\" export * }\n",
		"Headers/Generated.h":      "static inline int answer(void) { return 42; }\n",
		"Probe café.swift": `import Native
public struct Value {
    public init() {}
    public func read() -> Int32 { answer() }
    package func double(_ x: Int) -> Int { x &* 2 }
}
`,
		"Client.swift":  "import Probe\nfunc use() -> Int { Value().double(21) }\n",
		"Invalid.swift": "public func invalid() -> MissingType { fatalError() }\n",
	} {
		path := filepath.Join(dir, filepath.FromSlash(name))
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(source), 0644); err != nil {
			t.Fatal(err)
		}
	}
	interfaces := []string{"Probe.swiftinterface", "Probe.private.swiftinterface", "Probe.package.swiftinterface"}
	emit := []string{"-emit-module-interface-path", interfaces[0], "-emit-private-module-interface-path", interfaces[1],
		"-emit-package-module-interface-path", interfaces[2]}
	flags := p.flags(sdk, direct)
	if !direct {
		args := []string{"-c", "-wmo", "-parse-as-library", "Probe café.swift", "-o", "Value.o",
			"-emit-module-path", "Probe.swiftmodule", "-avoid-emit-module-source-info"}
		if sdk {
			args = append(args, "-no-emit-module-separately-wmo")
		}
		p.run(t, "swiftc", slices.Concat(args, flags, emit), false, "")
	} else {
		emit = append(emit, "-emit-module-doc-path", "Probe.swiftdoc", "-emit-abi-descriptor-path", "Probe.abi.json")
		compile := []string{"-frontend", "-c", "Probe café.swift", "-parse-as-library", "-o", "Value.o"}
		if sdk {
			compile = append(compile, "-emit-module-path", "Probe.swiftmodule")
			compile = append(compile, emit...)
		}
		p.run(t, "swift-frontend", slices.Concat(compile, flags), false, "")
		if !sdk {
			module := []string{"-frontend", "-emit-module", "-experimental-skip-non-inlinable-function-bodies-without-types",
				"Probe café.swift", "-parse-as-library", "-o", "Probe.swiftmodule"}
			p.run(t, "swift-frontend", slices.Concat(module, flags, emit), false, "")
		}
		for _, name := range interfaces {
			check := slices.Concat([]string{"-frontend", "-typecheck-module-from-interface", name}, flags)
			severity := "error"
			if name == "Probe.package.swiftinterface" {
				check = append(check, "-downgrade-typecheck-interface-error")
				severity = "warning"
			}
			p.run(t, "swift-frontend", check, false, "")
			data, err := os.ReadFile(filepath.Join(dir, name))
			if err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(filepath.Join(dir, "Broken.swiftinterface"), append(data, "\npublic func broken() -> MissingType\n"...), 0644); err != nil {
				t.Fatal(err)
			}
			check[2] = "Broken.swiftinterface"
			p.run(t, "swift-frontend", check, severity == "error", severity+": cannot find type 'MissingType'")
		}
	}
	client := []string{"-typecheck", "-package-name", "Nucleus", "-I", ".", "-I", "Headers", "-module-cache-path", "cache", "Client.swift"}
	if p.layout.SDK != "" {
		client = append(client, p.layout.SwiftFlags()...)
	}
	p.run(t, "swiftc", client, false, "")
	tool, check := "swiftc", []string{"-typecheck"}
	if direct {
		tool, check = "swift-frontend", []string{"-frontend", "-typecheck"}
	}
	for file, diagnostic := range map[string]string{"Invalid.swift": "error: cannot find type 'MissingType'", "Missing.swift": "Missing.swift"} {
		p.run(t, tool, slices.Concat(check, flags, []string{file}), true, diagnostic)
	}
	result := map[string][32]byte{}
	for _, name := range append(interfaces, "Value.o", "Probe.swiftmodule", "Probe.swiftdoc", "Probe.abi.json") {
		data, err := os.ReadFile(filepath.Join(dir, name))
		if err != nil || len(data) == 0 {
			t.Fatalf("%s: empty or missing (%v)", name, err)
		}
		result[name] = sha256.Sum256(data)
	}
	return result
}

func compareFrontends(t *testing.T, prepare func(*testing.T, string) compilerProbe) {
	// TempDir includes the subtest name. An equals sign in that name
	// would split the debug prefix map in the middle of the path.
	for _, configuration := range []string{"sdk", "release"} {
		t.Run(configuration, func(t *testing.T) {
			build := func(direct bool) map[string][32]byte {
				dir := t.TempDir()
				probe := prepare(t, dir)
				probe.maps = append(probe.maps, "-debug-prefix-map", dir+"=.")
				return probe.compareBuild(t, configuration == "sdk", direct)
			}
			driver, frontend := build(false), build(true)
			for name, want := range driver {
				if got := frontend[name]; got != want {
					t.Errorf("%s differs: driver %x, frontend %x", name, want, got)
				}
			}
		})
	}
}
