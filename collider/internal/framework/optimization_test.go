package framework_test

import (
	"bytes"
	"debug/elf"
	"debug/macho"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/environmenttest"
	. "github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"oras.land/oras-go/v2/registry/remote"
)

// The driver drops an optimization flag it does not know without a
// diagnostic, so the host's compiler must show the effect: a client calls
// another module's package function unless package optimization inlines it.
func TestPackageOptimizationInlinesAcrossModules(t *testing.T) {
	owner := role.Linux
	switch runtime.GOOS {
	case "linux":
		for _, tree := range slices.Concat(linuxroot.Compile.Trees(), linuxroot.TestRun.Trees()) {
			environmenttest.Tree(t, tree)
		}
	case "darwin":
		owner = role.MacOS
	default:
		t.Skip("no role builds on this host")
	}
	f := newFixture(t)
	f.write("callee/Callee.swift", "package func calleeAnswer(_ value: Int) -> Int { value &* 3 }\n")
	f.write("client/Client.swift", "import Callee\npublic func clientAnswer(_ value: Int) -> Int { calleeAnswer(value) &+ 1 }\n")
	f.git("add", ".")
	graph, err := NewGraph(Declarations{Modules: []Module{
		{Name: "Callee", Kind: Library, Path: "callee"},
		{Name: "Client", Kind: Library, Path: "client", Imports: Imports("Callee")},
	}})
	if err != nil {
		t.Fatal(err)
	}
	server := httptest.NewServer(http.NotFoundHandler())
	defer server.Close()
	repository, err := remote.NewRepository(strings.TrimPrefix(server.URL, "http://") + "/products")
	if err != nil {
		t.Fatal(err)
	}
	repository.PlainHTTP = true
	resilient := Release
	resilient.DisableTesting = true
	optimized := resilient
	optimized.Name, optimized.PackageOptimization = "optimized", PackageOptimization
	for _, configuration := range []Configuration{resilient, optimized} {
		build := Build{Graph: graph, Configuration: configuration, Role: owner}
		client := build.CompileTask("Client")
		var log bytes.Buffer
		session, err := plan.Run(t.Context(), plan.Options{Workspace: f.root, Log: &log, Repository: repository},
			build.Tasks([]string{"Client"}), []string{client})
		if session != nil {
			defer session.Close()
		}
		if err != nil {
			t.Fatalf("%v\n%s", err, log.String())
		}
		objects, err := session.Fetch(t.Context(), client, "objects")
		if err != nil {
			t.Fatal(err)
		}
		directory := filepath.Join(t.TempDir(), "objects")
		if err := archive.Extract(objects, directory); err != nil {
			t.Fatal(err)
		}
		calls := slices.ContainsFunc(undefinedSymbols(t, directory), func(symbol string) bool {
			return strings.Contains(symbol, "calleeAnswer")
		})
		if inlined := len(configuration.PackageOptimization) != 0; calls == inlined {
			t.Errorf("%s: the client calls the package function: %v", configuration.Name, calls)
		}
	}
}

// undefinedSymbols are the symbols the objects under directory need from
// elsewhere.
func undefinedSymbols(t *testing.T, directory string) []string {
	t.Helper()
	paths, err := filepath.Glob(filepath.Join(directory, "*.o"))
	if err != nil || len(paths) == 0 {
		entries, _ := os.ReadDir(directory)
		t.Fatalf("no objects in %v: %v", entries, err)
	}
	var names []string
	for _, path := range paths {
		if object, err := elf.Open(path); err == nil {
			defer object.Close()
			symbols, err := object.Symbols()
			if err != nil {
				t.Fatal(err)
			}
			for _, symbol := range symbols {
				if symbol.Section == elf.SHN_UNDEF {
					names = append(names, symbol.Name)
				}
			}
			continue
		}
		object, err := macho.Open(path)
		if err != nil {
			t.Fatal(err)
		}
		defer object.Close()
		symbols, err := object.ImportedSymbols()
		if err != nil {
			t.Fatal(err)
		}
		names = append(names, symbols...)
	}
	return names
}
