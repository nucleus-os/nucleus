package hermes

import (
	"context"
	"os"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Fixture holds the consumer's sources.
const Fixture = "integration-tests/hermes-consumer"

// fixture names the consumer's sources: the embedder, the JavaScript each
// compiler takes, and the Intl script with what it prints on every role.
var fixture = []string{"consumer.cpp", "bytecode.js", "unit.js", "intl.js", "intl.expected"}

// inspectorFixture is the program that drives a development tree's debugger.
const inspectorFixture = "debugger.cpp"

// reports passes when a compiler's version names the pinned release.
const reports = `"$1" --version | grep -qF "Hermes release version: $2" && exit
echo "$1 does not report Hermes release $2:" >&2
"$1" --version >&2
exit 1`

// debugging matches the start of the mangled name of each symbol the
// debugger adds to an archive: the protocol agent's namespace, the
// asynchronous debugger and the VM's debugger.
const debugging = "N8facebook6hermes3cdp|ZN8facebook6hermes8debugger16AsyncDebuggerAPI|ZN6hermes2vm8Debugger"

// symbols passes when the archive $2 defines debugger symbols exactly if $4
// is "with". $1 is nm and $3 the pattern.
const symbols = `"$1" --defined-only "$2" > defined.txt 2> /dev/null || { echo "$1 cannot read $2" >&2; exit 1; }
found=without
grep -qE "$3" defined.txt && found=with
[ "$found" = "$4" ] && exit
echo "$2 is $found debugger symbols, and its flavor is $4 them" >&2
exit 1`

// Consumer checks a role's tree of a flavor as an embedder uses it. It
// compiles JavaScript with both compilers, which the release tree holds for
// both flavors, links a C++ program against the flavor's archive and
// headers alone, and runs it. The program also formats numbers and dates,
// maps case and sorts through Intl, and requires the one output every role
// prints.
//
// The release archive must define no debugger symbol. Against the
// development flavor a second program is an inspector: it creates a
// protocol agent for a runtime, evaluates an expression, and resumes a
// script it paused at a breakpoint.
func Consumer(platform Platform, flavor Flavor) task.Task {
	name := "test.hermes-consumer." + platform.Role
	if flavor != Release {
		name = "test.hermes-consumer-" + flavor.Name + "." + platform.Role
	}
	compilers, runtime := Tree(platform, Release), Tree(platform, flavor)
	needs := []string{compilers}
	if runtime != compilers {
		needs = append(needs, runtime)
	}
	return platform.reads(task.Task{
		Name: name, Role: platform.Role, Recipe: recipe, Outputs: []string{"record"}, Needs: needs,
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{Fixture})
			if err != nil {
				return identity.Inputs{}, err
			}
			consumed := map[string]string{}
			for _, tree := range needs {
				if consumed[tree], err = env.Digest(tree, "tree"); err != nil {
					return identity.Inputs{}, err
				}
			}
			return identity.Inputs{Arguments: []string{ReleaseVersion, flavor.Name}, Sources: sources, Consumed: consumed}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			tools, err := platform.open(ctx, env, directory)
			if err != nil {
				return nil, err
			}
			trees := map[string]string{}
			for _, tree := range needs {
				if trees[tree], err = env.Tree(ctx, tree); err != nil {
					return nil, err
				}
				tools.root.Read(trees[tree])
			}
			// The actions see the fixture's copies and nothing else of the
			// checkout.
			sources := fixture
			if flavor.Debugger {
				sources = append(append([]string{}, fixture...), inspectorFixture)
			}
			for _, file := range sources {
				if err := copyFile(filepath.Join(env.Workspace, Fixture, file), filepath.Join(directory, file), 0644); err != nil {
					return nil, err
				}
			}
			tree := trees[runtime]
			include, library := filepath.Join(tree, "include"), filepath.Join(tree, filepath.FromSlash(Archive))
			hermesc := filepath.Join(trees[compilers], filepath.FromSlash(Compiler))
			shermes := filepath.Join(trees[compilers], filepath.FromSlash(StaticCompiler))
			compile := func(args ...string) []string {
				return append(append(append([]string{}, tools.compile...), "-O2", "-DNDEBUG", "-I", include), args...)
			}
			link := func(args ...string) []string {
				return append(append([]string{}, tools.link...), args...)
			}
			steps := sequence{name: name}
			// shermes prints no release version at the pinned revision: the
			// runtime that loads its unit reports the version instead.
			steps.step("hermesc-version", task.Test,
				tools.command(directory, "/bin/sh", "-c", reports, "sh", hermesc, ReleaseVersion))
			steps.step("bytecode", task.Compile,
				tools.command(directory, hermesc, "-emit-binary", "-out", "bytecode.hbc", "bytecode.js"))
			steps.step("unit-source", task.Compile,
				tools.command(directory, shermes, "-exported-unit=unit", "-emit-c", "-o", "unit.c", "unit.js"))
			steps.step("unit", task.Compile, tools.command(directory, tools.cc, compile("-c", "unit.c")...))
			steps.step("embedder", task.Compile,
				tools.command(directory, tools.cxx, compile("-std=c++20", "-c", "consumer.cpp")...))
			steps.step("link", task.Compile,
				tools.command(directory, tools.cxx, link("consumer.o", "unit.o", library, "-o", "consumer")...))
			steps.step("run", task.Test,
				tools.command(directory, filepath.Join(directory, "consumer"), "bytecode.hbc", ReleaseVersion, "intl.js", "intl.expected"))
			expected := "without"
			if flavor.Debugger {
				expected = "with"
				// The inspector defines nothing for the debugger: the
				// tree's headers say which classes its archive holds.
				steps.step("inspector", task.Compile,
					tools.command(directory, tools.cxx, compile("-std=c++20", "-c", inspectorFixture)...))
				steps.step("inspector-link", task.Compile,
					tools.command(directory, tools.cxx, link("debugger.o", library, "-o", "debugger")...))
				steps.step("inspector-run", task.Test, tools.command(directory, filepath.Join(directory, "debugger")))
			}
			steps.step("symbols", task.Test,
				tools.command(directory, "/bin/sh", "-c", symbols, "sh", tools.nm, library, debugging, expected))
			if err := env.Execute(ctx, steps.actions); err != nil {
				return nil, err
			}
			record := filepath.Join(directory, "record")
			return map[string]string{"record": record}, os.WriteFile(record, []byte(ReleaseVersion+"\n"), 0644)
		},
	})
}
