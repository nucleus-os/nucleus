package framework_test

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	. "github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/testlane"
	"oras.land/oras-go/v2/registry/remote"
)

// Exercise the host's actual compiler and linker, including Clang imports,
// source locations emitted by Testing and a native __FILE__ string. A
// Mach-O link also writes a debug map, and a library with symbols a bundle
// beside it, which must carry neither the checkout nor the time its objects
// were extracted.
func TestReproduceFrameworkObjects(t *testing.T) {
	owner, configurations := role.Linux, []Configuration{Release, Address}
	switch runtime.GOOS {
	case "linux":
		baseline, err := role.Load("../../..")
		if err != nil {
			t.Fatal(err)
		}
		chain, err := role.FindLinuxToolchain(t.Context())
		if err != nil {
			t.Skip(err)
		}
		if chain.Release != baseline.SwiftLinux {
			t.Skipf("requires %s, found %s", baseline.SwiftLinux, chain.Release)
		}
	case "darwin":
		symbols := Release
		symbols.Name = "symbols"
		symbols.Layout = func(unit string) LibraryLayout { return LibraryLayout{Symbols: unit + ".dSYM"} }
		owner, configurations = role.MacOS, []Configuration{Release, symbols}
	default:
		t.Skip("no role builds on this host")
	}
	checkout := func() *fixture {
		f := newFixture(t)
		f.write("native/include/Native.h", "int answer(void);\n")
		f.write("native/file.c", "#include \"Native.h\"\nconst char *source = __FILE__;\nint answer(void) { return 42; }\n")
		f.write("other/Other.swift", "import Native\npublic func other() -> Bool { answer() == 42 }\n")
		// Exercise more primary files than batches, including cross-file
		// references and a test whose source location must survive batching.
		for _, name := range []string{"one", "two", "three", "four"} {
			f.write("other-tests/"+name+".swift", "func "+name+"() -> String { #filePath }\n")
		}
		f.edit("other-tests/OtherTests.swift", `@Test func works() {
    #expect([one(), two(), three(), four()] == ["one", "two", "three", "four"].map { "other-tests/" + $0 + ".swift" })
    #expect(other())
    #expect(#filePath == "other-tests/OtherTests.swift")
}
`)
		f.git("add", ".")
		f.declared.Modules = append([]Module{{Name: "Native", Kind: CLibrary, Path: "native"}}, f.declared.Modules...)
		for i, m := range f.declared.Modules {
			if m.Name == "Other" {
				f.declared.Modules[i].Imports = Imports("Native")
			}
		}
		return f
	}
	server := httptest.NewServer(http.NotFoundHandler())
	defer server.Close()
	repository, err := remote.NewRepository(strings.TrimPrefix(server.URL, "http://") + "/products")
	if err != nil {
		t.Fatal(err)
	}
	repository.PlainHTTP = true
	build := func(f *fixture, cache string) map[string]string {
		t.Helper()
		t.Setenv("COLLIDER_CACHE", cache)
		var log bytes.Buffer
		options := plan.Options{Workspace: f.root, Log: &log, Repository: repository}
		graph, err := NewGraph(f.declared)
		if err != nil {
			t.Fatal(err)
		}
		var lanes []testlane.Lane
		for _, config := range configurations {
			build := Build{Graph: graph, Configuration: config, Role: owner}
			lanes = append(lanes, testlane.Lane{Name: "test.other." + config.Name, Build: build, Suites: []string{"OtherTests"}})
		}
		session, err := plan.Run(t.Context(), options, testlane.Tasks(graph, lanes), []string{"test.other.*"})
		if session != nil {
			// Keep the first session open so the second build in this
			// checkout has to use a different work directory.
			t.Cleanup(func() {
				if err := session.Close(); err != nil {
					t.Error(err)
				}
			})
		}
		if err != nil {
			t.Fatalf("%v\n%s", err, log.String())
		}
		outputs := map[string]string{}
		for _, result := range session.Results() {
			outputs[result.Task] = result.Key
			for slot, digest := range result.Outputs {
				outputs[result.Task+"/"+slot] = digest
			}
		}
		return outputs
	}
	f := checkout()
	want := build(f, t.TempDir())
	roots := []*fixture{f, checkout()}
	if owner == role.MacOS {
		// No mount namespace hides the work slot from a Mac compiler: a
		// Swift object names the slot its imports were staged in. Links
		// name none. A checkout that resolves alone always takes the first.
		roots = roots[1:]
	}
	for _, root := range roots {
		got := build(root, filepath.Join(t.TempDir(), "cold"))
		if len(got) != len(want) {
			t.Errorf("got %d entries, want %d", len(got), len(want))
		}
		for key, digest := range want {
			if got[key] != digest {
				t.Errorf("%s changed in %s: %s -> %s", key, root.root, digest, got[key])
			}
		}
	}
}
