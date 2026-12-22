package surface

import (
	"io"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

func TestDocumentationFollowsPublicDependenciesThroughFacades(t *testing.T) {
	directory := t.TempDir()
	modules := []string{"App", "Base", "Geometry", "Hidden", "UI"}
	for module, source := range map[string]string{
		"App":      "@_exported import Base\n@_exported public import UI\nimport Hidden\n@_exported import Swift\n",
		"Base":     "@_exported import Geometry\n",
		"Geometry": "import Swift\npublic struct Rect {}\n",
		"Hidden":   "",
		"UI":       "import Base\npublic import Geometry\nimport Geometry\nimport Hidden\n",
	} {
		if err := os.WriteFile(filepath.Join(directory, module+".swiftinterface"), []byte(source), 0644); err != nil {
			t.Fatal(err)
		}
	}
	got, err := documented(directory, []string{"App", "Base"}, modules)
	if err != nil {
		t.Fatal(err)
	}
	if want := map[string][]string{"Geometry": {}, "UI": {"Geometry"}}; !reflect.DeepEqual(got, want) {
		t.Errorf("documented %v, want %v", got, want)
	}
	if _, err := documented(directory, []string{"Geometry"}, modules); err == nil {
		t.Error("products that re-export nothing passed as documented")
	}
}

// The extractor writes one interface's graph in different orders. Both settle
// to the same bytes, with nothing lost and declarations unescaped.
func TestSymbolGraphsSettleInOneOrder(t *testing.T) {
	settled := func(symbols, relationships string) string {
		t.Helper()
		directory := t.TempDir()
		path := filepath.Join(directory, "Shapes", "Shapes@Swift.symbols.json")
		if err := os.Mkdir(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(`{"module":{"name":"Shapes"},"symbols":[`+symbols+`],"relationships":[`+relationships+`]}`), 0644); err != nil {
			t.Fatal(err)
		}
		if err := settle(directory); err != nil {
			t.Fatal(err)
		}
		data, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		return string(data)
	}
	first := settled(`{"id":"b"},{"id":"a<T>"}`, `{"source":"b","target":"a"},{"source":"a","target":"c"}`)
	second := settled(`{"id":"a<T>"},{"id":"b"}`, `{"source":"a","target":"c"},{"source":"b","target":"a"}`)
	want := `{"module":{"name":"Shapes"},"relationships":[{"source":"a","target":"c"},{"source":"b","target":"a"}],"symbols":[{"id":"a<T>"},{"id":"b"}]}` + "\n"
	if first != want || second != want {
		t.Fatalf("the graphs settle to\n%s%swant\n%s", first, second, want)
	}
	if _, err := ordered([]byte(`{"module":{}}`)); err == nil {
		t.Fatal("a graph without symbols was settled")
	}
}

func TestCoverageCountsDeclarationsPeopleWrite(t *testing.T) {
	symbols := t.TempDir()
	graph := `{"symbols": [
		{"accessLevel": "public", "identifier": {"precise": "a"}, "docComment": {"lines": []}},
		{"accessLevel": "open", "identifier": {"precise": "b"}},
		{"accessLevel": "public", "identifier": {"precise": "c::SYNTHESIZED::d"}},
		{"accessLevel": "internal", "identifier": {"precise": "e"}}
	]}`
	if err := os.Mkdir(filepath.Join(symbols, "UI"), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(symbols, "UI", "UI.symbols.json"), []byte(graph), 0644); err != nil {
		t.Fatal(err)
	}
	var log strings.Builder
	if err := report(symbols, []string{"UI"}, &log); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(log.String(), "UI  1/2 documented public symbols, 50%") {
		t.Errorf("reported %q", log.String())
	}
	if err := report(symbols, []string{"Missing"}, io.Discard); err == nil {
		t.Error("a module without a graph passed")
	}
}
