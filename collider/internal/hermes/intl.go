package hermes

import (
	"context"
	"fmt"
	"os"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Test262 is the ECMAScript conformance suite at the commit upstream's CI
// tests Hermes against. Its intl402 directory holds ECMA-402's tests, and
// upstream's skip list names the ones Hermes does not claim.
var Test262 = struct{ Remote, Commit string }{
	Remote: "https://github.com/tc39/test262.git",
	Commit: "c9aa6126e8f6fe2c6f668c65bfba771ffc8a6096",
}

// intlTargets are what upstream's Intl tests run: the VM's command-line
// program, both compilers with the libraries shermes links a program
// against, and the tool that checks printed output.
var intlTargets = []string{"hermes", "hermesc", "shermes-dep", "FileCheck"}

// intlOptions are the release flavor's runtime with upstream's test suite,
// which CMake builds unless told otherwise.
func intlOptions() []string {
	return append(append([]string{}, engine...), debugger(Release.Debugger))
}

// Intl checks a role's ECMA-402 against upstream's tests. It builds the
// pinned source a second time with the runtime's options and upstream's
// test suite, since the tests drive programs the release tree leaves out,
// then runs upstream's own Intl tests and test262's intl402 through
// upstream's runners. Either fails the task on one failing test.
func Intl(platform Platform) task.Task {
	name := "test.hermes-intl." + platform.Role
	return platform.reads(task.Task{
		Name: name, Role: platform.Role, Recipe: recipe, Outputs: []string{"record"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			arguments := append(append(intlOptions(), intlTargets...), Test262.Commit)
			return platform.inputs(ctx, env, arguments...)
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			build, err := platform.configure(ctx, env, directory, name, func(tools toolchain) []string {
				return append(intlOptions(), tools.programs...)
			}, intlTargets)
			if err != nil {
				return nil, err
			}
			suite := filepath.Join(directory, "test262")
			if err := acquire.ExportCommit(ctx, Test262.Remote, Test262.Commit, suite); err != nil {
				return nil, fmt.Errorf("acquire test262 %s: %w", Test262.Commit, err)
			}
			tools, steps, bin := build.tools, &build.steps, filepath.Join(build.out, "bin")
			parameter := func(name, value string) []string { return []string{"--param", name + "=" + value} }
			// One job runs the tests in lit's own process. Its pool of
			// workers takes a POSIX semaphore, which a Mac's action may not
			// create.
			lit := []string{filepath.Join(bin, "hermes-lit"), "-sv", "-j1"}
			for _, pair := range [][2]string{
				{"test_exec_root", filepath.Join(build.out, "test")},
				{"intl_enabled", "ON"},
				{"FileCheck", filepath.Join(bin, "FileCheck")},
				{"hermes", filepath.Join(bin, "hermes")},
				{"hermesc", filepath.Join(bin, "hermesc")},
				{"shermes", filepath.Join(bin, "shermes")},
			} {
				lit = append(lit, parameter(pair[0], pair[1])...)
			}
			lit = append(lit, filepath.Join(build.source, "test", "hermes", "intl"))
			steps.step("upstream", task.Test, tools.command(directory, tools.python, lit...))
			steps.step("test262", task.Test, tools.command(directory, tools.python,
				filepath.Join(build.source, "utils", "test_runner.py"), "--test-intl",
				filepath.Join(suite, "test", "intl402"), "-b", bin,
				"--work-dir", filepath.Join(directory, "test262-work")))
			if err := env.Execute(ctx, steps.actions); err != nil {
				return nil, err
			}
			record := filepath.Join(directory, "record")
			return map[string]string{"record": record}, os.WriteFile(record, []byte(Test262.Commit+"\n"), 0644)
		},
	})
}
