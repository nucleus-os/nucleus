package framework

import (
	"fmt"
	"path/filepath"
	"runtime"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// frontendRoles are the roles whose own libraries compile through the
// compiler's frontends, each a named action of the task, with no driver
// between them and the scheduler. On Windows the driver can stop making
// progress once its frontends have ended. macOS, the libraries a role builds
// for another platform, and every program compile through the driver.
var frontendRoles = []string{role.Linux, role.Windows}

// place is where the driver puts an option among its frontend's arguments.
// An interface records the frontend's options in the order they arrive, so
// the order is part of the output.
type place int

const (
	driverOnly place = iota
	targetPlace
	interopPlace
	sdkPlace
	searchPlace
	cachePlace
	evolutionPlace
	testingPlace
	debugPlace
	identityPlace
	diagnosticPlace
	sanitizerPlace
	linkagePlace
	languagePlace
	optimizationPlace
	definePlace
	prefixPlace
	frontendPlace
	featurePlace
	safetyPlace
	pluginPlace
	resourcePlace
	runtimePlace
	directoryPlace
	importerPlace
	verificationPlace
	modulePlace
	places
)

// driverOptions are the options a library's compile gives the driver, with
// how many values each takes. One that is not here has no qualified
// lowering, and lower rejects the command that carries it.
var driverOptions = map[string]struct {
	place  place
	values int
}{
	"-c":                                  {driverOnly, 0},
	"-wmo":                                {driverOnly, 0},
	"-o":                                  {driverOnly, 1},
	"-parse-as-library":                   {driverOnly, 0},
	"-use-ld=lld":                         {driverOnly, 0},
	"-avoid-emit-module-source-info":      {driverOnly, 0},
	"-no-emit-module-separately-wmo":      {driverOnly, 0},
	"-emit-imported-modules":              {driverOnly, 0},
	"-cross-module-optimization":          {driverOnly, 0},
	"-emit-module-path":                   {driverOnly, 1},
	"-emit-module-interface-path":         {driverOnly, 1},
	"-emit-private-module-interface-path": {driverOnly, 1},
	"-emit-package-module-interface-path": {driverOnly, 1},
	"-target":                             {targetPlace, 1},
	"-cxx-interoperability-mode=default":  {interopPlace, 0},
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
	"-suppress-warnings":                  {diagnosticPlace, 0},
	"-sanitize=address":                   {sanitizerPlace, 0},
	"-sanitize=thread":                    {sanitizerPlace, 0},
	"-static":                             {linkagePlace, 0},
	"-swift-version":                      {languagePlace, 1},
	"-O":                                  {optimizationPlace, 0},
	"-Onone":                              {optimizationPlace, 0},
	"-lto=llvm-thin":                      {optimizationPlace, 0},
	"-lto=llvm-full":                      {optimizationPlace, 0},
	"-DDEBUG":                             {definePlace, 0},
	"-D":                                  {definePlace, 1},
	"-debug-prefix-map":                   {prefixPlace, 1},
	"-Xfrontend":                          {frontendPlace, 1},
	"-enable-upcoming-feature":            {featurePlace, 1},
	"-enable-experimental-feature":        {featurePlace, 1},
	"-strict-memory-safety":               {safetyPlace, 0},
	"-load-plugin-library":                {pluginPlace, 1},
	"-plugin-path":                        {pluginPlace, 1},
	"-resource-dir":                       {resourcePlace, 1},
	"-static-stdlib":                      {runtimePlace, 0},
	"-file-compilation-dir":               {directoryPlace, 1},
	"-Xcc":                                {importerPlace, 1},
	"-no-verify-emitted-module-interface": {verificationPlace, 0},
	"-module-name":                        {modulePlace, 1},
	"-package-name":                       {modulePlace, 1},
}

// interfaceOptions name a module's interfaces, in the order the driver
// emits and checks them, with what each check's action is called.
var interfaceOptions = []struct{ option, check string }{
	{"-emit-module-interface-path", "public"},
	{"-emit-private-module-interface-path", "private"},
	{"-emit-package-module-interface-path", "package"},
}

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
				return in, fmt.Errorf("the input %s is no Swift source", arg)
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
		case arg == "-DDEBUG":
			in.placed[option.place] = append(in.placed[option.place], "-D", "DEBUG")
		case arg == "-static-stdlib":
			in.placed[option.place] = append(in.placed[option.place], "-use-static-resource-dir")
		default:
			in.placed[option.place] = append(append(in.placed[option.place], arg), values...)
		}
	}
	if len(in.sources) == 0 {
		return in, fmt.Errorf("the command names no source")
	}
	if !in.has("-parse-as-library") {
		return in, fmt.Errorf("only a library's compile has a qualified lowering")
	}
	return in, nil
}

func (in invocation) windows() bool { return strings.Contains(in.given["-target"], "windows") }

// resilient reports whether the library's clients survive its changes. Only
// such a library has an ABI to describe.
func (in invocation) resilient() bool { return in.has("-enable-library-evolution") }

// combined reports whether one frontend writes the object and the module.
// The driver combines them for an optimized library that is not resilient,
// whose module carries bodies the optimizer prepared for its clients.
func (in invocation) combined() bool {
	return in.has("-no-emit-module-separately-wmo") || in.has("-O") && !in.resilient()
}

// common are the arguments every frontend of the command takes: the given
// options where the driver places them, and what the driver adds of its own.
func (in invocation) common(command process.Command, verification bool) []string {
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
			if !in.windows() {
				args = append(args, "-debug-info-format=dwarf")
			}
			args = append(args, "-dwarf-version=4")
		case safetyPlace:
			if !in.resilient() {
				args = append(args, "-empty-abi-descriptor")
			}
		case runtimePlace:
			if in.has("-Onone") {
				args = append(args, "-enable-anonymous-context-mangled-names")
			}
		case directoryPlace:
			if len(in.placed[at]) == 0 {
				args = append(args, "-file-compilation-dir", command.Dir)
			}
		case importerPlace:
			args = append(args, "-no-auto-bridging-header-chaining")
		}
	}
	// The macro plugins are the host's, whatever the target.
	if runtime.GOOS == "windows" {
		return append(args, "-in-process-plugin-server-path", filepath.Join(toolchain, "bin", "SwiftInProcPluginServer.dll"),
			"-plugin-path", filepath.Join(toolchain, "bin"), "-plugin-path", filepath.Join(toolchain, "local", "bin"))
	}
	host := filepath.Join("lib", "swift", "host")
	return append(args, "-in-process-plugin-server-path", filepath.Join(toolchain, host, "libSwiftInProcPluginServer.so"),
		"-plugin-path", filepath.Join(toolchain, host, "plugins"), "-plugin-path", filepath.Join(toolchain, "local", host, "plugins"))
}

// runtimeLibrary are the options the driver ends a Windows frontend's common
// arguments with, which choose the C runtime. It gives them to every job but
// the separate emission of a module.
func (in invocation) runtimeLibrary() []string {
	if !in.windows() {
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
	switch {
	case in.has("-cross-module-optimization"):
		output = append(output, "-cross-module-optimization")
	case in.has("-O") && !in.resilient():
		output = append([]string{"-enable-default-cmo"}, output...)
	}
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
	// A third-party module has no interface, and every other has all three.
	printed := 0
	for _, printing := range interfaceOptions {
		if in.has(printing.option) {
			printed++
			emitted = append(emitted, printing.option, in.given[printing.option])
		}
	}
	if printed != 0 && printed != len(interfaceOptions) {
		return nil, fmt.Errorf("%s: a module with some of its interfaces has no qualified lowering", action.Name)
	}
	var descriptor []string
	if in.resilient() {
		descriptor = []string{"-emit-abi-descriptor-path", stem + ".abi.json"}
	}
	common := in.common(action.Command, true)
	base := strings.TrimSuffix(action.Name, ".compile")
	emitter := action.Name
	object := []string{"-c"}
	if in.has("-lto=llvm-thin") || in.has("-lto=llvm-full") {
		object = []string{"-emit-bc"}
	}
	var actions []task.Action
	if in.combined() {
		actions = append(actions, frontend(action.Name, action.After,
			object, in.sources, []string{"-emit-module-path", module}, emitted, descriptor, common, in.runtimeLibrary(), output))
	} else {
		emitter = base + ".module"
		actions = append(actions,
			frontend(action.Name, action.After, object, in.sources, common, in.runtimeLibrary(), output),
			frontend(emitter, action.After,
				[]string{"-emit-module", "-experimental-skip-non-inlinable-function-bodies-without-types"}, in.sources, common,
				emitted, []string{"-parse-as-library", "-o", module}, descriptor))
	}
	if printed == 0 || in.has("-no-verify-emitted-module-interface") {
		return actions, nil
	}
	for _, printing := range interfaceOptions {
		check := append(in.common(action.Command, false), in.runtimeLibrary()...)
		if printing.check == "package" {
			// The driver warns where a package interface does not reload.
			check = append(check, "-downgrade-typecheck-interface-error")
		}
		actions = append(actions, frontend(base+".interface."+printing.check, []string{emitter},
			[]string{"-typecheck-module-from-interface", in.given[printing.option]}, check))
	}
	return actions, nil
}
