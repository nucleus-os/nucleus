package framework

import (
	"cmp"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strconv"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// frontendRoles are the roles whose libraries compile through the
// compiler's frontends, each a named action of the task, with no driver
// between them and the scheduler. The programs and test suites Linux and
// macOS build do too, those Linux builds for Windows among them. On Windows
// the driver can stop making progress once its frontends have ended. The
// programs a Windows host builds compile through it still.
var frontendRoles = []string{role.Linux, role.MacOS, role.Windows}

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
	frameworkPlace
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
	confinementPlace
	resourcePlace
	runtimePlace
	directoryPlace
	generationPlace
	importerPlace
	verificationPlace
	modulePlace
	places
)

// driverOptions are the options a compile gives the driver, with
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
	"-enable-batch-mode":                  {driverOnly, 0},
	"-driver-batch-count":                 {driverOnly, 1},
	"-output-file-map":                    {driverOnly, 1},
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
	"-F":                                  {frameworkPlace, 1},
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
	"-disable-sandbox":                    {confinementPlace, 0},
	"-resource-dir":                       {resourcePlace, 1},
	"-static-stdlib":                      {runtimePlace, 0},
	"-file-compilation-dir":               {directoryPlace, 1},
	"-Xllvm":                              {generationPlace, 1},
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
	return in, nil
}

func (in invocation) windows() bool { return strings.Contains(in.given["-target"], "windows") }

func (in invocation) apple() bool { return strings.Contains(in.given["-target"], "-apple-") }

// described reports whether the driver has the compiler write an ABI
// descriptor, which on macOS it does for a module that has no ABI too.
func (in invocation) described() bool { return in.resilient() || in.apple() }

// target is the triple the command compiles for. The driver on Linux names
// its host's where the command names none.
func (in invocation) target() string {
	return cmp.Or(in.given["-target"], "x86_64-unknown-linux-gnu")
}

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
				args = append(args, "-target", in.target())
			}
			if !in.apple() {
				args = append(args, "-disable-objc-interop")
				break
			}
			args = append(args, "-Xllvm", "-aarch64-use-tbi", "-enable-objc-interop")
			if len(in.placed[sanitizerPlace]) == 0 {
				args = append(args, "-stack-check")
			}
		case prefixPlace:
			if in.apple() {
				args = append(args, "-new-driver-path", filepath.Join(toolchain, "bin", "swift-driver"))
			}
		case modulePlace:
			if in.apple() {
				// Collider names the SDK by its version, MacOSX27.3.sdk.
				version := strings.TrimSuffix(strings.TrimPrefix(filepath.Base(in.given["-sdk"]), "MacOSX"), ".sdk")
				args = append(args, "-disable-clang-spi", "-target-sdk-version", version, "-target-sdk-name", "macosx"+version)
			}
		case cachePlace:
			args = append(args, "-no-color-diagnostics", "-Xcc", "-fno-color-diagnostics")
		case debugPlace:
			if !in.windows() {
				args = append(args, "-debug-info-format=dwarf")
			}
			if in.apple() {
				args = append(args, "-dwarf-version=5")
			} else {
				args = append(args, "-dwarf-version=4")
			}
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
	host, server := filepath.Join("lib", "swift", "host"), "libSwiftInProcPluginServer.so"
	if in.apple() {
		// The platform beside the SDK has macros of its own, which its own
		// server runs.
		platform := filepath.Join(filepath.Dir(filepath.Dir(in.given["-sdk"])), "usr")
		for _, plugins := range []string{filepath.Join(platform, host, "plugins"), filepath.Join(platform, "local", host, "plugins")} {
			args = append(args, "-external-plugin-path", plugins+"#"+filepath.Join(platform, "bin", "swift-plugin-server"))
		}
		server = "libSwiftInProcPluginServer.dylib"
	}
	return append(args, "-in-process-plugin-server-path", filepath.Join(toolchain, host, server),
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

// output are the arguments that end a frontend which writes objects or scans
// imports, with a path for each output.
func (in invocation) output(paths ...string) []string {
	var args []string
	if in.has("-O") && !in.resilient() && !in.has("-cross-module-optimization") {
		args = append(args, "-enable-default-cmo")
	}
	if in.has("-parse-as-library") {
		args = append(args, "-parse-as-library")
	}
	for _, path := range paths {
		args = append(args, "-o", path)
	}
	if in.has("-cross-module-optimization") {
		args = append(args, "-cross-module-optimization")
	}
	return args
}

// objectMode is the frontend mode that writes an object, which is bitcode
// under link-time optimization.
func (in invocation) objectMode() string {
	if in.has("-lto=llvm-thin") || in.has("-lto=llvm-full") {
		return "-emit-bc"
	}
	return "-c"
}

// lowerProgram lowers the compile of a program's or a test suite's sources,
// each into an object of its own. Batch mode shares the sources out among a
// fixed count of frontends, in order, the first ones taking the remainder.
// Without it each source has its own frontend. The module serves the
// debugger alone. Off macOS it links as an object that holds it.
func (in invocation) lowerProgram(action task.Action, frontend func(string, []string, ...[]string) task.Action) ([]task.Action, error) {
	data, err := os.ReadFile(in.given["-output-file-map"])
	if err != nil {
		return nil, fmt.Errorf("%s: read the outputs to write: %w", action.Name, err)
	}
	var written map[string]map[string]string
	if err := json.Unmarshal(data, &written); err != nil {
		return nil, fmt.Errorf("%s: read the outputs to write: %w", action.Name, err)
	}
	mode, kind := in.objectMode(), "object"
	if mode == "-emit-bc" {
		kind = "llvm-bc"
	}
	count := len(in.sources)
	if in.has("-enable-batch-mode") {
		batches, err := strconv.Atoi(in.given["-driver-batch-count"])
		if err != nil || batches < 1 {
			return nil, fmt.Errorf("%s: only a fixed count of batches has a qualified lowering", action.Name)
		}
		count = min(count, batches)
	}
	common := in.common(action.Command, false)
	var actions []task.Action
	for part, first := 0, 0; part < count; part++ {
		last := first + len(in.sources)/count
		if part < len(in.sources)%count {
			last++
		}
		var inputs, objects []string
		for i, source := range in.sources {
			if first <= i && i < last {
				object := written[source][kind]
				if object == "" {
					return nil, fmt.Errorf("%s: no %s is named for %s", action.Name, kind, source)
				}
				inputs, objects = append(inputs, "-primary-file"), append(objects, object)
			}
			inputs = append(inputs, source)
		}
		name := action.Name
		if part > 0 {
			name += "." + strconv.Itoa(part)
		}
		actions = append(actions, frontend(name, action.After, []string{mode}, inputs, common, in.runtimeLibrary(), in.output(objects...)))
		first = last
	}
	module := in.given["-emit-module-path"]
	stem := strings.TrimSuffix(module, filepath.Ext(module))
	base := strings.TrimSuffix(action.Name, ".compile")
	emitted := []string{"-emit-module-doc-path", stem + ".swiftdoc"}
	if in.has("-parse-as-library") {
		emitted = append(emitted, "-parse-as-library")
	}
	emit := frontend(base+".module", action.After,
		[]string{"-emit-module", "-experimental-skip-non-inlinable-function-bodies-without-types"}, in.sources, common,
		emitted, []string{"-o", module})
	if in.apple() {
		// The driver wraps no module on macOS.
		emit.Command.Args = append(emit.Command.Args, "-emit-abi-descriptor-path", stem+".abi.json")
		return append(actions, emit), nil
	}
	wrap := frontend(base+".modulewrap", []string{emit.Name})
	wrap.Command.Args = []string{"-modulewrap", module, "-target", in.target(), "-o", stem + ".o"}
	return append(actions, emit, wrap), nil
}

// lower turns one of a compile's driver actions into the frontend actions
// that write the same products. The object's compile keeps the driver
// action's name, which later actions wait for. The driver on Linux also
// wraps a library's separately emitted module into an object, which the
// build discards and no action here writes.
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
	output := in.output(in.given["-o"])
	if in.has("-emit-imported-modules") {
		return []task.Action{frontend(action.Name, action.After,
			[]string{"-emit-imported-modules"}, in.sources, in.common(action.Command, false), in.runtimeLibrary(), output)}, nil
	}
	if !in.has("-c") || !in.has("-emit-module-path") || !in.has("-avoid-emit-module-source-info") {
		return nil, fmt.Errorf("%s: only a compile that emits its module has a qualified lowering", action.Name)
	}
	if in.has("-output-file-map") && !in.has("-wmo") {
		return in.lowerProgram(action, frontend)
	}
	if !in.has("-wmo") || !in.has("-parse-as-library") {
		return nil, fmt.Errorf("%s: only a library's whole module or a program's separate objects have a qualified lowering", action.Name)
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
	if in.described() {
		descriptor = []string{"-emit-abi-descriptor-path", stem + ".abi.json"}
	}
	common := in.common(action.Command, true)
	base := strings.TrimSuffix(action.Name, ".compile")
	emitter := action.Name
	object := []string{in.objectMode()}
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
