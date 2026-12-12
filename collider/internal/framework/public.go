package framework

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// exposure is the canonical description of the check of one public
// framework's interface: the framework, and the modules it can import that
// are not public. It is policy over evidence the compile already produced.
// A module that stops being public changes this description and nothing
// the compile reads, so the check runs again over the cached interface and
// rejects the import without a recompile.
type exposure struct {
	variant
	Module string `json:"module"`
	// Implementation are the modules on its search paths that are not
	// public, in name order: a set.
	Implementation []string `json:"implementation,omitempty"`
}

func (build Build) exposure(module Module) exposure {
	e := exposure{variant: build.variant(), Module: module.Name}
	for _, name := range build.dependencies(module) {
		if !build.Graph.Module(name).Public {
			e.Implementation = append(e.Implementation, name)
		}
	}
	slices.Sort(e.Implementation)
	return e
}

// public checks that a public framework's interface imports no
// implementation module, and records what it does import.
func (build Build) public(module Module) task.Task {
	e := build.exposure(module)
	compiled := e.compileTask(e.Module)
	return task.Task{
		Name: e.publicTask(e.Module), Role: build.Role, Group: build.Configuration.Group, Configuration: build.Configuration.Name,
		Needs: []string{compiled}, Recipe: recipe, Outputs: []string{"record"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			consumed := map[string]string{}
			if err := consume(env, consumed, "interface", compiled); err != nil {
				return identity.Inputs{}, err
			}
			arguments, err := described(e)
			return identity.Inputs{Arguments: arguments, Consumed: consumed}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			path, err := env.Fetch(ctx, compiled, "interface")
			if err != nil {
				return nil, err
			}
			interfaces := filepath.Join(directory, "interface")
			if err := archive.Extract(path, interfaces); err != nil {
				return nil, err
			}
			imported, err := e.check(filepath.Join(interfaces, e.Module+".swiftinterface"))
			if err != nil {
				return nil, err
			}
			record, err := json.Marshal(struct {
				Imports []string `json:"imports"`
			}{imported})
			if err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "record.json")
			return map[string]string{"record": output}, os.WriteFile(output, record, 0644)
		},
	}
}

// check fails a public framework whose public interface imports an
// implementation module, naming both: that module would become part of
// Nucleus's ABI by accident. It returns the modules the interface imports.
func (e exposure) check(path string) ([]string, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var imported, leaked []string
	for line := range strings.Lines(string(data)) {
		fields := strings.Fields(line)
		index := slices.Index(fields, "import")
		if index < 0 || index+1 >= len(fields) || strings.HasPrefix(fields[0], "//") {
			continue
		}
		name, _, _ := strings.Cut(fields[index+1], ".")
		if !slices.Contains(imported, name) {
			imported = append(imported, name)
		}
		if slices.Contains(e.Implementation, name) && !slices.Contains(leaked, name) {
			leaked = append(leaked, name)
		}
	}
	if len(leaked) > 0 {
		return nil, fmt.Errorf("public framework %s's interface imports implementation modules %s; import them with internal import, or make what exposes them non-public",
			e.Module, strings.Join(leaked, ", "))
	}
	slices.Sort(imported)
	return imported, nil
}
