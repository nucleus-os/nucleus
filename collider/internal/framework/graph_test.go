package framework

import (
	"slices"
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

// The order is the graph's: wherever the modules are declared and however
// their imports are listed, every dependency list comes out the same.
func TestOrderIgnoresWhereModulesAreDeclared(t *testing.T) {
	declared := []Module{
		{Name: "App", Kind: Executable, Imports: Imports("UI", "Shaping", "Trace")},
		{Name: "UI", Imports: Imports("Types", "Paint")},
		{Name: "Paint", Unit: "Engine", Imports: Imports("Trace")},
		{Name: "Shaping", Unit: "Engine", Imports: Imports("Paint", "Types")},
		{Name: "Trace"},
		{Name: "Types"},
		{Name: "Probe", Kind: Executable, Imports: Imports("Types")},
	}
	order := func(modules []Module) string {
		t.Helper()
		g, err := NewGraph(Declarations{Modules: modules})
		if err != nil {
			t.Fatal(err)
		}
		var names []string
		for i, m := range g.Modules {
			names = append(names, m.Name)
			for _, edge := range m.Imports {
				if !slices.Contains(names, edge.Name) {
					t.Errorf("%s comes before %s, which it imports", m.Name, edge.Name)
				}
			}
			if i > 0 && m.Unit != "" && g.Modules[i-1].Unit != m.Unit && slices.ContainsFunc(g.Modules[:i], func(o Module) bool { return o.Unit == m.Unit }) {
				t.Errorf("%s is apart from the rest of %s", m.Name, m.Unit)
			}
		}
		return strings.Join(names, ",") + " | " + strings.Join(g.Closure([]string{"App", "Probe"}, Linux), ",")
	}
	want := order(declared)
	moved := slices.Clone(declared)
	slices.Reverse(moved)
	for i := range moved {
		moved[i].Imports = slices.Clone(moved[i].Imports)
		slices.Reverse(moved[i].Imports)
	}
	if got := order(moved); got != want {
		t.Errorf("declared elsewhere, the order is\n%s, not\n%s", got, want)
	}
	// An unrelated module changes no list it is not part of.
	g, err := NewGraph(Declarations{Modules: append(slices.Clone(declared), Module{Name: "Aside", Imports: Imports("Trace")})})
	if err != nil {
		t.Fatal(err)
	}
	if got := strings.Join(g.Closure([]string{"App", "Probe"}, Linux), ","); !strings.HasSuffix(want, " | "+got) {
		t.Errorf("an unrelated module reordered the closure to %s", got)
	}
}

// A unit links once, so two units whose members import each other have no
// order to link in.
func TestUnitsMayNotImportEachOther(t *testing.T) {
	_, err := NewGraph(Declarations{Modules: []Module{
		{Name: "Paint", Unit: "Engine", Imports: Imports("Trace")},
		{Name: "Trace", Imports: Imports("Shaping")},
		{Name: "Shaping", Unit: "Engine"},
	}})
	if err == nil || !strings.Contains(err.Error(), "link unit cycle: Engine -> Trace -> Engine") {
		t.Fatalf("unit cycle: %v", err)
	}
}

func TestDeclarationsMustNameWhatIsDeclared(t *testing.T) {
	for name, declared := range map[string]Declarations{
		"is declared twice":                   {Modules: []Module{{Name: "A"}, {Name: "A"}}},
		"which only a public framework needs": {Modules: []Module{{Name: "A", HiddenStorage: true}}},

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
