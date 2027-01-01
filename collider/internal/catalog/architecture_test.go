package catalog

import (
	"cmp"
	"encoding/json"
	"flag"
	"os"
	"path/filepath"
	"slices"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/explain"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/modules"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/trace"
)

var architectureReport = flag.String("architecture-report", "", "write the catalog and modeled build inputs to a new JSON file")

type buildEvidence struct {
	explain.Record
	Recipe, Group, Configuration, Target, Hardware string
	Needs                                          []string
}

// TestArchitectureBaseline checks the path report against Collider's actual
// closure. Only qualification runs need the full canonical inputs. Their
// producer slots hold modeled digests, never products fit for publication.
func TestArchitectureBaseline(t *testing.T) {
	graph := Graph()
	paths := map[framework.Platform]map[string]map[string][]string{}
	for _, platform := range []framework.Platform{framework.Linux, framework.MacOS, framework.Android} {
		roots := modules.Roots(graph, platform)
		paths[platform] = map[string]map[string][]string{}
		for _, root := range roots {
			if !graph.Declared(root) {
				t.Fatalf("undeclared root %s", root)
			}
			paths[platform][root] = modules.Paths(graph, platform, root)
			closure := graph.Closure([]string{root}, platform)
			if len(paths[platform][root]) != len(closure) {
				t.Fatalf("%s %s: path count differs from closure", platform, root)
			}
			for _, name := range closure {
				if paths[platform][root][name] == nil {
					t.Errorf("%s %s: no path to %s", platform, root, name)
				}
			}
		}
	}
	if *architectureReport == "" {
		return
	}

	workspace, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	builds := map[string][]buildEvidence{}
	for _, config := range []framework.Configuration{framework.Release, framework.Debug} {
		tasks := From(graph, config)
		keys, err := plan.Keys(t.Context(), workspace, tasks, plan.EveryOutputFollowsItsKey)
		if err != nil {
			t.Fatal(err)
		}
		for _, task := range tasks {
			record := keys[task.Name]
			// Recipes can visit a map of input slots in any order.
			slices.SortFunc(record.Reads, func(a, b trace.Read) int {
				return cmp.Or(cmp.Compare(a.Producer, b.Producer), cmp.Compare(a.Slot, b.Slot))
			})
			builds[config.Name] = append(builds[config.Name], buildEvidence{
				Record: record, Recipe: task.Recipe, Group: task.Group,
				Configuration: task.Configuration, Target: task.Target, Hardware: task.Hardware, Needs: task.Needs,
			})
		}
	}
	out, err := os.OpenFile(*architectureReport, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		t.Fatal(err)
	}
	err = json.NewEncoder(out).Encode(map[string]any{
		"declarations": graph.Declarations, "paths": paths, "generators": Generators, "builds": builds,
	})
	if closeErr := out.Close(); closeErr != nil {
		t.Fatal(closeErr)
	}
	if err != nil {
		t.Fatal(err)
	}
}
