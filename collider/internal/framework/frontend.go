package framework

import (
	"cmp"
	"fmt"
	"path"
	"slices"
	"strconv"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/compile"
)

// starts is what a driver command of task runs as: the compiler's frontends,
// each a command of the plan, with no driver between them and the scheduler.
// On Windows the driver can stop making progress once its frontends have
// ended. Only the comparison replaces it, to keep the driver's own command.
var starts = lower

// The commands of a plan. A compile's first writes the object, and so do any
// batches after it.
const (
	compileCommand   = "compile"
	moduleCommand    = "module"
	wrapCommand      = "modulewrap"
	interfaceCommand = "interface"
)

// planSwift gives plan the commands that args, the driver's for the plan's
// sources, start. A program names in objects what each source compiles to.
//
// The real compile comes first so an invalid source keeps its own
// diagnostics. The scan that follows uses the same source list (including
// generated files), search paths, SDK and feature settings.
// emit-imported-modules reports explicit active imports, including scoped and
// attributed forms. Unlike a loaded-module trace it excludes implicit and
// overlay imports.
func (c compilation) planSwift(plan *compile.Plan, chain toolchain, args, objects []string) error {
	drivers := []compile.Command{{Name: compileCommand, Path: chain.swiftc, Args: append(slices.Clone(args), compile.Sources)}}
	if plan.Evidence {
		drivers = append(drivers, compile.Command{
			Name: compile.Scan, After: []string{compileCommand}, Path: chain.swiftc,
			Args: importArguments(args, []string{compile.Sources}, compile.Task+"/"+compile.ImportsFile),
		})
	}
	for _, driver := range drivers {
		commands, err := starts(plan.Task, driver, objects)
		if err != nil {
			return fmt.Errorf("%s.%s: %w", plan.Task, driver.Name, err)
		}
		plan.Commands = append(plan.Commands, commands...)
	}
	return nil
}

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
	"-disable-cmo":                        {driverOnly, 0},
	"-enable-batch-mode":                  {driverOnly, 0},
	"-driver-batch-count":                 {driverOnly, 1},
	"-emit-module-path":                   {driverOnly, 1},
	"-emit-module-interface-path":         {driverOnly, 1},
	"-emit-private-module-interface-path": {driverOnly, 1},
	"-emit-package-module-interface-path": {driverOnly, 1},
	"-emit-clang-header-path":             {driverOnly, 1},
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
	placed [places][]string
	given  map[string]string
}

func (in invocation) has(option string) bool {
	_, given := in.given[option]
	return given
}

func readInvocation(args []string) (invocation, error) {
	in, sources := invocation{given: map[string]string{}}, false
	for i := 0; i < len(args); i++ {
		arg := args[i]
		switch {
		case arg == compile.Sources:
			sources = true
			continue
		case slices.Contains(swiftLists.arguments(), arg):
			// Options of the Clang that Swift imports with.
			in.placed[importerPlace] = append(in.placed[importerPlace], arg)
			continue
		case !strings.HasPrefix(arg, "-"):
			return in, fmt.Errorf("the input %s is none of the plan's sources", arg)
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
	if !sources {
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

// shares reports whether the module carries bodies the optimizer prepared
// for its clients, as an optimized library's does unless it is resilient or
// declines.
func (in invocation) shares() bool {
	return in.has("-O") && !in.resilient() && !in.has("-disable-cmo")
}

// combined reports whether one frontend writes the object and the module.
// The driver combines them for a library that shares its bodies.
func (in invocation) combined() bool {
	return in.has("-no-emit-module-separately-wmo") || in.shares()
}

// common are the arguments every frontend of the command takes: the given
// options where the driver at driver places them, and what it adds of its own.
func (in invocation) common(driver string, verification bool) []string {
	toolchain := path.Dir(path.Dir(driver))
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
				args = append(args, "-new-driver-path", path.Join(toolchain, "bin", "swift-driver"))
			}
		case modulePlace:
			if in.apple() {
				sdk := strings.TrimSuffix(path.Base(in.given["-sdk"]), ".sdk")
				name, version := "macosx", strings.TrimPrefix(sdk, "MacOSX")
				if sdk == "iPhoneOS" || sdk == "iPhoneSimulator" {
					name = strings.ToLower(sdk)
					version = "@{" + name + "-sdk-version}"
				}
				args = append(args, "-disable-clang-spi", "-target-sdk-version", version, "-target-sdk-name", name+version)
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
				args = append(args, "-file-compilation-dir", compile.Checkout)
			}
		case importerPlace:
			args = append(args, "-no-auto-bridging-header-chaining")
		}
	}
	// The macro plugins are the host's, whatever the target.
	if path.Ext(driver) == ".exe" {
		return append(args, "-in-process-plugin-server-path", path.Join(toolchain, "bin", "SwiftInProcPluginServer.dll"),
			"-plugin-path", path.Join(toolchain, "bin"), "-plugin-path", path.Join(toolchain, "local", "bin"))
	}
	host, server := path.Join("lib", "swift", "host"), "libSwiftInProcPluginServer.so"
	if in.apple() {
		// The platform beside the SDK has macros of its own, which its own
		// server runs.
		platform := path.Join(path.Dir(path.Dir(in.given["-sdk"])), "usr")
		for _, plugins := range []string{path.Join(platform, host, "plugins"), path.Join(platform, "local", host, "plugins")} {
			args = append(args, "-external-plugin-path", plugins+"#"+path.Join(platform, "bin", "swift-plugin-server"))
		}
		server = "libSwiftInProcPluginServer.dylib"
	}
	return append(args, "-in-process-plugin-server-path", path.Join(toolchain, host, server),
		"-plugin-path", path.Join(toolchain, host, "plugins"), "-plugin-path", path.Join(toolchain, "local", host, "plugins"))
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
	if in.shares() && !in.has("-cross-module-optimization") {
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

// starter makes one frontend command of a lowering.
type starter func(name string, after []string, args ...[]string) compile.Command

// separate are the frontends that compile each source into its own of
// objects, with the common arguments. Batch mode shares the sources out among
// a fixed count of frontends, in order, the first ones taking the remainder.
// Without it each source has its own frontend.
func (in invocation) separate(driver compile.Command, objects, common []string, frontend starter) ([]compile.Command, error) {
	count := len(objects)
	if in.has("-enable-batch-mode") {
		batches, err := strconv.Atoi(in.given["-driver-batch-count"])
		if err != nil || batches < 1 {
			return nil, fmt.Errorf("only a fixed count of batches has a qualified lowering")
		}
		count = min(count, batches)
	}
	var commands []compile.Command
	for part, first := 0, 0; part < count; part++ {
		last := first + len(objects)/count
		if part < len(objects)%count {
			last++
		}
		name := driver.Name
		if part > 0 {
			name += "." + strconv.Itoa(part)
		}
		commands = append(commands, frontend(name, driver.After, []string{in.objectMode()}, []string{compile.Primary(first, last)},
			common, in.runtimeLibrary(), in.output(objects[first:last]...)))
		first = last
	}
	return commands, nil
}

// lowerProgram lowers the compile of a program's or a test suite's sources,
// each into its own of objects. The module serves the debugger alone. Off
// macOS it links as an object that holds it.
func (in invocation) lowerProgram(driver compile.Command, objects []string, frontend starter) ([]compile.Command, error) {
	common := in.common(driver.Path, false)
	commands, err := in.separate(driver, objects, common, frontend)
	if err != nil {
		return nil, err
	}
	module := in.given["-emit-module-path"]
	stem := strings.TrimSuffix(module, path.Ext(module))
	emitted := []string{"-emit-module-doc-path", stem + ".swiftdoc"}
	if in.has("-parse-as-library") {
		emitted = append(emitted, "-parse-as-library")
	}
	emit := frontend(moduleCommand, driver.After,
		[]string{"-emit-module", "-experimental-skip-non-inlinable-function-bodies-without-types", compile.Sources}, common,
		emitted, []string{"-o", module})
	if in.apple() {
		// The driver wraps no module on macOS.
		emit.Args = append(emit.Args, "-emit-abi-descriptor-path", stem+".abi.json")
		return append(commands, emit), nil
	}
	wrap := frontend(wrapCommand, []string{moduleCommand})
	wrap.Args = []string{"-modulewrap", module, "-target", in.target(), "-o", stem + ".o"}
	return append(commands, emit, wrap), nil
}

// lower turns one of a compile's driver commands into the frontend commands
// that write the same products. The object's compile keeps the driver
// command's name, which later ones wait for. The driver on Linux also
// wraps a library's separately emitted module into an object, which the
// build discards and no command here writes.
func lower(_ string, driver compile.Command, objects []string) ([]compile.Command, error) {
	in, err := readInvocation(driver.Args)
	if err != nil {
		return nil, err
	}
	frontend := func(name string, after []string, args ...[]string) compile.Command {
		return compile.Command{
			Name: name, After: after, Path: path.Join(path.Dir(driver.Path), "swift-frontend"+path.Ext(driver.Path)),
			Args: slices.Concat(append([][]string{{"-frontend"}}, args...)...),
		}
	}
	output := in.output(in.given["-o"])
	if in.has("-emit-imported-modules") {
		return []compile.Command{frontend(driver.Name, driver.After,
			[]string{"-emit-imported-modules", compile.Sources}, in.common(driver.Path, false), in.runtimeLibrary(), output)}, nil
	}
	if !in.has("-c") || !in.has("-emit-module-path") || !in.has("-avoid-emit-module-source-info") {
		return nil, fmt.Errorf("only a compile that emits its module has a qualified lowering")
	}
	if in.has("-wmo") == (len(objects) > 0) {
		return nil, fmt.Errorf("only a whole module's one object or an object for each source has a qualified lowering")
	}
	module := in.given["-emit-module-path"]
	stem := strings.TrimSuffix(module, path.Ext(module))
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
		return nil, fmt.Errorf("a module with some of its interfaces has no qualified lowering")
	}
	if len(objects) > 0 && printed == 0 {
		if in.has("-emit-clang-header-path") {
			return nil, fmt.Errorf("a program's C++ header has no qualified lowering")
		}
		return in.lowerProgram(driver, objects, frontend)
	}
	// The frontend that writes the module writes its C++ header, after the
	// interfaces.
	if in.has("-emit-clang-header-path") {
		emitted = append(emitted, "-emit-objc-header-path", in.given["-emit-clang-header-path"])
	}
	if !in.has("-parse-as-library") || len(objects) > 0 && in.combined() {
		return nil, fmt.Errorf("a library with a main file, or whose separate objects are optimized, has no qualified lowering")
	}
	var descriptor []string
	if in.described() {
		descriptor = []string{"-emit-abi-descriptor-path", stem + ".abi.json"}
	}
	common := in.common(driver.Path, true)
	emitter := driver.Name
	object := []string{in.objectMode(), compile.Sources}
	var commands []compile.Command
	if in.combined() {
		commands = append(commands, frontend(driver.Name, driver.After,
			object, []string{"-emit-module-path", module}, emitted, descriptor, common, in.runtimeLibrary(), output))
	} else {
		emitter = moduleCommand
		if len(objects) > 0 {
			if commands, err = in.separate(driver, objects, common, frontend); err != nil {
				return nil, err
			}
		} else {
			commands = append(commands, frontend(driver.Name, driver.After, object, common, in.runtimeLibrary(), output))
		}
		commands = append(commands, frontend(emitter, driver.After,
			[]string{"-emit-module", "-experimental-skip-non-inlinable-function-bodies-without-types", compile.Sources}, common,
			emitted, []string{"-parse-as-library", "-o", module}, descriptor))
	}
	if printed == 0 || in.has("-no-verify-emitted-module-interface") {
		return commands, nil
	}
	for _, printing := range interfaceOptions {
		check := append(in.common(driver.Path, false), in.runtimeLibrary()...)
		if printing.check == "package" {
			// The driver warns where a package interface does not reload.
			check = append(check, "-downgrade-typecheck-interface-error")
		}
		commands = append(commands, frontend(interfaceCommand+"."+printing.check, []string{emitter},
			[]string{"-typecheck-module-from-interface", in.given[printing.option]}, check))
	}
	return commands, nil
}
