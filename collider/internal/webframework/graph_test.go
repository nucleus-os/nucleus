package webframework_test

import (
	"slices"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/modules"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webframework"
)

// Modules compile together, so each has to wait for all that it reads.
func TestAModuleWaitsForEverythingItReads(t *testing.T) {
	m := webframework.Resolve(modules.Declared())
	names := slices.Concat(m.Frame, m.UI, []string{"BitmeadowUI"}, m.App, m.GPU)
	for _, name := range names {
		before := m.Before(name, names)
		if slices.Contains(before, name) {
			t.Errorf("%s waits for itself", name)
		}
		for _, imported := range m.Graph.Module(name).Imports {
			if slices.Contains(names, imported.Name) && !slices.Contains(before, imported.Name) {
				t.Errorf("%s does not wait for its import %s", name, imported.Name)
			}
		}
	}
	if !slices.Contains(m.Before("BitmeadowUI", names), "BitmeadowGeometry") {
		t.Error("BitmeadowUI does not wait for BitmeadowGeometry")
	}
}

func TestBrowserModules(t *testing.T) {
	m := webframework.Resolve(modules.Declared())
	built := map[string]bool{"SecureMemoryC": true, "ObjectLivenessC": true, "TracyBridge": true}
	for _, name := range slices.Concat(m.Frame, m.UI, []string{"BitmeadowUI"}, m.App,
		[]string{"JavaScriptKit", "JavaScriptEventLoop", "WebHost"}) {
		if built[name] {
			t.Fatal("duplicate compilation", name)
		}
		for _, dep := range m.Graph.Closure([]string{name}, "") {
			if dep != name && !built[dep] {
				t.Fatal(name, "before", dep)
			}
		}
		built[name] = true
	}
}
