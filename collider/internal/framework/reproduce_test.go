package framework_test

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/cache"
	"github.com/nucleus-os/nucleus/collider/internal/environment"
	"github.com/nucleus-os/nucleus/collider/internal/environmenttest"
	. "github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/testlane"
	"oras.land/oras-go/v2/registry/remote"
)

// Exercise the host's actual compiler and linker, including Clang imports,
// source locations emitted by Testing, a native __FILE__ string and a
// header's checked arithmetic, whose report a sanitizer names by the
// header's path. A Mach-O link also writes a debug map, and a library with
// symbols a bundle beside it, which must carry neither the checkout nor the
// time its objects were extracted. A second resolution of the checkout,
// beside the plan it keeps open, and a resolution of a second checkout
// both write the bytes the first wrote.
func TestReproduceFrameworkObjects(t *testing.T) {
	owner, configurations := role.Linux, []Configuration{Release, Address, Undefined}
	// trees is where a cold account finds the environment's trees.
	var trees string
	switch runtime.GOOS {
	case "linux":
		// A Linux build runs in a root of the environment's trees. Each
		// cold account below takes them from this one, which holds them
		// until the test ends: nothing but the trees is shared, and a
		// test acquires none.
		for _, tree := range slices.Concat(linuxroot.Compile.Trees(), linuxroot.TestRun.Trees()) {
			environmenttest.Tree(t, tree)
		}
		account, err := cache.Root()
		if err != nil {
			t.Fatal(err)
		}
		trees = filepath.Join(account, environment.Section)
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
		f.write("native/include/Native.h", "int answer(void);\nstatic inline int twice(int value) { return value + value; }\n")
		f.write("native/file.c", "#include \"Native.h\"\nconst char *source = __FILE__;\nint answer(void) { return twice(21); }\n")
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
	build := func(f *fixture, account string) map[string]string {
		t.Helper()
		if trees != "" {
			if err := os.MkdirAll(account, 0o755); err != nil {
				t.Fatal(err)
			}
			if err := os.Symlink(trees, filepath.Join(account, environment.Section)); err != nil {
				t.Fatal(err)
			}
		}
		t.Setenv(cache.Isolated, account)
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
			// Keep every session open, so the second build in a checkout
			// resolves beside the first.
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
	if len(want) == 0 {
		t.Fatal("the build produced nothing to compare")
	}
	for _, root := range []*fixture{f, checkout()} {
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
