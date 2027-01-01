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

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/environmenttest"
	. "github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"oras.land/oras-go/v2/registry/remote"
)

// The driver drops an optimization flag it does not know without a
// diagnostic, so the host's compiler must show the effect. A client calls a
// public framework's package function unless package optimization inlines
// it, and an implementation module's accessor unless that module compiles
// without library evolution.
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
	f.write("model/Model.swift", "package final class Row {\n    package final var extent = 3\n    package init() {}\n}\n")
	f.write("face/Face.swift", "internal import Model\npackage func faceAnswer(_ value: Int) -> Int { value &* 5 }\n"+
		"public func faceClient() -> Int { Row().extent }\n")
	f.write("host/Host.swift", "import Face\nimport Model\n"+
		"package func hostAnswer(_ row: Row) -> Int { faceAnswer(row.extent) }\n")
	f.git("add", ".")
	graph, err := NewGraph(Declarations{Modules: []Module{
		{Name: "Model", Kind: Library, Path: "model"},
		{Name: "Face", Kind: Library, Public: true, Path: "face", Imports: Imports("Model")},
		{Name: "Host", Kind: Library, Path: "host", Imports: Imports("Face", "Model")},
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
		var log bytes.Buffer
		session, err := plan.Run(t.Context(), plan.Options{Workspace: f.root, Log: &log, Repository: repository},
			build.Tasks([]string{"Host"}), []string{build.CompileTask("Host"), build.CompileTask("Face")})
		if session != nil {
			defer session.Close()
		}
		if err != nil {
			t.Fatalf("%v\n%s", err, log.String())
		}
		for client, callees := range map[string][]string{"Face": {"extent"}, "Host": {"faceAnswer", "extent"}} {
			objects, err := session.Fetch(t.Context(), build.CompileTask(client), "objects")
			if err != nil {
				t.Fatal(err)
			}
			directory := filepath.Join(t.TempDir(), "objects")
			if err := archive.Extract(objects, directory); err != nil {
				t.Fatal(err)
			}
			undefined := undefinedSymbols(t, directory)
			for _, callee := range callees {
				calls := slices.ContainsFunc(undefined, func(symbol string) bool { return strings.Contains(symbol, callee) })
				if inlined := len(configuration.PackageOptimization) != 0; calls == inlined {
					t.Errorf("%s: %s calls %s: %v", configuration.Name, client, callee, calls)
				}
			}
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
