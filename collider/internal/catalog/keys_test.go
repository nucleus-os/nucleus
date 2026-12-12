package catalog

import (
	"context"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/explain"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/modules"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/role"
)

// keys derives every key of the catalog of declared in this checkout.
func keys(t *testing.T, declared framework.Declarations) explain.Set {
	t.Helper()
	workspace, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	graph, err := framework.NewGraph(declared)
	if err != nil {
		t.Fatal(err)
	}
	derived, err := plan.Keys(context.Background(), workspace, From(graph, framework.Release), plan.EveryOutputFollowsItsKey)
	if err != nil {
		t.Fatal(err)
	}
	return derived
}

func changed(before, after explain.Set) []string {
	var names []string
	for name, record := range before {
		if after[name].Key != record.Key {
			names = append(names, name)
		}
	}
	slices.Sort(names)
	return names
}

// importing returns the declarations with one more import on the module
// at index.
func importing(declared framework.Declarations, index int, imported framework.Import) framework.Declarations {
	declared.Modules = slices.Clone(declared.Modules)
	declared.Modules[index].Imports = append(slices.Clone(declared.Modules[index].Imports), imported)
	return declared
}

// The whole catalog resolves from the declarations alone, whatever the
// store holds: every task's key derives, each from producers declared
// before it and named among its needs, and no key holds the declarations'
// or the planner's sources.
func TestEveryKeyDerivesFromTheDeclarations(t *testing.T) {
	derived := keys(t, modules.Declared())
	for name, record := range derived {
		for _, outside := range []string{"collider/internal/modules/", "collider/internal/catalog/", "collider/internal/plan/", "collider/cmd/"} {
			if strings.Contains(string(record.Inputs), outside) {
				t.Errorf("%s's key reads %s", name, outside)
			}
		}
	}
	if names := changed(derived, keys(t, modules.Declared())); len(names) > 0 {
		t.Errorf("a second resolution changed %v", names)
	}
}

// A declaration reaches the tasks that read it. An import of the Wayland
// wire module on Linux alone, by a module every platform builds, changes
// Linux keys above that module and leaves macOS, Android, and unrelated
// Linux frameworks as they were; an import on every platform changes the
// module everywhere, and with it the package Android builds.
func TestADeclarationReachesOnlyWhatReadsIt(t *testing.T) {
	declared := modules.Declared()
	graph, err := framework.NewGraph(declared)
	if err != nil {
		t.Fatal(err)
	}
	// A Swift module of the Android library that every platform builds, and
	// a Wayland module declared below it that it does not reach.
	android := graph.Closure([]string{"NucleusAndroidDeployment"}, framework.Android)
	linux, macOS := graph.Present(framework.Linux), graph.Present(framework.MacOS)
	subject, wayland := -1, ""
	for index := len(declared.Modules) - 1; index >= 0 && subject < 0; index-- {
		module := declared.Modules[index]
		if module.Kind != framework.Library || module.Package != "" || !linux[module.Name] || !macOS[module.Name] || !slices.Contains(android, module.Name) {
			continue
		}
		reached := graph.Closure([]string{module.Name}, framework.Linux)
		for _, below := range declared.Modules[:index] {
			if strings.HasPrefix(below.Name, "Wayland") && linux[below.Name] && !slices.Contains(reached, below.Name) {
				subject, wayland = index, below.Name
				break
			}
		}
	}
	if subject < 0 {
		t.Fatal("no module of the Android library that every platform builds sits above a Wayland module")
	}
	name := declared.Modules[subject].Name
	before := keys(t, declared)
	compiled := func(module, owner string) string { return "framework." + module + ".release." + owner }

	isolated := changed(before, keys(t, importing(declared, subject, framework.Only(wayland, framework.Linux))))
	if !slices.Contains(isolated, compiled(name, role.Linux)) {
		t.Errorf("a Linux import by %s left its Linux compile's key unchanged; changed: %v", name, isolated)
	}
	for _, task := range isolated {
		if strings.HasSuffix(task, role.MacOS) || strings.HasPrefix(task, "android.") || task == "sdk.slice.macos" {
			t.Errorf("a Linux import by %s changed %s", name, task)
		}
	}
	for _, unrelated := range []string{compiled(wayland, role.Linux), compiled("WaylandWire", role.Linux), compiled("NucleusTypes", role.Linux), "framework.WaylandWire.library.release." + role.Linux} {
		if _, ok := before[unrelated]; !ok {
			t.Fatalf("the catalog has no %s", unrelated)
		}
		if slices.Contains(isolated, unrelated) {
			t.Errorf("a Linux import by %s changed %s, which does not read it", name, unrelated)
		}
	}

	// A module below the subject on every platform that it does not yet
	// import by name.
	portable := slices.IndexFunc(declared.Modules[:subject], func(module framework.Module) bool {
		return module.Kind == framework.Library && len(module.Platforms) == 0 && module.Package == "" &&
			!slices.ContainsFunc(declared.Modules[subject].Imports, func(imported framework.Import) bool { return imported.Name == module.Name })
	})
	if portable < 0 {
		t.Fatalf("%s imports every module below it", name)
	}
	everywhere := changed(before, keys(t, importing(declared, subject, framework.Import{Name: declared.Modules[portable].Name})))
	for _, reached := range []string{compiled(name, role.Linux), compiled(name, role.MacOS), "android.host"} {
		if !slices.Contains(everywhere, reached) {
			t.Errorf("an import by %s on every platform left %s unchanged", name, reached)
		}
	}
	for _, unrelated := range []string{compiled("WaylandWire", role.Linux), compiled("NucleusTypes", role.MacOS)} {
		if slices.Contains(everywhere, unrelated) {
			t.Errorf("an import by %s changed %s, which does not read it", name, unrelated)
		}
	}
}
