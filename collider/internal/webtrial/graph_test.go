package webtrial

import (
	"slices"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/modules"
	"github.com/nucleus-os/nucleus/collider/internal/webframework"
)

func resolveModules() webframework.Modules { return webframework.Resolve(modules.Declared()) }

func TestTrialModules(t *testing.T) {
	m := resolveModules()
	built := map[string]bool{"NucleusSecureMemoryC": true}
	for _, name := range slices.Concat(m.Frame, m.UI, []string{"NucleusUI"}, m.App,
		[]string{"JavaScriptKit", "JavaScriptEventLoop", "NucleusWebHost"}) {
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
