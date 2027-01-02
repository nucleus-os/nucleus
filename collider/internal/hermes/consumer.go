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

// reports passes when a compiler's version names the pinned release.
const reports = `"$1" --version | grep -qF "Hermes release version: $2" && exit
echo "$1 does not report Hermes release $2:" >&2
"$1" --version >&2
exit 1`

// Consumer checks a role's release tree as an embedder uses it. It compiles
// JavaScript with both of the tree's compilers, links a C++ program against
// the archive and the headers alone, and runs it. The program also formats
// numbers and dates, maps case and sorts through Intl, and requires the one
// output every role prints.
func Consumer(platform Platform) task.Task {
	name, release := "test.hermes-consumer."+platform.Role, Release(platform)
	return platform.reads(task.Task{
		Name: name, Role: platform.Role, Recipe: recipe, Outputs: []string{"record"}, Needs: []string{release},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{Fixture})
			if err != nil {
				return identity.Inputs{}, err
			}
			digest, err := env.Digest(release, "tree")
			return identity.Inputs{Arguments: []string{ReleaseVersion}, Sources: sources,
				Consumed: map[string]string{"hermes": digest}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			tree, err := env.Tree(ctx, release)
			if err != nil {
				return nil, err
			}
			tools, err := platform.open(ctx, env, directory)
			if err != nil {
				return nil, err
			}
			tools.root.Read(tree)
			// The actions see the fixture's copies and nothing else of the
			// checkout.
			for _, file := range fixture {
				if err := copyFile(filepath.Join(env.Workspace, Fixture, file), filepath.Join(directory, file), 0644); err != nil {
					return nil, err
				}
			}
			include := filepath.Join(tree, "include")
			hermesc, shermes := filepath.Join(tree, filepath.FromSlash(Compiler)), filepath.Join(tree, filepath.FromSlash(StaticCompiler))
			compile := func(args ...string) []string {
				return append(append(append([]string{}, tools.compile...), "-O2", "-DNDEBUG", "-I", include), args...)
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
			steps.step("link", task.Compile, tools.command(directory, tools.cxx, append(append([]string{}, tools.link...),
				"consumer.o", "unit.o", filepath.Join(tree, filepath.FromSlash(Archive)), "-o", "consumer")...))
			steps.step("run", task.Test,
				tools.command(directory, filepath.Join(directory, "consumer"), "bytecode.hbc", ReleaseVersion, "intl.js", "intl.expected"))
			if err := env.Execute(ctx, steps.actions); err != nil {
				return nil, err
			}
			record := filepath.Join(directory, "record")
			return map[string]string{"record": record}, os.WriteFile(record, []byte(ReleaseVersion+"\n"), 0644)
		},
	})
}
