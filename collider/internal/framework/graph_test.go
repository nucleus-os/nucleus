package framework

import (
	"strings"
	"testing"
)

func TestOrderAndCycle(t *testing.T) {
	d := Declarations{Modules: []Module{
		{Name: "App", Imports: Imports("UI")},
		{Name: "UI", Imports: Imports("Types")},
		{Name: "Types"},
	}}
	g, err := NewGraph(d)
	if err != nil {
		t.Fatal(err)
	}
	if got := strings.Join(g.Closure([]string{"App"}, Linux), ","); got != "Types,UI,App" {
		t.Fatalf("closure %s", got)
	}
	d.Modules[2].Imports = Imports("UI")
	if _, err := NewGraph(d); err == nil || !strings.Contains(err.Error(), "UI -> Types -> UI") {
		t.Fatalf("cycle: %v", err)
	}
}

func TestDeclarationsMustNameWhatIsDeclared(t *testing.T) {
	for name, declared := range map[string]Declarations{
		"is declared twice": {Modules: []Module{{Name: "A"}, {Name: "A"}}},

		"which is not declared":       {Modules: []Module{{Name: "A", Imports: Imports("B")}}},
		"product B is not a declared": {Modules: []Module{{Name: "A"}}, Products: []Import{{Name: "B"}}},
		"package p, which is not":     {Modules: []Module{{Name: "A", Package: "p"}}},
		"package p is declared twice": {Packages: []Package{{Name: "p"}, {Name: "p"}}},
	} {
		if _, err := NewGraph(declared); err == nil || !strings.Contains(err.Error(), name) {
			t.Errorf("%s: %v", name, err)
		}
	}
}
