package framework

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/swiftbuild"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// group places every framework task in its role's test job: they share no
// build tree, so no configuration needs a job of its own.
const group = "tests"

// Tasks declares graph's compile, link, and test tasks in every
// configuration on every role, producers first.
func Tasks(graph Graph) ([]task.Task, error) {
	if err := graph.Check(); err != nil {
		return nil, err
	}
	var tasks []task.Task
	for _, owner := range Roles {
		for _, configuration := range Configurations {
			for _, framework := range graph.Frameworks {
				imports, _ := graph.closure(framework.Imports)
				tasks = append(tasks,
					compile(framework, imports, configuration, owner),
					link(framework, imports, configuration, owner))
			}
			for _, tests := range graph.Tests {
				imports, _ := graph.closure(tests.Imports)
				tasks = append(tasks, test(tests, imports, configuration, owner))
			}
		}
	}
	return tasks, nil
}

func tools(owner string) []string {
	if owner == role.MacOS {
		return []string{"xcode"}
	}
	// The linker's C runtime, and libubsan, which the C++ library's GCC
	// runtime package carries.
	return []string{"swift", "libc6-dev", "libstdc++-15-dev"}
}

// arguments are what a configuration adds to a key beyond sources and
// consumed products.
func arguments(configuration Configuration) []string {
	return append([]string{"configuration=" + configuration.Name, "sanitizer=" + configuration.Sanitizer}, configuration.Flags...)
}

// compile builds framework's module against its imports' interfaces into
// two outputs: "interface", the textual interfaces its clients compile
// against and key on, and "objects", its implementation.
func compile(framework Framework, imports []string, configuration Configuration, owner string) task.Task {
	name := compileTask(framework.Name, configuration, owner)
	var needs []string
	for _, imported := range imports {
		needs = append(needs, compileTask(imported, configuration, owner))
	}
	return task.Task{
		Name: name, Role: owner, Group: group, Needs: needs, Recipe: recipe,
		Outputs: []string{"interface", "objects"}, Tools: tools(owner),
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{framework.Sources})
			if err != nil {
				return identity.Inputs{}, err
			}
			consumed, err := digests(env, needs, "interface")
			return identity.Inputs{Arguments: arguments(configuration), Sources: sources, Consumed: consumed}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			chain, err := newToolchain(ctx, owner, env.Workspace)
			if err != nil {
				return nil, err
			}
			search, err := interfaces(ctx, env, needs, directory)
			if err != nil {
				return nil, err
			}
			files, err := swiftFiles(filepath.Join(env.Workspace, framework.Sources))
			if err != nil {
				return nil, err
			}
			interfaceDir := filepath.Join(directory, "interface")
			objects := filepath.Join(directory, "objects")
			for _, path := range []string{interfaceDir, objects} {
				if err := os.Mkdir(path, 0755); err != nil {
					return nil, err
				}
			}
			module := filepath.Join(interfaceDir, framework.Name)
			args := append([]string{
				"-c", "-wmo", "-parse-as-library", "-enable-library-evolution",
				"-module-name", framework.Name,
				"-emit-module-path", filepath.Join(directory, framework.Name+".swiftmodule"),
				"-emit-module-interface-path", module + ".swiftinterface",
				"-emit-private-module-interface-path", module + ".private.swiftinterface",
				"-emit-package-module-interface-path", module + ".package.swiftinterface",
				"-module-cache-path", filepath.Join(directory, "module-cache"),
				"-o", filepath.Join(objects, framework.Name+".o"),
			}, chain.target...)
			args = append(args, languageFlags(configuration, env.Workspace)...)
			args = append(args, search...)
			args = append(args, files...)
			if err := env.Execute(ctx, []task.Action{{
				Name:    name + ".compile",
				Command: process.Command{Path: chain.swiftc, Args: args, Dir: env.Workspace, Env: chain.variables, Isolated: chain.isolated},
			}}); err != nil {
				return nil, err
			}
			outputs := map[string]string{
				"interface": filepath.Join(directory, "interface.tar"),
				"objects":   filepath.Join(directory, "objects.tar"),
			}
			if err := archive.Write(interfaceDir, outputs["interface"]); err != nil {
				return nil, err
			}
			return outputs, archive.Write(objects, outputs["objects"])
		},
	}
}

// link links framework's objects into its shared library against its
// imports' libraries, as a "tree" holding lib/.
func link(framework Framework, imports []string, configuration Configuration, owner string) task.Task {
	name := linkTask(framework.Name, configuration, owner)
	own := compileTask(framework.Name, configuration, owner)
	var libraries []string
	for _, imported := range imports {
		libraries = append(libraries, linkTask(imported, configuration, owner))
	}
	return task.Task{
		Name: name, Role: owner, Group: group, Needs: append([]string{own}, libraries...), Recipe: recipe,
		Outputs: []string{"tree"}, Tools: tools(owner),
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			consumed, err := digests(env, libraries, "tree")
			if err != nil {
				return identity.Inputs{}, err
			}
			consumed[own+".objects"], err = env.Digest(own, "objects")
			return identity.Inputs{Arguments: arguments(configuration), Consumed: consumed}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			chain, err := newToolchain(ctx, owner, env.Workspace)
			if err != nil {
				return nil, err
			}
			objectsArchive, err := env.Fetch(ctx, own, "objects")
			if err != nil {
				return nil, err
			}
			objects := filepath.Join(directory, "objects")
			if err := archive.Extract(objectsArchive, objects); err != nil {
				return nil, err
			}
			linked, err := linkFlags(ctx, env, imports, libraries)
			if err != nil {
				return nil, err
			}
			tree := filepath.Join(directory, "tree")
			if err := os.MkdirAll(filepath.Join(tree, "lib"), 0755); err != nil {
				return nil, err
			}
			file := libraryName(framework.Name, owner)
			args := append([]string{"-emit-library", "-module-name", framework.Name, "-o", filepath.Join(tree, "lib", file)}, chain.target...)
			if owner == role.MacOS {
				args = append(args, "-Xlinker", "-install_name", "-Xlinker", "@rpath/"+file)
			} else {
				args = append(args, "-Xlinker", "-soname="+file)
			}
			args = append(args, sanitizerLinkFlags(configuration, owner)...)
			args = append(args, linked...)
			args = append(args, filepath.Join(objects, framework.Name+".o"))
			if err := env.Execute(ctx, []task.Action{{
				Name:    name + ".link",
				Command: process.Command{Path: chain.swiftc, Args: args, Dir: env.Workspace, Env: chain.variables, Isolated: chain.isolated},
			}}); err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "tree.tar")
			return map[string]string{"tree": output}, archive.Write(tree, output)
		},
	}
}

// Record is what a passing test task leaves: the tests it ran and the
// selection it ran them under.
type Record struct {
	Tests     string             `json:"tests"`
	Selection task.TestSelection `json:"selection"`
}

// test compiles a test module against its imports' interfaces, links a
// Swift Testing runner against their libraries, and runs it.
func test(tests Tests, imports []string, configuration Configuration, owner string) task.Task {
	name := testTask(tests.Name, configuration, owner)
	var modules, libraries []string
	for _, imported := range imports {
		modules = append(modules, compileTask(imported, configuration, owner))
		libraries = append(libraries, linkTask(imported, configuration, owner))
	}
	return task.Task{
		Name: name, Role: owner, Group: group, Needs: append(slices.Clone(modules), libraries...), Recipe: recipe,
		Outputs: []string{"record"}, Tools: tools(owner),
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{tests.Sources})
			if err != nil {
				return identity.Inputs{}, err
			}
			consumed, err := digests(env, modules, "interface")
			if err != nil {
				return identity.Inputs{}, err
			}
			linked, err := digests(env, libraries, "tree")
			for key, digest := range linked {
				consumed[key] = digest
			}
			selection, marshalErr := json.Marshal(env.Test)
			if err == nil {
				err = marshalErr
			}
			return identity.Inputs{
				Arguments: append(arguments(configuration), string(selection)),
				Sources:   sources, Consumed: consumed,
			}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			chain, err := newToolchain(ctx, owner, env.Workspace)
			if err != nil {
				return nil, err
			}
			search, err := interfaces(ctx, env, modules, directory)
			if err != nil {
				return nil, err
			}
			linked, err := linkFlags(ctx, env, imports, libraries)
			if err != nil {
				return nil, err
			}
			files, err := swiftFiles(filepath.Join(env.Workspace, tests.Sources))
			if err != nil {
				return nil, err
			}
			entry := filepath.Join(directory, "entry.swift")
			if err := os.WriteFile(entry, []byte(entryPoint), 0644); err != nil {
				return nil, err
			}
			runner := filepath.Join(directory, tests.Name)
			args := append([]string{
				"-parse-as-library", "-module-name", tests.Name,
				"-module-cache-path", filepath.Join(directory, "module-cache"), "-o", runner,
			}, chain.target...)
			args = append(args, languageFlags(configuration, env.Workspace)...)
			// languageFlags already instrument the compile; the link needs
			// the sanitizer's runtime as well.
			args = append(args, sanitizerRuntime(configuration, owner)...)
			args = append(args, search...)
			args = append(args, linked...)
			args = append(args, chain.testing...)
			args = append(args, files...)
			args = append(args, entry)
			var run []string
			for _, filter := range env.Test.Filters {
				run = append(run, "--filter", filter)
			}
			for _, skip := range env.Test.Skips {
				run = append(run, "--skip", skip)
			}
			if err := env.Execute(ctx, []task.Action{
				{
					Name:    name + ".runner",
					Command: process.Command{Path: chain.swiftc, Args: args, Dir: env.Workspace, Env: chain.variables, Isolated: chain.isolated},
				},
				{
					Name: name, After: []string{name + ".runner"},
					Command: process.Command{Path: runner, Args: run, Dir: env.Workspace, Env: chain.variables, Isolated: chain.isolated},
				},
			}); err != nil {
				return nil, err
			}
			data, err := json.Marshal(Record{Tests: tests.Name, Selection: env.Test})
			if err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "record.json")
			return map[string]string{"record": output}, os.WriteFile(output, data, 0644)
		},
	}
}

// entryPoint is a test runner's main: Swift Testing's own entry point,
// which runs every test the runner links unless its arguments filter them.
const entryPoint = `import Testing

@main enum Runner {
    static func main() async {
        await Testing.__swiftPMEntryPoint() as Never
    }
}
`

// digests reads each producer's slot digest, keyed by producer and slot.
func digests(env *task.Env, producers []string, slot string) (map[string]string, error) {
	consumed := map[string]string{}
	for _, producer := range producers {
		digest, err := env.Digest(producer, slot)
		if err != nil {
			return nil, err
		}
		consumed[producer+"."+slot] = digest
	}
	return consumed, nil
}

// interfaces extracts each compile producer's interfaces under directory
// and returns the search flags that reach them.
func interfaces(ctx context.Context, env *task.Env, producers []string, directory string) ([]string, error) {
	var flags []string
	for _, producer := range producers {
		path, err := env.Fetch(ctx, producer, "interface")
		if err != nil {
			return nil, err
		}
		destination := filepath.Join(directory, "imports", producer)
		if err := os.MkdirAll(filepath.Dir(destination), 0755); err != nil {
			return nil, err
		}
		if err := archive.Extract(path, destination); err != nil {
			return nil, err
		}
		flags = append(flags, "-I", destination)
	}
	return flags, nil
}

// linkFlags link against each library producer's framework and record
// where it loads from.
func linkFlags(ctx context.Context, env *task.Env, names, producers []string) ([]string, error) {
	var flags []string
	for i, producer := range producers {
		tree, err := env.Tree(ctx, producer)
		if err != nil {
			return nil, err
		}
		lib := filepath.Join(tree, "lib")
		flags = append(flags, "-L", lib, "-l"+names[i], "-Xlinker", "-rpath", "-Xlinker", lib)
	}
	return flags, nil
}

// sanitizerLinkFlags instrument a link with the configuration's sanitizer.
func sanitizerLinkFlags(configuration Configuration, owner string) []string {
	if configuration.Sanitizer == "" {
		return nil
	}
	return append([]string{"-sanitize=" + configuration.Sanitizer}, sanitizerRuntime(configuration, owner)...)
}

// sanitizerRuntime is the runtime a sanitized link needs beyond what
// -sanitize links: on Linux, UBSan's handlers come from libubsan. On macOS,
// clang's own runtime carries them.
func sanitizerRuntime(configuration Configuration, owner string) []string {
	if owner != role.Linux {
		return nil
	}
	return swiftbuild.SanitizerFlags(configuration.Sanitizer)
}
