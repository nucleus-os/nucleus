package webframework_test

import (
	"slices"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/modules"
	"github.com/nucleus-os/nucleus/collider/internal/webframework"
)

func TestBrowserModules(t *testing.T) {
	m := webframework.Resolve(modules.Declared())
	built := map[string]bool{"SecureMemoryC": true, "ObjectLivenessC": true}
	for _, name := range slices.Concat(m.Frame, m.UI, []string{"NucleusUI"}, m.App,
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
