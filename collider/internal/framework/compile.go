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
	"github.com/nucleus-os/nucleus/collider/internal/skiainclude"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// dependency is one module a compile reads, as far as the compiler is
// concerned.
type dependency struct {
	Module string `json:"module"`
	Kind   Kind   `json:"kind"`
	// PkgConfig names a system library's pkg-config module, whose compiler
	// flags the compile takes where the role reads them.
	PkgConfig string `json:"pkgConfig,omitempty"`
}

// compilation is the canonical description of one module's compile on one
// role in one configuration: everything its run reads of the declarations.
// Its settings are the ones that apply on the role's platform, in declared
// order, with no trace of the other platforms'.
type compilation struct {
	variant
	Module  string `json:"module"`
	Kind    Kind   `json:"kind"`
	Package string `json:"package,omitempty"`
	// Path is the module's directory in the checkout or its package's tree;
	// Sources narrow it and Exclude removes paths from it.
	Path    string   `json:"path"`
	Sources []string `json:"sources,omitempty"`
	Exclude []string `json:"exclude,omitempty"`
	// The module's own Swift settings.
	Upcoming     []string `json:"upcoming,omitempty"`
	Experimental []string `json:"experimental,omitempty"`
	Cxx          bool     `json:"cxx,omitempty"`
	SwiftDefines []string `json:"swiftDefines,omitempty"`
	Flags        []string `json:"flags,omitempty"`
	Public       bool     `json:"public,omitempty"`
	Client       bool     `json:"client,omitempty"`
	// The module's own C and C++ settings.
	Defines      []string `json:"defines,omitempty"`
	HeaderSearch []string `json:"headerSearch,omitempty"`
	// Resources are processed into the module's bundle where the platform
	// compiles them.
	Resources []string `json:"resources,omitempty"`
	// The configuration's flags.
	Swift         []string `json:"swift"`
	BinaryImports bool     `json:"binaryImports,omitempty"`
	C             []string `json:"c"`
	Sanitizer     string   `json:"sanitizer,omitempty"`
	// Dependencies are the modules on its search paths, lowest first, and
	// Skia the prebuilt whose headers it reads.
	Dependencies []dependency `json:"dependencies,omitempty"`
	Skia         string       `json:"skia,omitempty"`
}

// compilation resolves module's compile.
func (build Build) compilation(module Module) compilation {
	platform := build.Platform()
	c := compilation{
		variant: build.variant(), Module: module.Name, Kind: module.Kind, Package: module.Package,
		Path: module.Path, Sources: module.Sources, Exclude: settings(module.Exclude, platform),
		Upcoming: module.Upcoming, Experimental: module.Experimental, Cxx: module.Cxx,
		SwiftDefines: settings(module.SwiftDefines, platform), Flags: module.Flags,
		Public: module.Public, Client: module.Client,
		Defines: settings(module.Defines, platform), HeaderSearch: module.HeaderSearch,
		Swift: build.Configuration.Swift, C: build.Configuration.C, Sanitizer: build.Configuration.Sanitizer,
	}
	if c.Kind == Library || c.program() {
		if !build.Configuration.DisableTesting {
			c.Swift = append([]string{"-enable-testing"}, c.Swift...)
		}
		if c.Kind == Library && c.Package == "" && !c.Client && len(build.Configuration.PackageOptimization) != 0 {
			c.Swift = slices.Concat(build.Configuration.PackageOptimization, c.Swift)
			c.BinaryImports = true
		}
	}
	if c.Kind == TestSuite {
		// Optimize the libraries under test. Keep the harness cheap to
		// compile without enabling DEBUG or changing instrumentation.
		// A fixed batch count groups primary files independently of the
		// runner's CPU count and retains an object per source.
		c.Swift = slices.Clone(c.Swift)
		if i := slices.Index(c.Swift, "-O"); i >= 0 && !module.RetainOptimization {
			c.Swift[i] = "-Onone"
		}
		c.Swift = append(c.Swift, "-enable-batch-mode", "-driver-batch-count", "4")
	}
	// Resources are Metal shaders, which only macOS compiles; elsewhere the
	// module's Metal code compiles out.
	if platform == MacOS {
		c.Resources = module.Resources
	}
	names := build.CompileDependencies(module)
	for _, name := range names {
		imported := build.Graph.Module(name)
		entry := dependency{Module: name, Kind: imported.Kind}
		if platform == Linux && imported.Kind == SystemLibrary {
			entry.PkgConfig = imported.PkgConfig
		}
		c.Dependencies = append(c.Dependencies, entry)
	}
	if build.usesSkia(append([]string{module.Name}, names...)...) {
		c.Skia = build.Skia
	}
	return c
}

// program reports whether the compile is of an executable's or a test
// suite's sources, which link into a program rather than a unit.
func (c compilation) program() bool { return c.Kind == Executable || c.Kind == TestSuite }

// task names the compile.
func (c compilation) task() string {
	if c.program() {
		return c.objectsTask(c.Module)
	}
	return c.compileTask(c.Module)
}

// needs are the producers the compile reads.
func (c compilation) needs() []string {
	var needs []string
	if c.Package != "" {
		needs = append(needs, PackageTask(c.Package))
	}
	for _, dependency := range c.Dependencies {
		needs = append(needs, c.compileTask(dependency.Module))
	}
	if c.Skia != "" {
		needs = append(needs, c.Skia)
	}
	return needs
}

// system are the pkg-config modules whose compiler flags the compile takes.
func (c compilation) system() []string {
	var names []string
	for _, dependency := range c.Dependencies {
		if dependency.PkgConfig != "" {
			names = append(names, dependency.PkgConfig)
		}
	}
	return names
}

// loaded are the slots the compiler loads from each dependency: a Swift
// framework's binary module, which @testable imports need and which holds
// what textual interfaces do not yet round-trip, and a C or system
// module's headers and module map.
func (c compilation) loaded() map[string]string {
	slots := map[string]string{}
	for _, dependency := range c.Dependencies {
		if dependency.Kind == Library {
			slots[c.compileTask(dependency.Module)] = "module"
		} else {
			slots[c.compileTask(dependency.Module)] = "interface"
		}
	}
	return slots
}

// keyed are the slots the compile's key reads. A framework keys on its
// dependencies' interfaces though it loads their binary modules: library
// evolution keeps a framework binary-compatible while its interface is
// unchanged. A program is no framework: it imports its dependencies
// @testable and keys on exactly what it loads.
func (c compilation) keyed() map[string]string {
	// Shipping code can inline and use layouts across modules inside
	// Nucleus. Only the loaded modules capture these changes.
	if c.program() || c.BinaryImports {
		return c.loaded()
	}
	slots := map[string]string{}
	for _, dependency := range c.Dependencies {
		slots[c.compileTask(dependency.Module)] = "interface"
	}
	return slots
}

// inputs are the compile's key inputs: its description, its sources, and
// the digests of the dependency slots it keys on.
func (build Build) compileInputs(ctx context.Context, env *task.Env, module Module, c compilation) (identity.Inputs, error) {
	sources, consumed, err := build.sources(ctx, env, module)
	if err != nil {
		return identity.Inputs{}, err
	}
	for producer, slot := range c.keyed() {
		if err := Consume(env, consumed, slot, producer); err != nil {
			return identity.Inputs{}, err
		}
	}
	if c.Skia != "" {
		if err := Consume(env, consumed, "tree", c.Skia); err != nil {
			return identity.Inputs{}, err
		}
	}
	definitions, err := definitions(ctx, env, c.system())
	if err != nil {
		return identity.Inputs{}, err
	}
	arguments, err := described(c)
	return identity.Inputs{Arguments: arguments, Sources: append(sources, definitions...), Consumed: consumed}, err
}

// compile builds a module against its dependencies. A Swift framework
// writes its interfaces ("interface"), which its clients key on, its binary
// module ("module"), which tests and executables compile against, its
// objects; a C module its headers and module map
// ("interface") and objects; a system module its module map.
func (build Build) compile(module Module) task.Task {
	c := build.compilation(module)
	outputs := map[Kind][]string{
		Library: {"interface", "module", "objects"}, CLibrary: {"interface", "objects"}, SystemLibrary: {"interface"},
	}[module.Kind]
	return build.checked(module, c, task.Task{
		Name: c.task(), Role: build.Role, Group: build.Configuration.Group, Configuration: build.Configuration.Name,
		Needs: c.needs(), Recipe: recipe, Outputs: outputs, Tools: build.RequiredTools(),
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			return build.compileInputs(ctx, env, module, c)
		},
		Run: c.run,
	})
}

// objects compiles an executable's or a test suite's sources into the
// objects its link reads. Compiling apart from linking lets the objects
// outlive a change that only its libraries' code saw: the compile keys on
// what the compiler loads, the link on the objects and the libraries.
func (build Build) objects(module Module) task.Task {
	c := build.compilation(module)
	return build.checked(module, c, task.Task{
		Name: c.task(), Role: build.Role, Group: build.Configuration.Group, Configuration: build.Configuration.Name,
		Needs: c.needs(), Recipe: recipe, Outputs: []string{"objects"}, Tools: build.RequiredTools(),
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			return build.compileInputs(ctx, env, module, c)
		},
		Run: c.run,
	})
}

// run compiles the module as described.
func (c compilation) run(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
	chain, err := newToolchain(ctx, c.Role, env.Workspace)
	if err != nil {
		return nil, err
	}
	root, err := c.root(ctx, env)
	if err != nil {
		return nil, err
	}
	paths, err := search(ctx, env, c.loaded(), directory)
	if err != nil {
		return nil, err
	}
	switch c.Kind {
	case SystemLibrary:
		output := filepath.Join(directory, "interface.tar")
		return map[string]string{"interface": output}, archive.Write(root, output)
	case CLibrary:
		return c.compileC(ctx, env, chain, root, directory, paths)
	case Library:
		return c.compileSwift(ctx, env, chain, root, directory, paths)
	default:
		return c.compileProgram(ctx, env, chain, root, directory, paths)
	}
}

// root is the directory the module's sources are read from.
func (c compilation) root(ctx context.Context, env *task.Env) (string, error) {
	if c.Package == "" {
		return filepath.Join(env.Workspace, c.Path), nil
	}
	tree, err := env.Tree(ctx, PackageTask(c.Package))
	return filepath.Join(tree, c.Path), err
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

// systemFlags are pkg-config's flags for each of the system libraries
// names.
func systemFlags(ctx context.Context, chain toolchain, names []string, query string) ([]string, error) {
	var flags []string
	for _, name := range names {
		found, err := chain.pkgConfig(ctx, name, query)
		if err != nil {
			return nil, err
		}
		flags = append(flags, found...)
	}
	return flags, nil
}

// DWARF records imported header and module paths and ASan records the
// object name. Mount the plan's numbered slot over the work root in the
// compiler's namespace and translate the search paths from search.
func (chain toolchain) compileCommand(compiler, workspace, directory string, paths []string) (process.Command, string) {
	cmd := process.Command{Path: compiler, Dir: workspace, Env: chain.variables, Isolated: chain.isolated}
	if chain.isolated {
		target := filepath.Join(workspace, ".nucleus", "work")
		cmd.Mounts = []process.Mount{{Source: filepath.Dir(directory), Target: target}}
		directory = filepath.Join(target, filepath.Base(directory))
		for i, path := range paths {
			paths[i] = filepath.Join(directory, "imports", filepath.Base(path))
		}
	}
	return cmd, directory
}

// Swift Testing records the spelling of the source argument even with
// debug prefix maps. Both compiles run from the checkout root.
func relativeSources(workspace string, files []string) error {
	for i, file := range files {
		relative, err := filepath.Rel(workspace, file)
		if err != nil {
			return err
		}
		files[i] = relative
	}
	return nil
}

// swiftFlags are the flags the module's Swift compiles with.
func (c compilation) swiftFlags(workspace string) []string {
	// A cached object outlives the compiler's module cache. Keep source
	// debug information, but omit references to ephemeral Clang modules:
	// their IDs include the extraction times of imported headers.
	// Each compile starts with an empty object directory. The LLVM
	// incremental hash includes unmapped paths and has no reader here.
	flags := []string{"-swift-version", "6", "-g",
		"-debug-prefix-map", workspace + "=.",
		"-Xfrontend", "-disable-incremental-llvm-codegen",
		"-Xfrontend", "-no-clang-module-breadcrumbs"}
	flags = append(flags, c.Swift...)
	// UBSan instruments C and C++; Swift checks its own undefined behavior
	// at run time, and swiftc on Linux rejects -sanitize=undefined.
	if c.Sanitizer != "" && c.Sanitizer != "undefined" {
		flags = append(flags, "-sanitize="+c.Sanitizer)
	}
	if c.Client {
		flags = append(flags, "-package-name", "NucleusClient", "-strict-memory-safety", "-warnings-as-errors", "-Werror", "StrictLanguageFeatures")
	} else if c.Package == "" {
		flags = append(flags,
			"-package-name", "Nucleus",
			"-strict-memory-safety", "-warnings-as-errors", "-Werror", "StrictLanguageFeatures",
			// Clients in the package load a framework's package interface,
			// which reaches its package declarations; the compiler loads it
			// only behind this flag.
			"-Xfrontend", "-experimental-package-interface-load",
		)
	} else {
		flags = append(flags, "-package-name", strings.ReplaceAll(c.Package, "-", "_"), "-suppress-warnings")
		flags = append(flags, c.Flags...)
	}
	for _, feature := range c.Upcoming {
		flags = append(flags, "-enable-upcoming-feature", feature)
	}
	for _, feature := range c.Experimental {
		flags = append(flags, "-enable-experimental-feature", feature)
	}
	for _, define := range c.SwiftDefines {
		flags = append(flags, "-D", define)
	}
	if c.Cxx {
		flags = append(flags, cxxInterop...)
	}
	return flags
}

// cxxInterop compiles Swift with C++ interoperability; a link of such code
// takes the same flags, which add the C++ standard library.
var cxxInterop = []string{"-cxx-interoperability-mode=default", "-Xcc", "-std=c++20"}

// clangImporter are the flags that let Swift import C and C++ modules: the
// toolchain's headers, Skia's when anything imported reads them, and the
// system libraries' include paths.
func (c compilation) clangImporter(ctx context.Context, chain toolchain, env *task.Env) ([]string, error) {
	flags := []string{"-Xcc", "-I" + chain.include}
	if c.Skia != "" {
		tree, err := env.Tree(ctx, c.Skia)
		if err != nil {
			return nil, err
		}
		flags = append(flags, skiainclude.Flags(tree)...)
		flags = append(flags, "-Xcc", "-DSK_GRAPHITE")
	}
	system, err := systemFlags(ctx, chain, c.system(), "--cflags")
	for _, flag := range system {
		flags = append(flags, "-Xcc", flag)
	}
	return flags, err
}

// linking is what a compile tells the link of its objects: which driver
// links them, and whether they need Swift Testing's library.
type linking struct {
	Swift   bool `json:"swift"`
	Testing bool `json:"testing"`
}

// linkingFile holds a compile's linking facts among its objects.
const linkingFile = "link.json"

func (facts linking) write(objects string) error {
	data, err := json.Marshal(facts)
	if err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(objects, linkingFile), data, 0644)
}

// readLinking reads the linking facts of extracted objects.
func readLinking(objects string) (linking, error) {
	var facts linking
	data, err := os.ReadFile(filepath.Join(objects, linkingFile))
	if err != nil {
		return facts, err
	}
	return facts, json.Unmarshal(data, &facts)
}

func (c compilation) compileSwift(ctx context.Context, env *task.Env, chain toolchain, root, directory string, paths []string) (map[string]string, error) {
	files, err := c.sourceFiles(root, ".swift")
	if err != nil {
		return nil, err
	}
	if len(files) == 0 {
		return nil, fmt.Errorf("%s has no Swift sources under %s", c.Module, c.Path)
	}
	objects := filepath.Join(directory, "objects")
	interfaces := filepath.Join(directory, "interface")
	modules := filepath.Join(directory, "module")
	for _, path := range []string{objects, interfaces, modules} {
		if err := os.Mkdir(path, 0755); err != nil {
			return nil, err
		}
	}
	if len(c.Resources) > 0 {
		accessor, err := c.resources(ctx, env, chain, root, objects)
		if err != nil {
			return nil, err
		}
		files = append(files, accessor)
	}
	testing, err := importsTesting(files)
	if err != nil {
		return nil, err
	}
	command, work := chain.compileCommand(chain.swiftc, env.Workspace, directory, paths)
	binary := filepath.Join(work, "module", c.Module+".swiftmodule")
	shared, release, err := moduleCache(ctx, chain)
	if err != nil {
		return nil, err
	}
	defer release()
	object, err := filepath.Rel(env.Workspace, filepath.Join(work, "objects", c.Module+".o"))
	if err != nil {
		return nil, err
	}
	args := []string{
		"-c", "-wmo", "-parse-as-library", "-module-name", c.Module,
		"-emit-module-path", binary,
		// SourceKit indexes the editor's checkout. A producer's source
		// info embeds absolute paths and timestamps that do not travel.
		"-avoid-emit-module-source-info",
		"-module-cache-path", shared,
		"-o", object,
	}
	if c.Package == "" {
		stem := filepath.Join(work, "interface", c.Module)
		args = append(args, "-enable-library-evolution")
		// A public framework's interface ships, so the compiler verifies it
		// reloads. Implementation modules' interfaces are keys only:
		// clients read binary modules, and the compiler cannot yet reload
		// every interface it prints, such as C++ types or an isolated
		// deinit's.
		if !c.Public {
			args = append(args, "-no-verify-emitted-module-interface")
		}
		args = append(args,
			"-emit-module-interface-path", stem+".swiftinterface",
			"-emit-private-module-interface-path", stem+".private.swiftinterface",
			"-emit-package-module-interface-path", stem+".package.swiftinterface")
	}
	args = append(args, chain.swiftTarget...)
	args = append(args, c.swiftFlags(env.Workspace)...)
	if testing {
		args = append(args, chain.testing...)
	}
	importer, err := c.clangImporter(ctx, chain, env)
	if err != nil {
		return nil, err
	}
	args = append(args, importer...)
	for _, path := range paths {
		args = append(args, "-I", path)
	}
	if err := relativeSources(env.Workspace, files); err != nil {
		return nil, err
	}
	if err := c.swiftActions(ctx, env, command, args, files, work); err != nil {
		return nil, err
	}
	if err := (linking{Swift: true, Testing: testing}).write(objects); err != nil {
		return nil, err
	}
	// On Linux the driver also wraps the binary module into an object
	// beside it for a debugger, which no client reads and no library links.
	if err := os.Remove(filepath.Join(modules, c.Module+".o")); err != nil && !os.IsNotExist(err) {
		return nil, err
	}
	if c.Package != "" {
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

// compileC compiles a C or C++ module's sources and publishes its headers
// under a module map: its own, or the one SwiftPM's conventions would
// generate.
func (c compilation) compileC(ctx context.Context, env *task.Env, chain toolchain, root, directory string, paths []string) (map[string]string, error) {
	objects := filepath.Join(directory, "objects")
	interfaces := filepath.Join(directory, "interface")
	if err := os.Mkdir(objects, 0755); err != nil {
		return nil, err
	}
	if err := publishHeaders(c.Module, root, interfaces); err != nil {
		return nil, err
	}
	if err := c.compileCSources(ctx, env, chain, root, objects, paths); err != nil {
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

// compileCSources compiles the module's C and C++ sources, each into its
// own object under objects, and records that clang links them.
func (c compilation) compileCSources(ctx context.Context, env *task.Env, chain toolchain, root, objects string, paths []string) error {
	files, err := c.sourceFiles(root, ".c", ".cpp", ".cc", ".m", ".mm")
	if err != nil {
		return err
	}
	command, work := chain.compileCommand(chain.clang, env.Workspace, filepath.Dir(objects), paths)
	flags, err := c.cFlags(ctx, env, chain, root, paths)
	if err != nil {
		return err
	}
	var actions []task.Action
	for i, file := range files {
		source, err := filepath.Rel(env.Workspace, file)
		if err != nil {
			return err
		}
		args := append(slices.Clone(flags), "-c", source, "-o", filepath.Join(work, "objects", fmt.Sprintf("%03d-%s.o", i, filepath.Base(file))))
		if c.Package == "" {
			args = append(args, "-MD", "-MF", filepath.Join(work, fmt.Sprintf("headers-%d.d", i)))
		}
		if ext := filepath.Ext(file); ext == ".cpp" || ext == ".cc" || ext == ".mm" {
			args = append([]string{"-x", "c++", "-std=c++20"}, args...)
		}
		command.Args = args
		actions = append(actions, task.Action{
			Name: c.task() + "." + strings.TrimPrefix(file, root+"/"), Class: task.Compile,
			Command: command,
		})
	}
	if err := env.Execute(ctx, actions); err != nil {
		return err
	}
	if c.Package == "" {
		if err := c.headerReads(filepath.Dir(objects), len(files)); err != nil {
			return err
		}
	}
	return (linking{}).write(objects)
}

// cFlags are the flags a C or C++ module's sources compile with.
func (c compilation) cFlags(ctx context.Context, env *task.Env, chain toolchain, root string, paths []string) ([]string, error) {
	flags := append(slices.Clone(chain.clangTarget), "-fPIC", "-g", "-ffile-prefix-map="+env.Workspace+"=.")
	if c.Package == "" {
		flags = append(flags, "-Werror")
	}
	flags = append(flags, c.C...)
	if c.Sanitizer != "" {
		flags = append(flags, "-fsanitize="+c.Sanitizer)
	}
	flags = append(flags, "-I", filepath.Join(root, "include"), "-I", root, "-I", chain.include)
	for _, directory := range c.HeaderSearch {
		flags = append(flags, "-I", filepath.Join(root, directory))
	}
	for _, path := range paths {
		flags = append(flags, "-I", path)
	}
	for _, define := range c.Defines {
		flags = append(flags, "-D"+define)
	}
	if c.Skia != "" {
		tree, err := env.Tree(ctx, c.Skia)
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
	system, err := systemFlags(ctx, chain, c.system(), "--cflags")
	return append(flags, system...), err
}

// publishHeaders copies a C module's public headers to destination with a
// module.modulemap at its root.
func publishHeaders(module, root, destination string) error {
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
	case exists(filepath.Join(include, module+".h")):
		umbrella = fmt.Sprintf("umbrella header %q", module+".h")
	case exists(filepath.Join(include, module, module+".h")):
		umbrella = fmt.Sprintf("umbrella header %q", module+"/"+module+".h")
	case exists(filepath.Join(include, module)):
		umbrella = fmt.Sprintf("umbrella %q", module)
	default:
		umbrella = `umbrella "."`
	}
	contents := fmt.Sprintf("module %s {\n    %s\n    export *\n}\n", module, umbrella)
	return os.WriteFile(filepath.Join(destination, "module.modulemap"), []byte(contents), 0644)
}

func exists(path string) bool {
	_, err := os.Stat(path)
	return err == nil
}

// resources compiles a module's Metal shaders into default.metallib under
// objects/resources and returns the accessor that finds them beside the
// module's library.
func (c compilation) resources(ctx context.Context, env *task.Env, chain toolchain, root, objects string) (string, error) {
	resources := filepath.Join(objects, "resources")
	if err := os.MkdirAll(resources, 0755); err != nil {
		return "", err
	}
	var shaders []string
	for _, directory := range c.Resources {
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
			Name: c.task() + "." + filepath.Base(shader), Class: task.Compile,
			Command: process.Command{
				Path: "/usr/bin/xcrun", Args: []string{"-sdk", "macosx", "metal", "-c", shader, "-o", output},
				Dir: root, Env: chain.variables,
			},
		})
	}
	library := c.task() + ".metallib"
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
	if err := os.WriteFile(accessor, fmt.Appendf(nil, resourceAccessor, c.Module), 0644); err != nil {
		return "", err
	}
	return accessor, nil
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

// PackageTasks declares each third-party package's pinned sources as a
// tree.
func PackageTasks(packages []Package) []task.Task {
	var tasks []task.Task
	for _, pkg := range packages {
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
