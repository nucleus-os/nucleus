package framework_test

import (
	"fmt"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/catalog"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/compile"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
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
		if slices.Contains(job, "-primary-file") {
			// The objects tell a program's frontends apart, and which
			// sources each compiles.
			label := strings.Join(job[:2], " ")
			for i, arg := range job[:len(job)-1] {
				if arg == "-o" {
					label += " " + filepath.Base(job[i+1])
				}
			}
			return label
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
		label := name(args)
		mine, found := remaining[label]
		if !found {
			// The build discards a library's wrapped module. A program's
			// links, and only a library prints interfaces.
			uses := func(option string) bool {
				return slices.ContainsFunc(lowered, func(action task.Action) bool { return slices.Contains(action.Command.Args, option) })
			}
			if len(args) > 0 && args[0] == "-modulewrap" && (!uses("-primary-file") || uses("-emit-module-interface-path")) {
				continue
			}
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

// A module that takes an option without a qualified lowering fails here, on
// any host, before a role compiles it. Every host derives the same plan, so
// none names a path of the host that derives it.
func TestEveryModuleHasALowering(t *testing.T) {
	workspace, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	baseline, err := role.Load(workspace)
	if err != nil {
		t.Fatal(err)
	}
	ctx := identity.WithSnapshot(t.Context())
	graph := catalog.Graph()
	sdk := framework.Release
	sdk.Name, sdk.DisableTesting, sdk.PrivateNames, sdk.PackageOptimization = "sdk", true, true, framework.PackageOptimization
	thin, full := framework.Deployed, framework.Deployed
	thin.LTO, full.LTO = "llvm-thin", "llvm-full"
	for _, built := range []struct {
		platform       framework.Platform
		role           string
		kinds          []framework.Kind
		configurations []framework.Configuration
	}{
		{framework.Windows, role.Windows, []framework.Kind{framework.Library, framework.Executable, framework.TestSuite},
			[]framework.Configuration{sdk, framework.Release}},
		{framework.Windows, role.Linux, []framework.Kind{framework.Library, framework.Executable, framework.TestSuite},
			[]framework.Configuration{sdk, framework.Deployed, framework.WindowsTests()}},
		{framework.MacOS, role.MacOS, []framework.Kind{framework.Library, framework.Executable, framework.TestSuite},
			[]framework.Configuration{sdk, framework.Release, framework.Debug, framework.Release.Traced()}},
		{framework.Linux, role.Linux, []framework.Kind{framework.Library, framework.Executable, framework.TestSuite}, append([]framework.Configuration{
			sdk, framework.Release, framework.Debug, framework.Release.Traced(),
			framework.Deployed, framework.DeployedTests("testing"), thin, full,
		}, framework.Sanitized...)},
	} {
		found := map[framework.Kind]bool{}
		for name := range graph.Present(built.platform) {
			module := graph.Module(name)
			if !slices.Contains(built.kinds, module.Kind) {
				continue
			}
			found[module.Kind] = true
			for _, configuration := range built.configurations {
				build := framework.Build{Graph: graph, Role: built.role, Target: built.platform, Configuration: configuration}
				plan, err := build.LowerCompile(ctx, workspace, baseline, module)
				if err != nil {
					t.Errorf("%s: %v", configuration.Name, err)
				}
				if len(plan.Commands) == 0 && plan.Clang == nil {
					t.Errorf("%s: %s compiles nothing", configuration.Name, plan.Task)
				}
				plans := []compile.Plan{plan}
				if module.Public && module.Kind == framework.Library {
					plans = append(plans, build.PlanPublic(baseline, module))
				}
				for _, plan := range plans {
					if paths := framework.HostPaths(plan); len(paths) > 0 {
						t.Errorf("%s: %s names %q", configuration.Name, plan.Task, paths)
					}
				}
			}
		}
		if len(found) != len(built.kinds) {
			t.Errorf("the catalog declares only %v for %s, of %v", found, built.role, built.kinds)
		}
	}
}

// probe lowers the driver's command with args for a task of its own.
func probe(objects []string, args ...string) ([]compile.Command, error) {
	return framework.Lower("framework.Probe", compile.Command{Name: "compile", Path: "/usr/bin/swiftc", Args: args}, objects)
}

func TestLoweringRejectsWhatItDoesNotKnow(t *testing.T) {
	module := []string{"-c", "-wmo", "-parse-as-library", "-module-name", "Probe", "-emit-module-path", "Probe.swiftmodule",
		"-avoid-emit-module-source-info", "-o", "Probe.o"}
	library := append(slices.Clone(module), "-emit-module-interface-path", "Probe.swiftinterface",
		"-emit-private-module-interface-path", "Probe.private.swiftinterface", "-emit-package-module-interface-path", "Probe.package.swiftinterface")
	names := func(commands []compile.Command) (names []string) {
		for _, command := range commands {
			names = append(names, command.Name)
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
		// One that shares no bodies has nothing for that compile to add.
		{module, []string{"-O", "-disable-cmo"}, []string{"compile", "module"}},
		{module, []string{"-O", "-enable-library-evolution"}, []string{"compile", "module"}},
	} {
		commands, err := probe(nil, slices.Concat(test.base, test.args, []string{compile.Sources})...)
		if got := names(commands); err != nil || !slices.Equal(got, test.want) {
			t.Errorf("%v lowers to %v (%v), want %v", test.args, got, err, test.want)
		}
	}
	// For Windows every frontend chooses the C runtime, except the one that
	// emits a module apart from its object.
	commands, err := probe(nil, slices.Concat(library, []string{"-target", "x86_64-unknown-windows-msvc", compile.Sources})...)
	if err != nil {
		t.Fatal(err)
	}
	for _, command := range commands {
		chooses := slices.Contains(command.Args, "-autolink-library")
		if separate := command.Name == "module"; chooses == separate {
			t.Errorf("%s chooses the C runtime: %t", command.Name, chooses)
		}
	}
	for _, args := range [][]string{
		slices.Concat(library, []string{"-sanitize=undefined", compile.Sources}),
		slices.Concat(library, []string{"-Osize", compile.Sources}),
		slices.Concat(library, []string{compile.Sources, "-swift-version"}),
		slices.Concat(library, []string{compile.Sources, "Probe.swift"}),
		slices.Concat(library, []string{compile.Sources, compile.List("unknown")}),
		slices.Concat(module, []string{"-emit-module-interface-path", "Probe.swiftinterface", compile.Sources}),
		library,
	} {
		if commands, err := probe(nil, args...); err == nil {
			t.Errorf("%v lowers to %v", args, names(commands))
		}
	}
}

// A program's sources each compile into an object of their own, in frontends
// that a batch count shares them out among.
func TestProgramsShareTheirSourcesOut(t *testing.T) {
	objects := []string{"A.o", "B.o", "C.o", "D.o", "E.o", "main.o"}
	lowered := func(objects []string, args ...string) ([]compile.Command, error) {
		return probe(objects, slices.Concat([]string{"-c", "-module-name", "Probe", "-emit-module-path", "Probe.swiftmodule",
			"-avoid-emit-module-source-info"}, args, []string{compile.Sources})...)
	}
	for _, test := range []struct {
		objects, args []string
		mode          string
		// want is what each frontend writes, after the sources it compiles.
		want []string
	}{
		{objects[:2], []string{"-O"}, "-c", []string{compile.Primary(0, 1) + " A.o", compile.Primary(1, 2) + " B.o"}},
		{objects[:2], []string{"-O", "-lto=llvm-thin"}, "-emit-bc", []string{compile.Primary(0, 1) + " A.o", compile.Primary(1, 2) + " B.o"}},
		{objects, []string{"-enable-batch-mode", "-driver-batch-count", "4"}, "-c", []string{
			compile.Primary(0, 2) + " A.o B.o", compile.Primary(2, 4) + " C.o D.o", compile.Primary(4, 5) + " E.o", compile.Primary(5, 6) + " main.o"}},
		{objects[:2], []string{"-enable-batch-mode", "-driver-batch-count", "4"}, "-c", []string{compile.Primary(0, 1) + " A.o", compile.Primary(1, 2) + " B.o"}},
	} {
		commands, err := lowered(test.objects, test.args...)
		if err != nil {
			t.Errorf("%v: %v", test.args, err)
			continue
		}
		var got []string
		for _, command := range commands[:len(commands)-2] {
			if command.Args[1] != test.mode {
				t.Errorf("%v compiles with %s, want %s", test.args, command.Args[1], test.mode)
			}
			writes := command.Args[2]
			for i, arg := range command.Args {
				if arg == "-o" {
					writes += " " + command.Args[i+1]
				}
			}
			got = append(got, writes)
		}
		if !slices.Equal(got, test.want) {
			t.Errorf("%v writes %q, want %q", test.args, got, test.want)
		}
		emit, wrap := commands[len(commands)-2], commands[len(commands)-1]
		if !slices.Equal(wrap.After, []string{emit.Name}) {
			t.Errorf("the wrapped module waits for %v, not %s", wrap.After, emit.Name)
		}
	}
	for _, test := range []struct{ objects, args []string }{
		{nil, nil},
		{objects, []string{"-enable-batch-mode"}},
		{objects, []string{"-enable-batch-mode", "-driver-batch-count", "0"}},
	} {
		if _, err := lowered(test.objects, test.args...); err == nil {
			t.Errorf("%v %v has a lowering", test.args, test.objects)
		}
	}
}

// A library whose sources have objects of their own still writes its module
// and interfaces from one frontend, which clients start on, and wraps no
// module.
func TestALibraryCanShareItsSourcesOut(t *testing.T) {
	objects := []string{"A.o", "B.o", "C.o"}
	args := []string{"-c", "-parse-as-library", "-module-name", "Probe", "-emit-module-path", "Probe.swiftmodule",
		"-avoid-emit-module-source-info", "-enable-library-evolution", "-emit-module-interface-path", "Probe.swiftinterface",
		"-emit-private-module-interface-path", "Probe.private.swiftinterface", "-emit-package-module-interface-path", "Probe.package.swiftinterface",
		"-enable-batch-mode", "-driver-batch-count", "2"}
	commands, err := probe(objects, slices.Concat(args, []string{"-Onone", compile.Sources})...)
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, command := range commands {
		names = append(names, command.Name)
	}
	if want := []string{"compile", "compile.1", "module", "interface.public", "interface.private", "interface.package"}; !slices.Equal(names, want) {
		t.Fatalf("lowers to %v, want %v", names, want)
	}
	for i, want := range []struct{ sources, writes string }{
		{compile.Primary(0, 2), "-o A.o -o B.o"}, {compile.Primary(2, 3), "-o C.o"},
	} {
		if got := strings.Join(commands[i].Args, " "); commands[i].Args[2] != want.sources || !strings.HasSuffix(got, want.writes) {
			t.Errorf("%s runs %s, want %s into %s", commands[i].Name, got, want.sources, want.writes)
		}
	}
	for _, option := range []string{"-emit-module-interface-path", "-emit-private-module-interface-path", "-emit-package-module-interface-path"} {
		for _, command := range commands {
			if writes := slices.Contains(command.Args, option); writes != (command.Name == "module") {
				t.Errorf("%s has %s: %t", command.Name, option, writes)
			}
		}
	}
	// The optimizer reads a whole module.
	for _, rejected := range [][]string{{"-Onone", "-wmo"}, {"-O", "-no-emit-module-separately-wmo"}} {
		if _, err := probe(objects, slices.Concat(args, rejected, []string{compile.Sources})...); err == nil {
			t.Errorf("%v has a lowering", rejected)
		}
	}
}

// The frontend that writes a library's module writes its C++ header, as the
// driver has it do, and no other frontend does.
func TestTheModulesFrontendWritesTheCxxHeader(t *testing.T) {
	args := []string{"-c", "-wmo", "-parse-as-library", "-module-name", "Probe", "-emit-module-path", "Probe.swiftmodule",
		"-avoid-emit-module-source-info", "-o", "Probe.o", "-emit-clang-header-path", "Probe-Swift.h"}
	for optimization, writer := range map[string]string{"-Onone": "module", "-O": "compile"} {
		commands, err := probe(nil, slices.Concat(args, []string{optimization, compile.Sources})...)
		if err != nil {
			t.Fatal(err)
		}
		for _, command := range commands {
			at := slices.Index(command.Args, "-emit-objc-header-path")
			if writes := at >= 0; writes != (command.Name == writer) {
				t.Errorf("%s: %s writes the header: %t", optimization, command.Name, writes)
			} else if writes && command.Args[at+1] != "Probe-Swift.h" {
				t.Errorf("%s: %s writes the header to %s", optimization, command.Name, command.Args[at+1])
			}
			if slices.Contains(command.Args, "-emit-clang-header-path") {
				t.Errorf("%s: %s keeps the driver's option", optimization, command.Name)
			}
		}
	}
	// A program has no module for a client to import.
	program := []string{"-c", "-module-name", "Probe", "-emit-module-path", "Probe.swiftmodule", "-avoid-emit-module-source-info",
		"-emit-clang-header-path", "Probe-Swift.h", compile.Sources}
	if _, err := probe([]string{"A.o"}, program...); err == nil {
		t.Error("a program's header has a lowering")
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
