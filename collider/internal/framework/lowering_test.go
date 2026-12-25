package framework_test

import (
	"fmt"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// place is where the driver puts an option among its frontend's arguments.
// An interface records the frontend's options in the order they arrive, so
// the order is part of the output.
type place int

const (
	driverOnly place = iota
	targetPlace
	sdkPlace
	searchPlace
	cachePlace
	evolutionPlace
	testingPlace
	debugPlace
	identityPlace
	diagnosticPlace
	linkagePlace
	languagePlace
	optimizationPlace
	prefixPlace
	frontendPlace
	safetyPlace
	resourcePlace
	directoryPlace
	importerPlace
	verificationPlace
	modulePlace
	places
)

// driverOptions are the options a library's compile passes the driver, with
// how many values each takes. One that is not here has no qualified
// lowering, and lower rejects the command that carries it.
var driverOptions = map[string]struct {
	place  place
	values int
}{
	"-wmo":                                {driverOnly, 0},
	"-parse-as-library":                   {driverOnly, 0},
	"-use-ld=lld":                         {driverOnly, 0},
	"-avoid-emit-module-source-info":      {driverOnly, 0},
	"-no-emit-module-separately-wmo":      {driverOnly, 0},
	"-target":                             {targetPlace, 1},
	"-sdk":                                {sdkPlace, 1},
	"-visualc-tools-root":                 {sdkPlace, 1},
	"-visualc-tools-version":              {sdkPlace, 1},
	"-windows-sdk-root":                   {sdkPlace, 1},
	"-windows-sdk-version":                {sdkPlace, 1},
	"-I":                                  {searchPlace, 1},
	"-module-cache-path":                  {cachePlace, 1},
	"-enable-library-evolution":           {evolutionPlace, 0},
	"-enable-testing":                     {testingPlace, 0},
	"-g":                                  {debugPlace, 0},
	"-debug-info-format=codeview":         {debugPlace, 0},
	"-module-abi-name":                    {identityPlace, 1},
	"-warnings-as-errors":                 {diagnosticPlace, 0},
	"-Werror":                             {diagnosticPlace, 1},
	"-static":                             {linkagePlace, 0},
	"-swift-version":                      {languagePlace, 1},
	"-O":                                  {optimizationPlace, 0},
	"-debug-prefix-map":                   {prefixPlace, 1},
	"-Xfrontend":                          {frontendPlace, 1},
	"-strict-memory-safety":               {safetyPlace, 0},
	"-resource-dir":                       {resourcePlace, 1},
	"-file-compilation-dir":               {directoryPlace, 1},
	"-Xcc":                                {importerPlace, 1},
	"-no-verify-emitted-module-interface": {verificationPlace, 0},
	"-module-name":                        {modulePlace, 1},
	"-package-name":                       {modulePlace, 1},
	"-c":                                  {driverOnly, 0},
	"-emit-imported-modules":              {driverOnly, 0},
	"-o":                                  {driverOnly, 1},
	"-emit-module-path":                   {driverOnly, 1},
	"-emit-module-interface-path":         {driverOnly, 1},
	"-emit-private-module-interface-path": {driverOnly, 1},
	"-emit-package-module-interface-path": {driverOnly, 1},
}

// interfaces are the options that name a module's interfaces, in the order
// the driver emits and checks them.
var interfaces = []string{"-emit-module-interface-path", "-emit-private-module-interface-path", "-emit-package-module-interface-path"}

// invocation is a driver command, read option by option.
type invocation struct {
	placed  [places][]string
	given   map[string]string
	sources []string
}

func (in invocation) has(option string) bool {
	_, given := in.given[option]
	return given
}

func readInvocation(args []string) (invocation, error) {
	in := invocation{given: map[string]string{}}
	for i := 0; i < len(args); i++ {
		arg := args[i]
		if !strings.HasPrefix(arg, "-") {
			if filepath.Ext(arg) != ".swift" {
				return in, fmt.Errorf("the driver's input %s is no Swift source", arg)
			}
			in.sources = append(in.sources, arg)
			continue
		}
		option, known := driverOptions[arg]
		if !known {
			return in, fmt.Errorf("%s has no qualified lowering", arg)
		}
		if i+option.values >= len(args) {
			return in, fmt.Errorf("%s lacks its value", arg)
		}
		values := args[i+1 : i+1+option.values]
		i += option.values
		in.given[arg] = strings.Join(values, "")
		switch {
		case option.place == driverOnly:
		case arg == "-Xfrontend":
			in.placed[option.place] = append(in.placed[option.place], values...)
		default:
			in.placed[option.place] = append(append(in.placed[option.place], arg), values...)
		}
	}
	if len(in.sources) == 0 {
		return in, fmt.Errorf("the driver command names no source")
	}
	if !in.has("-parse-as-library") {
		return in, fmt.Errorf("only a library's compile has a qualified lowering")
	}
	return in, nil
}

// common are the arguments every frontend of the command takes: the given
// options where the driver places them, and what the driver adds of its own.
func (in invocation) common(command process.Command, verification bool) []string {
	windows := strings.Contains(in.given["-target"], "windows")
	toolchain := filepath.Dir(filepath.Dir(command.Path))
	var args []string
	for at := targetPlace; at < places; at++ {
		if at != verificationPlace || verification {
			args = append(args, in.placed[at]...)
		}
		switch at {
		case targetPlace:
			if len(in.placed[at]) == 0 {
				args = append(args, "-target", "x86_64-unknown-linux-gnu")
			}
			args = append(args, "-disable-objc-interop")
		case cachePlace:
			args = append(args, "-no-color-diagnostics", "-Xcc", "-fno-color-diagnostics")
		case debugPlace:
			if !windows {
				args = append(args, "-debug-info-format=dwarf")
			}
			args = append(args, "-dwarf-version=4")
		case directoryPlace:
			if len(in.placed[at]) == 0 {
				args = append(args, "-file-compilation-dir", command.Dir)
			}
		case importerPlace:
			args = append(args, "-no-auto-bridging-header-chaining")
		}
	}
	if runtime.GOOS == "windows" {
		args = append(args, "-in-process-plugin-server-path", filepath.Join(toolchain, "bin", "SwiftInProcPluginServer.dll"),
			"-plugin-path", filepath.Join(toolchain, "bin"), "-plugin-path", filepath.Join(toolchain, "local", "bin"))
	} else {
		host := filepath.Join("lib", "swift", "host")
		args = append(args, "-in-process-plugin-server-path", filepath.Join(toolchain, host, "libSwiftInProcPluginServer.so"),
			"-plugin-path", filepath.Join(toolchain, host, "plugins"), "-plugin-path", filepath.Join(toolchain, "local", host, "plugins"))
	}
	return args
}

// runtimeLibrary are the options the driver ends a Windows frontend's common
// arguments with, which choose the C runtime. It gives them to every job but
// the separate emission of a module.
func (in invocation) runtimeLibrary() []string {
	if !strings.Contains(in.given["-target"], "windows") {
		return nil
	}
	return []string{"-autolink-library", "oldnames", "-autolink-library", "msvcrt", "-Xcc", "-D_MT", "-Xcc", "-D_DLL"}
}

// lower turns one of a library's driver actions into the frontend actions
// that write the same products. The object's compile keeps the driver
// action's name, which later actions wait for. The driver on Linux also
// wraps a separately emitted module into an object, which the build discards
// and no action here writes.
func lower(action task.Action) ([]task.Action, error) {
	in, err := readInvocation(action.Command.Args)
	if err != nil {
		return nil, fmt.Errorf("%s: %w", action.Name, err)
	}
	frontend := func(name string, after []string, args ...[]string) task.Action {
		lowered := action
		lowered.Name, lowered.After = name, after
		lowered.Command.Path = filepath.Join(filepath.Dir(action.Command.Path), "swift-frontend"+filepath.Ext(action.Command.Path))
		lowered.Command.Args = slices.Concat(append([][]string{{"-frontend"}}, args...)...)
		return lowered
	}
	output := []string{"-parse-as-library", "-o", in.given["-o"]}
	if in.has("-emit-imported-modules") {
		return []task.Action{frontend(action.Name, action.After,
			[]string{"-emit-imported-modules"}, in.sources, in.common(action.Command, false), in.runtimeLibrary(), output)}, nil
	}
	if !in.has("-c") || !in.has("-wmo") || !in.has("-emit-module-path") || !in.has("-avoid-emit-module-source-info") {
		return nil, fmt.Errorf("%s: only a whole module compile that emits its module has a qualified lowering", action.Name)
	}
	module := in.given["-emit-module-path"]
	stem := strings.TrimSuffix(module, filepath.Ext(module))
	emitted := []string{"-emit-module-doc-path", stem + ".swiftdoc"}
	for _, option := range interfaces {
		if !in.has(option) {
			return nil, fmt.Errorf("%s: a module without %s has no qualified lowering", action.Name, option)
		}
		emitted = append(emitted, option, in.given[option])
	}
	descriptor := []string{"-emit-abi-descriptor-path", stem + ".abi.json"}
	common := in.common(action.Command, true)
	base := strings.TrimSuffix(action.Name, ".compile")
	emitter := action.Name
	var actions []task.Action
	if in.has("-no-emit-module-separately-wmo") {
		actions = append(actions, frontend(action.Name, action.After,
			[]string{"-c"}, in.sources, []string{"-emit-module-path", module}, emitted, descriptor, common, in.runtimeLibrary(), output))
	} else {
		emitter = base + ".module"
		actions = append(actions,
			frontend(action.Name, action.After, []string{"-c"}, in.sources, common, in.runtimeLibrary(), output),
			frontend(emitter, action.After,
				[]string{"-emit-module", "-experimental-skip-non-inlinable-function-bodies-without-types"}, in.sources, common,
				emitted, []string{"-parse-as-library", "-o", module}, descriptor))
	}
	if in.has("-no-verify-emitted-module-interface") {
		return actions, nil
	}
	for i, option := range interfaces {
		check := append(in.common(action.Command, false), in.runtimeLibrary()...)
		if option == "-emit-package-module-interface-path" {
			check = append(check, "-downgrade-typecheck-interface-error")
		}
		actions = append(actions, frontend(base+".interface."+[]string{"public", "private", "package"}[i], []string{emitter},
			[]string{"-typecheck-module-from-interface", in.given[option]}, check))
	}
	return actions, nil
}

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

func TestLoweringRejectsWhatItDoesNotKnow(t *testing.T) {
	library := []string{"-c", "-wmo", "-parse-as-library", "-module-name", "Probe", "-emit-module-path", "Probe.swiftmodule",
		"-avoid-emit-module-source-info", "-o", "Probe.o", "-emit-module-interface-path", "Probe.swiftinterface",
		"-emit-private-module-interface-path", "Probe.private.swiftinterface", "-emit-package-module-interface-path", "Probe.package.swiftinterface"}
	compile := func(args ...string) ([]task.Action, error) {
		return lower(task.Action{Name: "framework.Probe.compile", Command: process.Command{Path: filepath.Join("usr", "bin", "swiftc"), Args: args}})
	}
	names := func(actions []task.Action) (names []string) {
		for _, action := range actions {
			names = append(names, strings.TrimPrefix(action.Name, "framework.Probe."))
		}
		return names
	}
	for _, test := range []struct {
		args, want []string
	}{
		{nil, []string{"compile", "module", "interface.public", "interface.private", "interface.package"}},
		{[]string{"-no-emit-module-separately-wmo"}, []string{"compile", "interface.public", "interface.private", "interface.package"}},
		{[]string{"-no-emit-module-separately-wmo", "-no-verify-emitted-module-interface"}, []string{"compile"}},
	} {
		actions, err := compile(slices.Concat(library, test.args, []string{"Probe.swift"})...)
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
		{"-sanitize=address", "Probe.swift"}, {"-static-stdlib", "Probe.swift"}, {"Probe.swift", "-swift-version"},
		{"Probe.c"}, {},
	} {
		if actions, err := compile(slices.Concat(library, args)...); err == nil {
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
