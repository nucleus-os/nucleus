package framework

import (
	"context"
	"encoding/json"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/skiainclude"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/framework"

// Configuration is how modules compile: optimization, instrumentation, and
// the CI group whose job builds them.
type Configuration struct {
	Name  string
	Swift []string
	C     []string
	// Sanitizer is the sanitizer the configuration instruments with.
	Sanitizer string
	Group     string
}

// The configurations. Every one compiles for testing, since tests and the
// sanitizer workloads import their modules @testable. Release is the one
// tests, benchmarks, editors, and the development runtime build in, and the
// one CI publishes; Debug compiles without optimization for a developer
// stepping through code, only on request and never published.
var (
	Release   = Configuration{Name: "release", Swift: []string{"-O"}, C: []string{"-Os"}, Group: "tests"}
	Debug     = Configuration{Name: "debug", Swift: []string{"-Onone", "-DDEBUG"}, C: []string{"-O0", "-DDEBUG=1"}, Group: "tests"}
	Address   = sanitized("address")
	Thread    = sanitized("thread")
	Undefined = sanitized("undefined")
)

// Sanitized are the sanitizer configurations.
var Sanitized = []Configuration{Address, Thread, Undefined}

// Traced compiles the Tracy client in, so a profiler can connect.
func (configuration Configuration) Traced() Configuration {
	configuration.Name += "-tracy"
	configuration.Swift = append(slices.Clone(configuration.Swift), "-Xcc", "-DTRACY_ENABLE")
	configuration.C = append(slices.Clone(configuration.C), "-DTRACY_ENABLE")
	configuration.Group = "runtime"
	return configuration
}

func sanitized(sanitizer string) Configuration {
	return Configuration{
		Name: sanitizer, Swift: []string{"-Onone", "-DDEBUG"}, C: []string{"-O0", "-DDEBUG=1"},
		Sanitizer: sanitizer, Group: "sanitize-" + sanitizer,
	}
}

// Build declares the tasks that build modules in one configuration on one
// role.
type Build struct {
	Graph         Graph
	Configuration Configuration
	Role          string
	// Skia is the Skia prebuilt's producer on the role.
	Skia string
	// Tools are the role's declarations every build reads.
	Tools []string
}

func (build Build) platform() Platform {
	if build.Role == role.MacOS {
		return MacOS
	}
	return Linux
}

func (build Build) suffix() string { return "." + build.Configuration.Name + "." + build.Role }

// CompileTask names a module's compile.
func (build Build) CompileTask(module string) string { return "framework." + module + build.suffix() }

// LinkTask names a unit's link.
func (build Build) LinkTask(unit string) string {
	return "framework." + unit + ".library" + build.suffix()
}

// ProductTask names an executable's or test runner's build.
func (build Build) ProductTask(module string) string { return "framework." + module + build.suffix() }

// PackageTask names a third-party package's sources.
func PackageTask(name string) string { return "package." + name }

// Tasks declares the tasks that build roots and everything they import.
func (build Build) Tasks(roots []string) []task.Task {
	// Compiles, then links, then products: a unit links once all its
	// members compiled, and test runners copy the executables they launch.
	var tasks, executables, suites []task.Task
	units := map[string]bool{}
	for _, name := range build.closure(roots) {
		module := build.Graph.Module(name)
		switch module.Kind {
		case Executable:
			executables = append(executables, build.product(module))
		case TestSuite:
			suites = append(suites, build.product(module))
		default:
			tasks = append(tasks, build.compile(module))
			if module.Kind != SystemLibrary {
				units[build.Graph.unit(name)] = true
			}
		}
	}
	for _, module := range build.Graph.Modules {
		if unit := build.Graph.unit(module.Name); units[unit] {
			tasks = append(tasks, build.link(unit))
			delete(units, unit)
		}
	}
	return append(append(tasks, executables...), suites...)
}

// closure is roots and what they build against on the role: everything they
// import, but not what the executables among them import, since a module
// that depends on an executable only runs it.
func (build Build) closure(roots []string) []string {
	platform := build.platform()
	reached := map[string]bool{}
	var visit func(name string, descend bool)
	visit = func(name string, descend bool) {
		if reached[name] {
			return
		}
		reached[name] = true
		module := build.Graph.Module(name)
		if !descend {
			return
		}
		for _, imported := range build.Graph.imports(module, platform) {
			visit(imported, true)
		}
	}
	for _, root := range roots {
		visit(root, true)
	}
	var ordered []string
	for _, module := range build.Graph.Modules {
		if reached[module.Name] {
			ordered = append(ordered, module.Name)
		}
	}
	return ordered
}

// dependencies are what module compiles and links against: its imports'
// closure on the role, without itself and without executables or what
// only they import.
func (build Build) dependencies(module Module) []string {
	platform := build.platform()
	reached := map[string]bool{}
	var visit func(name string)
	visit = func(name string) {
		if reached[name] {
			return
		}
		imported := build.Graph.Module(name)
		if imported.Kind == Executable {
			return
		}
		reached[name] = true
		for _, next := range build.Graph.imports(imported, platform) {
			visit(next)
		}
	}
	for _, name := range build.Graph.imports(module, platform) {
		visit(name)
	}
	var ordered []string
	for _, candidate := range build.Graph.Modules {
		if reached[candidate.Name] && candidate.Name != module.Name {
			ordered = append(ordered, candidate.Name)
		}
	}
	return ordered
}

// executables are the executables a test suite runs from beside its runner.
func (build Build) executables(module Module) []string {
	var names []string
	for _, name := range build.Graph.imports(module, build.platform()) {
		if build.Graph.Module(name).Kind == Executable {
			names = append(names, name)
		}
	}
	return names
}

// units are the shared libraries the dependencies link into, lowest first.
func (build Build) units(dependencies []string) []string {
	var units []string
	for _, name := range dependencies {
		module := build.Graph.Module(name)
		if module.Kind != Library && module.Kind != CLibrary {
			continue
		}
		if unit := build.Graph.unit(name); !slices.Contains(units, unit) {
			units = append(units, unit)
		}
	}
	return units
}

func (build Build) tools() []string {
	if build.Role == role.MacOS {
		return []string{"xcode"}
	}
	return append([]string{"swift"}, build.Tools...)
}

func (build Build) usesSkia(names ...string) bool {
	return slices.ContainsFunc(names, func(name string) bool { return build.Graph.Module(name).Skia })
}

// needs are the producers a module's build reads.
func (build Build) needs(module Module, dependencies []string, skia bool) []string {
	var needs []string
	if module.Package != "" {
		needs = append(needs, PackageTask(module.Package))
	}
	for _, name := range dependencies {
		needs = append(needs, build.CompileTask(name))
	}
	if skia {
		needs = append(needs, build.Skia)
	}
	return needs
}

// declaration is what a module's key reads of its own declaration and the
// configuration.
func (build Build) arguments(module Module) ([]string, error) {
	declaration, err := json.Marshal(module)
	if err != nil {
		return nil, err
	}
	configuration, err := json.Marshal(build.Configuration)
	return []string{string(declaration), string(configuration)}, err
}

// sources returns a module's source inputs and the directory to read them
// from.
func (build Build) sources(ctx context.Context, env *task.Env, module Module) ([]identity.Source, map[string]string, error) {
	consumed := map[string]string{}
	if module.Package == "" {
		sources, err := identity.GitSources(ctx, env.Workspace, []string{module.Path})
		return sources, consumed, err
	}
	digest, err := env.Digest(PackageTask(module.Package), "tree")
	consumed["package"] = digest
	return nil, consumed, err
}

func (build Build) root(ctx context.Context, env *task.Env, module Module) (string, error) {
	if module.Package == "" {
		return filepath.Join(env.Workspace, module.Path), nil
	}
	tree, err := env.Tree(ctx, PackageTask(module.Package))
	return filepath.Join(tree, module.Path), err
}

// inputs are a build's key inputs: its declaration, its sources, and the
// digests of the dependency slots it reads.
func (build Build) inputs(ctx context.Context, env *task.Env, module Module, slots map[string]string, skia bool) (identity.Inputs, error) {
	sources, consumed, err := build.sources(ctx, env, module)
	if err != nil {
		return identity.Inputs{}, err
	}
	for producer, slot := range slots {
		if consumed[producer+"."+slot], err = env.Digest(producer, slot); err != nil {
			return identity.Inputs{}, err
		}
	}
	if skia {
		if consumed["skia"], err = env.Digest(build.Skia, "tree"); err != nil {
			return identity.Inputs{}, err
		}
	}
	arguments, err := build.arguments(module)
	return identity.Inputs{Arguments: arguments, Sources: sources, Consumed: consumed}, err
}

// interfaceSlots are the slots a compile against dependencies reads: a
// Nucleus framework's interface, a third-party module's binary module, and
// a C or system module's headers and module map.
func (build Build) interfaceSlots(dependencies []string) map[string]string {
	slots := map[string]string{}
	for _, name := range dependencies {
		slots[build.CompileTask(name)] = "interface"
	}
	return slots
}

// moduleSlots are what executables and test runners compile against:
// binary modules, which @testable imports need.
func (build Build) moduleSlots(dependencies []string) map[string]string {
	slots := map[string]string{}
	for _, name := range dependencies {
		if build.Graph.Module(name).Kind == Library {
			slots[build.CompileTask(name)] = "module"
		} else {
			slots[build.CompileTask(name)] = "interface"
		}
	}
	return slots
}

// search extracts each dependency's slot under directory and returns the
// search paths that reach them.
func search(ctx context.Context, env *task.Env, slots map[string]string, directory string) ([]string, error) {
	var paths []string
	for _, producer := range slices.Sorted(maps.Keys(slots)) {
		path, err := env.Fetch(ctx, producer, slots[producer])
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
		paths = append(paths, destination)
	}
	return paths, nil
}

// systemFlags are the system libraries' compiler or linker flags among
// names, from pkg-config on Linux.
func (build Build) systemFlags(ctx context.Context, chain toolchain, names []string, query string) ([]string, error) {
	if chain.platform != Linux {
		return nil, nil
	}
	var flags []string
	for _, name := range names {
		module := build.Graph.Module(name)
		if module.Kind != SystemLibrary || module.PkgConfig == "" {
			continue
		}
		found, err := chain.pkgConfig(ctx, module.PkgConfig, query)
		if err != nil {
			return nil, err
		}
		flags = append(flags, found...)
	}
	return flags, nil
}

func settings(values []Setting, platform Platform) []string {
	var flags []string
	for _, setting := range values {
		if on(setting.Platforms, platform) {
			flags = append(flags, setting.Values...)
		}
	}
	return flags
}

// swiftFlags are the flags module's Swift compiles with.
func (build Build) swiftFlags(module Module, chain toolchain, workspace string) []string {
	flags := []string{"-swift-version", "6", "-g", "-debug-prefix-map", workspace + "=.", "-enable-testing"}
	flags = append(flags, build.Configuration.Swift...)
	// UBSan instruments C and C++; Swift checks its own undefined behavior
	// at run time, and swiftc on Linux rejects -sanitize=undefined.
	if sanitizer := build.Configuration.Sanitizer; sanitizer != "" && sanitizer != "undefined" {
		flags = append(flags, "-sanitize="+sanitizer)
	}
	if module.Client {
		flags = append(flags, "-package-name", "NucleusClient", "-strict-memory-safety", "-warnings-as-errors", "-Werror", "StrictLanguageFeatures")
	} else if module.Package == "" {
		flags = append(flags,
			"-package-name", "Nucleus",
			"-strict-memory-safety", "-warnings-as-errors", "-Werror", "StrictLanguageFeatures",
			// Clients in the package load a framework's package interface,
			// which reaches its package declarations; the compiler loads it
			// only behind this flag.
			"-Xfrontend", "-experimental-package-interface-load",
		)
	} else {
		flags = append(flags, "-package-name", strings.ReplaceAll(module.Package, "-", "_"), "-suppress-warnings")
		flags = append(flags, module.Flags...)
	}
	for _, feature := range module.Upcoming {
		flags = append(flags, "-enable-upcoming-feature", feature)
	}
	for _, feature := range module.Experimental {
		flags = append(flags, "-enable-experimental-feature", feature)
	}
	for _, define := range settings(module.SwiftDefines, chain.platform) {
		flags = append(flags, "-D", define)
	}
	if module.Cxx {
		flags = append(flags, "-cxx-interoperability-mode=default", "-Xcc", "-std=c++20")
	}
	return flags
}

// clangImporter are the flags that let Swift import C and C++ modules: the
// toolchain's headers, Skia's when anything imported reads them, and the
// system libraries' include paths.
func (build Build) clangImporter(ctx context.Context, chain toolchain, env *task.Env, dependencies []string, skia bool) ([]string, error) {
	flags := []string{"-Xcc", "-I" + chain.include}
	if skia {
		tree, err := env.Tree(ctx, build.Skia)
		if err != nil {
			return nil, err
		}
		flags = append(flags, skiainclude.Flags(tree)...)
		flags = append(flags, "-Xcc", "-DSK_GRAPHITE")
	}
	system, err := build.systemFlags(ctx, chain, dependencies, "--cflags")
	for _, flag := range system {
		flags = append(flags, "-Xcc", flag)
	}
	return flags, err
}

// compile builds a module against its dependencies. A Swift framework
// writes its interfaces ("interface"), which its clients key on, its binary
// module ("module"), which tests and executables compile against, and its
// objects; a C module its headers and module map ("interface") and
// objects; a system module its module map.
func (build Build) compile(module Module) task.Task {
	name := build.CompileTask(module.Name)
	dependencies := build.dependencies(module)
	skia := build.usesSkia(append([]string{module.Name}, dependencies...)...)
	outputs := map[Kind][]string{
		Library: {"interface", "module", "objects"}, CLibrary: {"interface", "objects"}, SystemLibrary: {"interface"},
	}[module.Kind]
	return task.Task{
		Name: name, Role: build.Role, Group: build.Configuration.Group, Configuration: build.Configuration.Name,
		Needs: build.needs(module, dependencies, skia), Recipe: recipe, Outputs: outputs, Tools: build.tools(),
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			return build.inputs(ctx, env, module, build.interfaceSlots(dependencies), skia)
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			chain, err := newToolchain(ctx, build.Role, env.Workspace)
			if err != nil {
				return nil, err
			}
			root, err := build.root(ctx, env, module)
			if err != nil {
				return nil, err
			}
			// The compile keys on its dependencies' interfaces but reads
			// their binary modules: library evolution keeps a framework
			// binary-compatible while its interface is unchanged, and
			// textual interfaces do not yet round-trip C++ types.
			paths, err := search(ctx, env, build.moduleSlots(dependencies), directory)
			if err != nil {
				return nil, err
			}
			switch module.Kind {
			case SystemLibrary:
				return build.compileSystem(root, directory)
			case CLibrary:
				return build.compileC(ctx, env, chain, module, root, directory, dependencies, paths, skia)
			default:
				return build.compileSwift(ctx, env, chain, module, root, directory, dependencies, paths, skia)
			}
		},
	}
}

func (build Build) compileSystem(root, directory string) (map[string]string, error) {
	output := filepath.Join(directory, "interface.tar")
	return map[string]string{"interface": output}, archive.Write(root, output)
}

func (build Build) compileSwift(ctx context.Context, env *task.Env, chain toolchain, module Module, root, directory string, dependencies, paths []string, skia bool) (map[string]string, error) {
	files, err := build.sourceFiles(root, module, ".swift")
	if err != nil {
		return nil, err
	}
	if len(files) == 0 {
		return nil, fmt.Errorf("%s has no Swift sources under %s", module.Name, module.Path)
	}
	if err := build.Graph.checkImports(module, files); err != nil {
		return nil, err
	}
	objects := filepath.Join(directory, "objects")
	interfaces := filepath.Join(directory, "interface")
	modules := filepath.Join(directory, "module")
	for _, path := range []string{objects, interfaces, modules} {
		if err := os.Mkdir(path, 0755); err != nil {
			return nil, err
		}
	}
	// Resources are Metal shaders, which only macOS compiles; elsewhere the
	// module's Metal code compiles out.
	if len(module.Resources) > 0 && chain.platform == MacOS {
		accessor, err := build.resources(ctx, env, chain, module, root, objects)
		if err != nil {
			return nil, err
		}
		files = append(files, accessor)
	}
	testing, err := importsTesting(files)
	if err != nil {
		return nil, err
	}
	binary := filepath.Join(modules, module.Name+".swiftmodule")
	shared, release, err := moduleCache(ctx, chain)
	if err != nil {
		return nil, err
	}
	defer release()
	args := []string{
		"-c", "-wmo", "-parse-as-library", "-module-name", module.Name,
		"-emit-module-path", binary,
		"-module-cache-path", shared,
		"-o", filepath.Join(objects, module.Name+".o"),
	}
	if module.Package == "" {
		stem := filepath.Join(interfaces, module.Name)
		args = append(args, "-enable-library-evolution")
		// A public framework's interface ships, so the compiler verifies it
		// reloads. Implementation modules' interfaces are keys only:
		// clients read binary modules, and the compiler cannot yet reload
		// every interface it prints, such as C++ types or an isolated
		// deinit's.
		if !module.Public {
			args = append(args, "-no-verify-emitted-module-interface")
		}
		args = append(args,
			"-emit-module-interface-path", stem+".swiftinterface",
			"-emit-private-module-interface-path", stem+".private.swiftinterface",
			"-emit-package-module-interface-path", stem+".package.swiftinterface")
	}
	args = append(args, chain.swiftTarget...)
	args = append(args, build.swiftFlags(module, chain, env.Workspace)...)
	if testing {
		args = append(args, chain.testing...)
	}
	importer, err := build.clangImporter(ctx, chain, env, dependencies, skia)
	if err != nil {
		return nil, err
	}
	args = append(args, importer...)
	for _, path := range paths {
		args = append(args, "-I", path)
	}
	args = append(args, files...)
	if err := env.Execute(ctx, []task.Action{{
		Name: build.CompileTask(module.Name) + ".compile", Class: task.Compile,
		Command: process.Command{Path: chain.swiftc, Args: args, Dir: env.Workspace, Env: chain.variables, Isolated: chain.isolated},
	}}); err != nil {
		return nil, err
	}
	if module.Public {
		if err := build.checkPublicImports(module, filepath.Join(interfaces, module.Name+".swiftinterface")); err != nil {
			return nil, err
		}
	}
	if module.Package != "" {
		// A third-party module has no interface: clients compile against
		// its binary module.
		interfaces = modules
	}
	result := map[string]string{
		"interface": filepath.Join(directory, "interface.tar"),
		"module":    filepath.Join(directory, "module.tar"),
		"objects":   filepath.Join(directory, "objects.tar"),
	}
	for slot, tree := range map[string]string{"interface": interfaces, "module": modules, "objects": objects} {
		if err := archive.Write(tree, result[slot]); err != nil {
			return nil, err
		}
	}
	return result, nil
}

// checkPublicImports fails a public framework whose public interface
// imports a declared module that is not public, naming both: that module
// would become part of Nucleus's ABI by accident.
func (build Build) checkPublicImports(module Module, path string) error {
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	var leaked []string
	for line := range strings.Lines(string(data)) {
		fields := strings.Fields(line)
		index := slices.Index(fields, "import")
		if index < 0 || index+1 >= len(fields) || strings.HasPrefix(fields[0], "//") {
			continue
		}
		name, _, _ := strings.Cut(fields[index+1], ".")
		imported, declared := build.Graph.index[name]
		if declared && !build.Graph.Modules[imported].Public && !slices.Contains(leaked, name) {
			leaked = append(leaked, name)
		}
	}
	if len(leaked) > 0 {
		return fmt.Errorf("public framework %s's interface imports implementation modules %s; import them with internal import, or make what exposes them non-public",
			module.Name, strings.Join(leaked, ", "))
	}
	return nil
}

// compileC compiles a C or C++ module's sources and publishes its headers
// under a module map: its own, or the one SwiftPM's conventions would
// generate.
func (build Build) compileC(ctx context.Context, env *task.Env, chain toolchain, module Module, root, directory string, dependencies, paths []string, skia bool) (map[string]string, error) {
	files, err := build.sourceFiles(root, module, ".c", ".cpp", ".cc", ".m", ".mm")
	if err != nil {
		return nil, err
	}
	objects := filepath.Join(directory, "objects")
	interfaces := filepath.Join(directory, "interface")
	if err := os.Mkdir(objects, 0755); err != nil {
		return nil, err
	}
	if err := publishHeaders(module, root, interfaces); err != nil {
		return nil, err
	}
	flags, err := build.cFlags(ctx, env, chain, module, root, dependencies, paths, skia)
	if err != nil {
		return nil, err
	}
	var actions []task.Action
	for i, file := range files {
		args := append(slices.Clone(flags), "-c", file, "-o", filepath.Join(objects, fmt.Sprintf("%03d-%s.o", i, filepath.Base(file))))
		if ext := filepath.Ext(file); ext == ".cpp" || ext == ".cc" || ext == ".mm" {
			args = append([]string{"-x", "c++", "-std=c++20"}, args...)
		}
		actions = append(actions, task.Action{
			Name: build.CompileTask(module.Name) + "." + strings.TrimPrefix(file, root+"/"), Class: task.Compile,
			Command: process.Command{Path: chain.clang, Args: args, Dir: env.Workspace, Env: chain.variables, Isolated: chain.isolated},
		})
	}
	if err := env.Execute(ctx, actions); err != nil {
		return nil, err
	}
	result := map[string]string{
		"interface": filepath.Join(directory, "interface.tar"),
		"objects":   filepath.Join(directory, "objects.tar"),
	}
	if err := archive.Write(interfaces, result["interface"]); err != nil {
		return nil, err
	}
	return result, archive.Write(objects, result["objects"])
}

// cFlags are the flags a C or C++ module's sources compile with.
func (build Build) cFlags(ctx context.Context, env *task.Env, chain toolchain, module Module, root string, dependencies, paths []string, skia bool) ([]string, error) {
	flags := append(slices.Clone(chain.clangTarget), "-fPIC", "-g", "-fdebug-prefix-map="+env.Workspace+"=.")
	if module.Package == "" {
		flags = append(flags, "-Werror")
	}
	flags = append(flags, build.Configuration.C...)
	if build.Configuration.Sanitizer != "" {
		flags = append(flags, "-fsanitize="+build.Configuration.Sanitizer)
	}
	flags = append(flags, "-I", filepath.Join(root, "include"), "-I", root, "-I", chain.include)
	for _, directory := range module.HeaderSearch {
		flags = append(flags, "-I", filepath.Join(root, directory))
	}
	for _, path := range paths {
		flags = append(flags, "-I", path)
	}
	for _, define := range settings(module.Defines, chain.platform) {
		flags = append(flags, "-D"+define)
	}
	if skia {
		tree, err := env.Tree(ctx, build.Skia)
		if err != nil {
			return nil, err
		}
		// The Swift importer's -Xcc flags, as clang's own.
		for _, flag := range skiainclude.Flags(tree) {
			if flag != "-Xcc" {
				flags = append(flags, flag)
			}
		}
		flags = append(flags, "-DSK_GRAPHITE")
	}
	system, err := build.systemFlags(ctx, chain, dependencies, "--cflags")
	return append(flags, system...), err
}

// publishHeaders copies a C module's public headers to destination with a
// module.modulemap at its root.
func publishHeaders(module Module, root, destination string) error {
	include := filepath.Join(root, "include")
	if _, err := os.Stat(include); err != nil {
		return os.MkdirAll(destination, 0755)
	}
	if err := os.CopyFS(destination, os.DirFS(include)); err != nil {
		return err
	}
	maps, err := filepath.Glob(filepath.Join(destination, "*.modulemap"))
	if err != nil {
		return err
	}
	if len(maps) > 0 {
		if filepath.Base(maps[0]) == "module.modulemap" {
			return nil
		}
		return os.Rename(maps[0], filepath.Join(destination, "module.modulemap"))
	}
	var umbrella string
	switch {
	case exists(filepath.Join(include, module.Name+".h")):
		umbrella = fmt.Sprintf("umbrella header %q", module.Name+".h")
	case exists(filepath.Join(include, module.Name, module.Name+".h")):
		umbrella = fmt.Sprintf("umbrella header %q", module.Name+"/"+module.Name+".h")
	case exists(filepath.Join(include, module.Name)):
		umbrella = fmt.Sprintf("umbrella %q", module.Name)
	default:
		umbrella = `umbrella "."`
	}
	contents := fmt.Sprintf("module %s {\n    %s\n    export *\n}\n", module.Name, umbrella)
	return os.WriteFile(filepath.Join(destination, "module.modulemap"), []byte(contents), 0644)
}

func exists(path string) bool {
	_, err := os.Stat(path)
	return err == nil
}

// link links a unit's members into its shared library against the units
// they import, as a "tree" holding lib/.
func (build Build) link(unit string) task.Task {
	name := build.LinkTask(unit)
	members := build.members(unit)
	var dependencies []string
	for _, member := range members {
		for _, dependency := range build.dependencies(build.Graph.Module(member)) {
			if !slices.Contains(dependencies, dependency) && !slices.Contains(members, dependency) {
				dependencies = append(dependencies, dependency)
			}
		}
	}
	units := build.units(dependencies)
	units = slices.DeleteFunc(units, func(u string) bool { return u == unit })
	// Only the Skia unit links the prebuilt; every other unit reaches Skia
	// through it.
	skia := unit == SkiaUnit
	needs := []string{}
	for _, member := range members {
		needs = append(needs, build.CompileTask(member))
	}
	for _, dependency := range units {
		needs = append(needs, build.LinkTask(dependency))
	}
	if skia {
		needs = append(needs, build.Skia)
	}
	swift := build.Graph.Module(members[0]).Kind == Library
	return task.Task{
		Name: name, Role: build.Role, Group: build.Configuration.Group, Configuration: build.Configuration.Name,
		Needs: needs, Recipe: recipe, Outputs: []string{"tree"}, Tools: build.tools(),
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			consumed := map[string]string{}
			var err error
			for _, member := range members {
				if consumed[member], err = env.Digest(build.CompileTask(member), "objects"); err != nil {
					return identity.Inputs{}, err
				}
			}
			for _, dependency := range units {
				if consumed[dependency], err = env.Digest(build.LinkTask(dependency), "tree"); err != nil {
					return identity.Inputs{}, err
				}
			}
			if skia {
				if consumed["skia"], err = env.Digest(build.Skia, "tree"); err != nil {
					return identity.Inputs{}, err
				}
			}
			var arguments []string
			for _, member := range members {
				declaration, err := build.arguments(build.Graph.Module(member))
				if err != nil {
					return identity.Inputs{}, err
				}
				arguments = append(arguments, declaration...)
			}
			arguments = append(arguments, strings.Join(dependencies, " "))
			return identity.Inputs{Arguments: arguments, Consumed: consumed}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			chain, err := newToolchain(ctx, build.Role, env.Workspace)
			if err != nil {
				return nil, err
			}
			tree := filepath.Join(directory, "tree")
			lib := filepath.Join(tree, "lib")
			if err := os.MkdirAll(lib, 0755); err != nil {
				return nil, err
			}
			var objects []string
			for _, member := range members {
				path, err := env.Fetch(ctx, build.CompileTask(member), "objects")
				if err != nil {
					return nil, err
				}
				extracted := filepath.Join(directory, "objects", member)
				if err := os.MkdirAll(filepath.Dir(extracted), 0755); err != nil {
					return nil, err
				}
				if err := archive.Extract(path, extracted); err != nil {
					return nil, err
				}
				found, err := filepath.Glob(filepath.Join(extracted, "*.o"))
				if err != nil {
					return nil, err
				}
				objects = append(objects, found...)
				resources := filepath.Join(extracted, "resources")
				if exists(resources) {
					if err := os.CopyFS(filepath.Join(lib, member+".resources"), os.DirFS(resources)); err != nil {
						return nil, err
					}
				}
			}
			linked, err := build.linkFlags(ctx, env, chain, units, dependencies, members)
			if err != nil {
				return nil, err
			}
			if skia {
				skiaTree, err := env.Tree(ctx, build.Skia)
				if err != nil {
					return nil, err
				}
				linked = append(linked, skiaLink(chain.platform, filepath.Join(skiaTree, "lib"))...)
			}
			file := libraryName(unit, chain.platform)
			compiler := chain.clang
			args := slices.Clone(chain.clangTarget)
			if swift {
				compiler = chain.swiftc
				args = append([]string{"-emit-library", "-module-name", unit}, chain.swiftTarget...)
			} else if chain.platform == MacOS {
				args = append(args, "-dynamiclib", "-lc++")
			} else {
				// The Swift runtime's libraries, such as libdispatch, link by
				// name as they do in a Swift link; products carry no path into
				// the toolchain.
				args = append(args, "-shared", "-lstdc++", "-L", chain.runtime)
			}
			args = append(args, "-o", filepath.Join(lib, file))
			if chain.platform == MacOS {
				args = append(args, "-Xlinker", "-install_name", "-Xlinker", "@rpath/"+file)
			} else {
				args = append(args, "-Xlinker", "-soname="+file)
			}
			args = append(args, build.sanitizerLink(swift)...)
			for _, member := range members {
				module := build.Graph.Module(member)
				if module.Kind != Library {
					continue
				}
				root, err := build.root(ctx, env, module)
				if err != nil {
					return nil, err
				}
				files, err := build.sourceFiles(root, module, ".swift")
				if err != nil {
					return nil, err
				}
				if testing, err := importsTesting(files); err != nil {
					return nil, err
				} else if testing {
					args = append(args, chain.testingLink...)
					break
				}
			}
			args = append(args, objects...)
			args = append(args, linked...)
			if err := env.Execute(ctx, []task.Action{{
				Name: name + ".link", Class: task.Link,
				Command: process.Command{Path: compiler, Args: args, Dir: env.Workspace, Env: chain.variables, Isolated: chain.isolated},
			}}); err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "tree.tar")
			return map[string]string{"tree": output}, archive.Write(tree, output)
		},
	}
}

func (build Build) members(unit string) []string { return build.Graph.members(unit) }

// sanitizerLink instruments a link with the configuration's sanitizer: on
// Linux, UBSan's handlers come from libubsan, which swiftc cannot link
// through -sanitize; on macOS clang's own runtime carries them.
func (build Build) sanitizerLink(swift bool) []string {
	sanitizer := build.Configuration.Sanitizer
	if sanitizer == "" {
		return nil
	}
	flags := []string{"-fsanitize=" + sanitizer}
	if swift {
		flags = []string{"-sanitize=" + sanitizer}
	}
	if sanitizer == "undefined" && build.Role == role.Linux {
		if swift {
			flags = nil
		}
		flags = append(flags, "-Xlinker", "-lubsan")
	}
	return flags
}

// linkFlags link against units, the system libraries among dependencies,
// and the members' own linker settings. Each unit loads through a run path
// relative to the linked file: beside it once installed, and from its
// content-addressed tree while the products run where Collider extracts
// them, every tree under one directory named by its digest.
func (build Build) linkFlags(ctx context.Context, env *task.Env, chain toolchain, units, dependencies, members []string) ([]string, error) {
	origin := "$ORIGIN"
	if chain.platform == MacOS {
		origin = "@loader_path"
	}
	flags := []string{"-Xlinker", "-rpath", "-Xlinker", origin, "-Xlinker", "-rpath", "-Xlinker", origin + "/../lib"}
	if chain.platform == Linux {
		// Every library and executable binds its symbols at load and maps
		// its relocations read-only.
		flags = append(flags, "-Xlinker", "-z", "-Xlinker", "relro", "-Xlinker", "-z", "-Xlinker", "now")
	}
	for _, unit := range units {
		tree, err := env.Tree(ctx, build.LinkTask(unit))
		if err != nil {
			return nil, err
		}
		digest, err := env.Digest(build.LinkTask(unit), "tree")
		if err != nil {
			return nil, err
		}
		flags = append(flags, "-L", filepath.Join(tree, "lib"), "-l"+unit,
			"-Xlinker", "-rpath", "-Xlinker", origin+"/../../"+strings.TrimPrefix(digest, "sha256:")+"/lib")
	}
	system, err := build.systemFlags(ctx, chain, dependencies, "--libs")
	if err != nil {
		return nil, err
	}
	flags = append(flags, system...)
	for _, member := range members {
		flags = append(flags, settings(build.Graph.Module(member).Link, chain.platform)...)
	}
	return flags, nil
}

// product builds an executable or a test suite's runner as a "tree"
// holding bin/: a runner sits beside the executables its tests launch.
func (build Build) product(module Module) task.Task {
	name := build.ProductTask(module.Name)
	dependencies := build.dependencies(module)
	units := build.units(dependencies)
	executables := build.executables(module)
	skia := build.usesSkia(dependencies...)
	needs := build.needs(module, dependencies, skia)
	for _, unit := range units {
		needs = append(needs, build.LinkTask(unit))
	}
	for _, executable := range executables {
		needs = append(needs, build.ProductTask(executable))
	}
	slots := func() map[string]string {
		slots := build.moduleSlots(dependencies)
		for _, unit := range units {
			slots[build.LinkTask(unit)] = "tree"
		}
		for _, executable := range executables {
			slots[build.ProductTask(executable)] = "tree"
		}
		return slots
	}
	return task.Task{
		Name: name, Role: build.Role, Group: build.Configuration.Group, Configuration: build.Configuration.Name,
		Needs: needs, Recipe: recipe, Outputs: []string{"tree"}, Tools: build.tools(),
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			return build.inputs(ctx, env, module, slots(), skia)
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			chain, err := newToolchain(ctx, build.Role, env.Workspace)
			if err != nil {
				return nil, err
			}
			root, err := build.root(ctx, env, module)
			if err != nil {
				return nil, err
			}
			bin := filepath.Join(directory, "tree", "bin")
			if err := os.MkdirAll(bin, 0755); err != nil {
				return nil, err
			}
			for _, executable := range executables {
				tree, err := env.Tree(ctx, build.ProductTask(executable))
				if err != nil {
					return nil, err
				}
				if err := os.CopyFS(bin, os.DirFS(filepath.Join(tree, "bin"))); err != nil {
					return nil, err
				}
			}
			product := module.Product
			if product == "" {
				product = module.Name
			}
			paths, err := search(ctx, env, build.moduleSlots(dependencies), directory)
			if err != nil {
				return nil, err
			}
			linked, err := build.linkFlags(ctx, env, chain, units, dependencies, []string{module.Name})
			if err != nil {
				return nil, err
			}
			var args []string
			compiler := chain.swiftc
			files, err := build.sourceFiles(root, module, ".swift")
			if err != nil {
				return nil, err
			}
			if len(files) == 0 {
				// A C program.
				compiler = chain.clang
				cflags, err := build.cFlags(ctx, env, chain, module, root, dependencies, paths, skia)
				if err != nil {
					return nil, err
				}
				if files, err = build.sourceFiles(root, module, ".c"); err != nil {
					return nil, err
				}
				args = append(cflags, build.sanitizerLink(false)...)
			} else {
				if err := build.Graph.checkImports(module, files); err != nil {
					return nil, err
				}
				args = append([]string{"-module-name", strings.ReplaceAll(module.Name, "-", "_")}, chain.swiftTarget...)
				shared, release, err := moduleCache(ctx, chain)
				if err != nil {
					return nil, err
				}
				defer release()
				args = append(args, "-module-cache-path", shared)
				args = append(args, build.swiftFlags(module, chain, env.Workspace)...)
				importer, err := build.clangImporter(ctx, chain, env, dependencies, skia)
				if err != nil {
					return nil, err
				}
				args = append(args, importer...)
				for _, path := range paths {
					args = append(args, "-I", path)
				}
				if module.Kind == TestSuite {
					source := entryPoint
					if build.Role == role.Linux && build.Configuration.Sanitizer == "" {
						// Its own abort precedes libc's for the Swift runtime.
						source += backtracedAbort
						args = append(args, "-Xlinker", "--export-dynamic-symbol=abort")
					}
					entry := filepath.Join(directory, "entry.swift")
					if err := os.WriteFile(entry, []byte(source), 0644); err != nil {
						return nil, err
					}
					files = append(files, entry)
					args = append(append(args, chain.testing...), chain.testingLink...)
				}
				if module.Kind == TestSuite || !slices.ContainsFunc(files, func(file string) bool { return filepath.Base(file) == "main.swift" }) {
					args = append(args, "-parse-as-library")
				}
			}
			args = append(args, "-o", filepath.Join(bin, product))
			args = append(args, linked...)
			args = append(args, files...)
			if err := env.Execute(ctx, []task.Action{{
				Name: name + ".link", Class: task.CompileLink,
				Command: process.Command{Path: compiler, Args: args, Dir: env.Workspace, Env: chain.variables, Isolated: chain.isolated},
			}}); err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "tree.tar")
			return map[string]string{"tree": output}, archive.Write(filepath.Join(directory, "tree"), output)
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

// backtracedAbort is a Linux test runner's abort, which the lane's backtraced
// runs need. The Swift runtime ends a fatal error with abort(), and Dispatch's
// and Swift concurrency's threads block SIGABRT, so glibc's abort would kill
// the runner before the backtracer's handler runs. This abort unblocks SIGABRT
// on the failing thread first, so every crash prints its backtrace.
const backtracedAbort = `
import Glibc

@c(abort) public func backtracedAbort() -> Never {
    var signals = sigset_t()
    unsafe sigemptyset(&signals)
    unsafe sigaddset(&signals, SIGABRT)
    unsafe pthread_sigmask(SIG_UNBLOCK, &signals, nil)
    raise(SIGABRT)
    signal(SIGABRT, SIG_DFL)
    raise(SIGABRT)
    _exit(128 + SIGABRT)
}
`

// resources compiles a module's Metal shaders into default.metallib under
// objects/resources and returns the accessor that finds them beside the
// module's library.
func (build Build) resources(ctx context.Context, env *task.Env, chain toolchain, module Module, root, objects string) (string, error) {
	resources := filepath.Join(objects, "resources")
	if err := os.MkdirAll(resources, 0755); err != nil {
		return "", err
	}
	var shaders []string
	for _, directory := range module.Resources {
		found, err := filepath.Glob(filepath.Join(root, directory, "*.metal"))
		if err != nil {
			return "", err
		}
		shaders = append(shaders, found...)
	}
	var actions []task.Action
	var air []string
	for _, shader := range shaders {
		output := filepath.Join(objects, strings.TrimSuffix(filepath.Base(shader), ".metal")+".air")
		air = append(air, output)
		actions = append(actions, task.Action{
			Name: build.CompileTask(module.Name) + "." + filepath.Base(shader), Class: task.Compile,
			Command: process.Command{
				Path: "/usr/bin/xcrun", Args: []string{"-sdk", "macosx", "metal", "-c", shader, "-o", output},
				Dir: root, Env: chain.variables,
			},
		})
	}
	library := build.CompileTask(module.Name) + ".metallib"
	var after []string
	for _, action := range actions {
		after = append(after, action.Name)
	}
	actions = append(actions, task.Action{
		Name: library, After: after, Class: task.Package,
		Command: process.Command{
			Path: "/usr/bin/xcrun", Args: append([]string{"-sdk", "macosx", "metallib", "-o", filepath.Join(resources, "default.metallib")}, air...),
			Dir: root, Env: chain.variables,
		},
	})
	if err := env.Execute(ctx, actions); err != nil {
		return "", err
	}
	accessor := filepath.Join(filepath.Dir(objects), "resource-accessor.swift")
	return accessor, os.WriteFile(accessor, fmt.Appendf(nil, resourceAccessor, module.Name), 0644)
}

// resourceAccessor finds a module's resources beside the library that
// holds its code.
const resourceAccessor = `import Foundation

extension Foundation.Bundle {
    static let module: Bundle = {
        var info = unsafe Dl_info()
        guard unsafe dladdr(#dsohandle, &info) != 0, let path = unsafe info.dli_fname else {
            fatalError("%[1]s cannot locate its library")
        }
        let library = URL(fileURLWithPath: unsafe String(cString: path))
        guard let bundle = Bundle(url: library.deletingLastPathComponent().appendingPathComponent("%[1]s.resources")) else {
            fatalError("%[1]s cannot open its resources")
        }
        return bundle
    }()
}
`

// Packages declares each third-party package's pinned sources as a tree.
func PackageTasks() []task.Task {
	var tasks []task.Task
	for _, pkg := range Packages {
		if pkg.Local != "" {
			continue
		}
		tasks = append(tasks, task.Task{
			Name: PackageTask(pkg.Name), Recipe: recipe, Outputs: []string{"tree"},
			Inputs: func(context.Context, *task.Env) (identity.Inputs, error) {
				return identity.Inputs{Arguments: []string{pkg.URL, pkg.Revision}}, nil
			},
			Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
				source := filepath.Join(directory, "source")
				if err := acquire.ExportCommit(ctx, pkg.URL, pkg.Revision, source); err != nil {
					return nil, fmt.Errorf("acquire %s %s: %w", pkg.Name, pkg.Revision, err)
				}
				output := filepath.Join(directory, "tree.tar")
				return map[string]string{"tree": output}, archive.Write(source, output)
			},
		})
	}
	return tasks
}
