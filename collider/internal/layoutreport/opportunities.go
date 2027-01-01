package layoutreport

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/csv"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Opportunities joins independent runs by operation. Only a second export
// from the same measurement inputs can establish a repeated win.
func Opportunities(host string, catalog []task.Task) task.Task {
	run := os.Getenv("BITMEADOW_LAYOUT_RUN")
	repeat := os.Getenv("BITMEADOW_LAYOUT_REPEAT")
	var prior []byte
	var readErr error
	if repeat != "" {
		prior, readErr = os.ReadFile(repeat)
	}
	inputs := map[string][]string{
		"layout.retained":        {"scorecard", "comparisons"},
		"layout.views":           {"scorecard", "comparisons"},
		"layout.solve":           {"scorecard", "comparisons"},
		"benchmark.layout":       {"summary", "samples"},
		"benchmark.layout-solve": {"summary", "samples"},
		"benchmark.layout-views": {"adapter"},
		"layout.diagnose":        {"work"},
	}
	var needs []string
	var lanes []task.Task
	for _, t := range catalog {
		if t.Role != host {
			continue
		}
		if _, ok := inputs[strings.TrimSuffix(t.Name, "."+host)]; !ok {
			continue
		}
		needs = append(needs, t.Name)
		if t.Measures {
			lanes = append(lanes, t)
			needs = append(needs, t.Needs...)
		}
	}
	slices.Sort(needs)
	// Include measurement recipes and binary inputs in the compatibility
	// check, independently of the observations and their run labels.
	signature := func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
		src, err := identity.GitSources(ctx, env.Workspace, []string{targets})
		if err != nil {
			return identity.Inputs{}, err
		}
		i := identity.Inputs{Role: host, Sources: src, Consumed: map[string]string{}}
		for _, lane := range lanes {
			data, err := lane.Inputs(ctx, env)
			if err != nil {
				return i, err
			}
			for k, v := range data.Consumed {
				i.Consumed[lane.Name+"."+k] = v
			}
			i.Sources = append(i.Sources, data.Sources...)
			i.Arguments = append(i.Arguments, lane.Name, lane.Configuration)
		}
		recipes, err := identity.RecipeSources(ctx, env.Workspace, identity.Module+"/internal/layoutbench", identity.System{})
		i.Sources = append(i.Sources, recipes...)
		return i, err
	}
	return task.Task{Name: "layout.opportunities." + host, Role: host, Recipe: identity.Module + "/internal/layoutreport",
		Needs: slices.Compact(needs), Outputs: []string{"summary", "detail"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			if readErr != nil {
				return identity.Inputs{}, readErr
			}
			if run == "" || repeat != "" && len(prior) == 0 {
				return identity.Inputs{}, fmt.Errorf("require BITMEADOW_LAYOUT_RUN and a nonempty repeat if selected")
			}
			i, err := signature(ctx, env)
			if err != nil {
				return i, err
			}
			i.Arguments = append(i.Arguments, run, fmt.Sprintf("%x", sha256.Sum256(prior)))
			for name, slots := range inputs {
				for _, slot := range slots {
					producer := name + "." + host
					sum, err := env.Digest(producer, slot)
					if err != nil {
						return i, err
					}
					i.Consumed[producer+"."+slot] = sum
				}
			}
			return i, nil
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			i, err := signature(ctx, env)
			if err != nil {
				return nil, err
			}
			signature, _, err := i.Key()
			if err != nil {
				return nil, err
			}
			files := map[string]string{}
			for name, slots := range inputs {
				for _, slot := range slots {
					path, err := env.Fetch(ctx, name+"."+host, slot)
					if err != nil {
						return nil, err
					}
					files[name+"."+slot] = path
				}
			}
			summary, detail, err := analyze(host, run, signature, prior, files)
			if err != nil {
				return nil, err
			}
			paths := map[string]string{}
			for key, rows := range map[string][][]string{"summary": summary, "detail": detail} {
				var b bytes.Buffer
				if err := csv.NewWriter(&b).WriteAll(rows); err != nil {
					return nil, err
				}
				paths[key] = filepath.Join(dir, key+".csv")
				if err := os.WriteFile(paths[key], b.Bytes(), 0644); err != nil {
					return nil, err
				}
			}
			return paths, nil
		}}
}
