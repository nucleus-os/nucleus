package framework_test

import (
	"fmt"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// printedJobs reads what the driver prints of its jobs: a program and its
// arguments to a line, quoted for the host's shell. Only this audit reads
// it. A build derives its frontends from its own inputs.
func printedJobs(output string) [][]string {
	var jobs [][]string
	for line := range strings.Lines(output) {
		job := unquote(strings.TrimSpace(line))
		// Arguments the driver moved to a response file follow as a comment.
		if comment := slices.Index(job, "#"); comment > 0 {
			job = append(job[:1:1], job[comment+1:]...)
		}
		if len(job) > 0 {
			jobs = append(jobs, job)
		}
	}
	return jobs
}

func unquote(line string) []string {
	var words []string
	var word strings.Builder
	var quote byte
	started := false
	for i := 0; i < len(line); i++ {
		switch c := line[i]; {
		case quote != 0 && c == quote:
			quote = 0
		case quote == '"' && c == '\\':
			// Windows doubles the backslashes that end a quoted word and
			// leaves every other as it is.
			run := i
			for run < len(line) && line[run] == '\\' {
				run++
			}
			count := run - i
			if run < len(line) && line[run] == '"' {
				word.WriteString(strings.Repeat(`\`, count/2))
				if count%2 == 1 {
					word.WriteByte('"')
					run++
				}
			} else {
				word.WriteString(strings.Repeat(`\`, count))
			}
			i = run - 1
		case quote != 0:
			word.WriteByte(c)
		case c == '\'' || c == '"':
			quote, started = c, true
		case c == '\\' && i+1 < len(line) && line[i+1] == '\'':
			word.WriteByte('\'')
			started = true
			i++
		case c == ' ':
			if started {
				words = append(words, word.String())
				word.Reset()
				started = false
			}
		default:
			word.WriteByte(c)
			started = true
		}
	}
	if started {
		words = append(words, word.String())
	}
	return words
}

// jobDifferences compares the driver's jobs for a command with its lowering,
// argument by argument, and reports how many jobs the driver starts. The
// driver hands its frontend long lists of sources and supplementary outputs
// in files that end with it. The products judge what those files hold.
func jobDifferences(printed string, lowered []task.Action) (started int, differences []string) {
	name := func(job []string) string {
		if len(job) > 2 && job[1] == "-typecheck-module-from-interface" {
			return job[1] + " " + filepath.Base(job[2])
		}
		return strings.Join(job[:min(2, len(job))], " ")
	}
	reduce := func(job []string, mapped bool) []string {
		var kept []string
		for i := 0; i < len(job); i++ {
			switch arg := job[i]; {
			case arg == "-filelist" || arg == "-supplementary-output-file-map":
				i++
			case mapped && strings.HasPrefix(arg, "-emit-") && strings.HasSuffix(arg, "-path"):
				i++
			case filepath.Ext(arg) == ".swift":
			default:
				kept = append(kept, arg)
			}
		}
		return kept
	}
	remaining := map[string][]string{}
	for _, action := range lowered {
		remaining[name(action.Command.Args)] = action.Command.Args
	}
	for _, job := range printedJobs(printed) {
		started++
		program, args := job[0], job[1:]
		if strings.TrimSuffix(filepath.Base(program), ".exe") != "swift-frontend" {
			differences = append(differences, "the driver also runs "+program)
			continue
		}
		if len(args) > 0 && args[0] == "-modulewrap" {
			continue
		}
		label := name(args)
		mine, found := remaining[label]
		if !found {
			differences = append(differences, "the driver also runs "+label)
			continue
		}
		delete(remaining, label)
		mapped := slices.Contains(args, "-supplementary-output-file-map")
		want, got := reduce(args, mapped), reduce(mine, mapped)
		for i := range max(len(want), len(got)) {
			if i >= len(want) || i >= len(got) || want[i] != got[i] {
				differences = append(differences, fmt.Sprintf("%s: at argument %d the driver passes %q, the lowering %q",
					label, i, want[min(i, len(want)):min(i+4, len(want))], got[min(i, len(got)):min(i+4, len(got))]))
				break
			}
		}
	}
	for label := range remaining {
		differences = append(differences, "the driver runs no "+label)
	}
	slices.Sort(differences)
	return started, differences
}

// A library that takes an option without a qualified lowering fails here, on
// any host, before a role compiles it.
func TestEveryLibraryHasALowering(t *testing.T) {
	graph := catalog.Graph()
	sdk := framework.Release
	sdk.Name, sdk.DisableTesting, sdk.PrivateNames, sdk.PackageOptimization = "sdk", true, true, framework.PackageOptimization
	thin, full := framework.Deployed, framework.Deployed
	thin.LTO, full.LTO = "llvm-thin", "llvm-full"
	for _, built := range []struct {
		platform       framework.Platform
		role           string
		configurations []framework.Configuration
	}{
		{framework.Windows, role.Windows, []framework.Configuration{sdk, framework.Release}},
		{framework.Linux, role.Linux, append([]framework.Configuration{
			sdk, framework.Release, framework.Debug, framework.Release.Traced(),
			framework.Deployed, framework.DeployedTests("testing"), thin, full,
		}, framework.Sanitized...)},
	} {
		libraries := 0
		for name := range graph.Present(built.platform) {
			module := graph.Module(name)
			if module.Kind != framework.Library {
				continue
			}
			libraries++
			for _, configuration := range built.configurations {
				build := framework.Build{Graph: graph, Role: built.role, Configuration: configuration}
				if err := build.LowerLibrary(module); err != nil {
					t.Errorf("%s: %v", configuration.Name, err)
				}
			}
		}
		if libraries == 0 {
			t.Errorf("the catalog declares no library for %s", built.role)
		}
	}
}

func TestLoweringRejectsWhatItDoesNotKnow(t *testing.T) {
	module := []string{"-c", "-wmo", "-parse-as-library", "-module-name", "Probe", "-emit-module-path", "Probe.swiftmodule",
		"-avoid-emit-module-source-info", "-o", "Probe.o"}
	library := append(slices.Clone(module), "-emit-module-interface-path", "Probe.swiftinterface",
		"-emit-private-module-interface-path", "Probe.private.swiftinterface", "-emit-package-module-interface-path", "Probe.package.swiftinterface")
	compile := func(args ...string) ([]task.Action, error) {
		return framework.Lower(task.Action{Name: "framework.Probe.compile", Command: process.Command{Path: filepath.Join("usr", "bin", "swiftc"), Args: args}})
	}
	names := func(actions []task.Action) (names []string) {
		for _, action := range actions {
			names = append(names, strings.TrimPrefix(action.Name, "framework.Probe."))
		}
		return names
	}
	for _, test := range []struct {
		base, args, want []string
	}{
		{library, nil, []string{"compile", "module", "interface.public", "interface.private", "interface.package"}},
		{library, []string{"-no-emit-module-separately-wmo"}, []string{"compile", "interface.public", "interface.private", "interface.package"}},
		{library, []string{"-no-emit-module-separately-wmo", "-no-verify-emitted-module-interface"}, []string{"compile"}},
		// Without library evolution an optimized compile writes its module too.
		{module, []string{"-Onone"}, []string{"compile", "module"}},
		{module, []string{"-O"}, []string{"compile"}},
		{module, []string{"-O", "-enable-library-evolution"}, []string{"compile", "module"}},
	} {
		actions, err := compile(slices.Concat(test.base, test.args, []string{"Probe.swift"})...)
		if got := names(actions); err != nil || !slices.Equal(got, test.want) {
			t.Errorf("%v lowers to %v (%v), want %v", test.args, got, err, test.want)
		}
	}
	// For Windows every frontend chooses the C runtime, except the one that
	// emits a module apart from its object.
	actions, err := compile(slices.Concat(library, []string{"-target", "x86_64-unknown-windows-msvc", "Probe.swift"})...)
	if err != nil {
		t.Fatal(err)
	}
	for _, action := range actions {
		chooses := slices.Contains(action.Command.Args, "-autolink-library")
		if separate := strings.HasSuffix(action.Name, ".module"); chooses == separate {
			t.Errorf("%s chooses the C runtime: %t", action.Name, chooses)
		}
	}
	for _, args := range [][]string{
		slices.Concat(library, []string{"-sanitize=undefined", "Probe.swift"}),
		slices.Concat(library, []string{"-Osize", "Probe.swift"}),
		slices.Concat(library, []string{"Probe.swift", "-swift-version"}),
		slices.Concat(library, []string{"Probe.c"}),
		slices.Concat(module, []string{"-emit-module-interface-path", "Probe.swiftinterface", "Probe.swift"}),
		library,
	} {
		if actions, err := compile(args...); err == nil {
			t.Errorf("%v lowers to %v", args, names(actions))
		}
	}
}

func TestPrintedJobsReadEitherShell(t *testing.T) {
	for line, want := range map[string][]string{
		`/usr/bin/swift-frontend -frontend 'Probe café.swift' 'it'\''s'`:                  {"/usr/bin/swift-frontend", "-frontend", "Probe café.swift", "it's"},
		`C:\bin\swift-frontend.exe -sdk "C:\Program Files (x86)\Kit" "ends in \\" "a\"b"`: {`C:\bin\swift-frontend.exe`, "-sdk", `C:\Program Files (x86)\Kit`, `ends in \`, `a"b`},
		`/usr/bin/swift-frontend @/tmp/arguments.resp # -frontend -c`:                     {"/usr/bin/swift-frontend", "-frontend", "-c"},
	} {
		if got := printedJobs(line); len(got) != 1 || !slices.Equal(got[0], want) {
			t.Errorf("%s reads as %q, want %q", line, got, want)
		}
	}
}
