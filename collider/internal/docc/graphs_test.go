package docc

import (
	"encoding/json"
	"testing"
)

func TestReexportedProductLinksToItsDefiningModule(t *testing.T) {
	owners := map[string]string{}
	core := []byte(`{"symbols":[{"identifier":{"precise":"style"}}],"relationships":[]}`)
	if _, err := productGraph(core, "Core", owners); err != nil {
		t.Fatal(err)
	}
	data, err := productGraph([]byte(`{
		"symbols":[{"identifier":{"precise":"style"}},{"identifier":{"precise":"tree"}}],
		"relationships":[{"source":"style","target":"value"},{"source":"tree","target":"style"}]
	}`), "Tree", owners)
	if err != nil {
		t.Fatal(err)
	}
	var graph struct {
		Symbols       []struct{ Identifier struct{ Precise string } }
		Relationships []struct{ Source, Target string }
	}
	if err := json.Unmarshal(data, &graph); err != nil {
		t.Fatal(err)
	}
	if len(graph.Symbols) != 1 || graph.Symbols[0].Identifier.Precise != "tree" ||
		len(graph.Relationships) != 1 || graph.Relationships[0].Source != "tree" || graph.Relationships[0].Target != "style" {
		t.Fatalf("the product must retain its own declaration and link to the original: %s", data)
	}
}
