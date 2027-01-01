package framework

import (
	"context"
	"slices"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/compile"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// loadCommand names the command that loads a public interface.
const loadCommand = "load"

// exposure states the check of one public framework's interface: the public
// frameworks it can import, and the modules on its search paths that are not
// public. It is policy over evidence the compile already produced. A module
// that stops being public changes this and nothing the compile reads, so the
// check runs again over the cached interface and rejects the import without a
// recompile.
func (build Build) exposure(module Module) compile.Exposure {
	exposure := compile.Exposure{Module: module.Name, To: "public"}
	loaded := []string{module.Name}
	for _, name := range build.CompileDependencies(module) {
		if build.Graph.Module(name).Public {
			loaded = append(loaded, name)
		} else {
			exposure.Implementation = append(exposure.Implementation, name)
		}
	}
	slices.Sort(loaded)
	slices.Sort(exposure.Implementation)
	for _, name := range loaded {
		exposure.Interfaces = append(exposure.Interfaces, compile.Import{Module: name, Producer: build.CompileTask(name), Slot: "interface"})
	}
	return exposure
}

// planPublic states the check for any host of the role. It loads the module as
// a client without any binary, private or package module, so the compiler
// resolves constraints and serialized bodies as well as the printed imports.
func (build Build) planPublic(baseline role.Baseline, module Module) compile.Plan {
	v, exposure := build.variant(), build.exposure(module)
	chain := v.planned(baseline)
	plan := compile.Plan{
		Task: v.publicTask(module.Name), Exposure: &exposure,
		Files:   []compile.File{{Path: "Consumer.swift", Contents: "import " + module.Name + "\n"}},
		Sources: compile.Source{Directory: compile.Task, Files: []string{"Consumer.swift"}},
	}
	v.root(&plan, chain)
	// The interfaces build into a cache of the check's own, so each one is
	// built again from what the check staged.
	args := append(slices.Clone(chain.swiftTarget), "-typecheck", "-swift-version", "6",
		"-I", compile.Task+"/"+exposure.To, "-module-cache-path", compile.Task+"/cache")
	plan.Commands = []compile.Command{{Name: loadCommand, Path: chain.swiftc, Args: append(append(args, cxxInterop...), compile.Sources)}}
	return plan
}

// public checks that a public framework's interface imports no
// implementation module, and records what it does import.
func (build Build) public(module Module) task.Task {
	// The check reads interfaces alone, so it starts while the objects of
	// the modules that have them still compile.
	var needs []string
	reads := map[string][]string{}
	for _, imported := range build.exposure(module).Interfaces {
		needs = append(needs, imported.Producer)
		reads[imported.Producer] = []string{imported.Slot}
	}
	return build.built(build.planned(task.Task{
		Name: build.variant().publicTask(module.Name), Role: build.Role, Group: build.Configuration.Group, Configuration: build.Configuration.Name,
		Needs: needs, Reads: reads, Outputs: []string{"record"},
	}, func(_ context.Context, env *task.Env) (identity.Inputs, error) {
		consumed := map[string]string{}
		if err := Consume(env, consumed, "interface", needs...); err != nil {
			return identity.Inputs{}, err
		}
		arguments, err := described(build.planPublic(env.Baseline, module))
		return identity.Inputs{Arguments: arguments, Consumed: consumed}, err
	}))
}
