package framework

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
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
	// Exclude removes paths from it.
	Path    string   `json:"path"`
	Exclude []string `json:"exclude,omitempty"`
	// The module's own Swift settings.
	Upcoming     []string `json:"upcoming,omitempty"`
	Experimental []string `json:"experimental,omitempty"`
	Cxx          bool     `json:"cxx,omitempty"`
	SwiftDefines []string `json:"swiftDefines,omitempty"`
	Flags        []string `json:"flags,omitempty"`
	Public       bool     `json:"public,omitempty"`
	Client       bool     `json:"client,omitempty"`
	// SuppliesEntry leaves a test runner's main to the suite's sources.
	SuppliesEntry bool `json:"suppliesEntry,omitempty"`
	// The module's own C and C++ settings. Include is the directory of a
	// pinned submodule its sources include from, relative to the checkout.
	Defines []string `json:"defines,omitempty"`
	Include string   `json:"include,omitempty"`
	// The configuration's flags.
	Swift         []string `json:"swift"`
	BinaryImports bool     `json:"binaryImports,omitempty"`
	Bundled       bool     `json:"bundled,omitempty"`
	LTO           string   `json:"lto,omitempty"`
	Profile       string   `json:"profile,omitempty"`
	StaticTesting string   `json:"staticTesting,omitempty"`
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
		Path: module.Path, Exclude: settings(module.Exclude, platform),
		Upcoming: module.Upcoming, Experimental: module.Experimental, Cxx: module.Cxx,
		SwiftDefines: settings(module.SwiftDefines, platform), Flags: module.Flags,
		Public: module.Public, Client: module.Client, SuppliesEntry: module.SuppliesEntry,
		Defines: settings(module.Defines, platform),
		Swift:   build.Configuration.Swift, C: build.Configuration.C, Sanitizer: build.Configuration.Sanitizer,
	}
	c.LTO = build.Configuration.LTO
	if c.Kind == Library && c.Package == "" {
		c.Profile = build.Configuration.Profile
	}
	if (c.Kind == Library || c.program()) && c.Package == "" {
		c.StaticTesting = build.Configuration.Testing
	}
	if module.Checkout != (Checkout{}) {
		c.Include = module.Checkout.Path()
	}
	if c.Kind == Library || c.program() {
		if !build.Configuration.DisableTesting {
			c.Swift = append([]string{"-enable-testing"}, c.Swift...)
		}
		if c.Kind == Library && c.Package == "" && !c.Client && len(build.Configuration.PackageOptimization) != 0 {
			if !module.HiddenStorage {
				c.Swift = slices.Concat(build.Configuration.PackageOptimization, c.Swift)
			}
			c.BinaryImports = true
		}
		if c.Kind == Library && !c.Public && !c.Client && build.Configuration.PrivateNames {
			c.Flags = append(slices.Clone(c.Flags), "-module-abi-name", "Nucleus_"+c.Module)
		}
		if c.Kind == Library && c.Package == "" && build.Configuration.Bundled {
			c.Bundled, c.BinaryImports = true, true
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
	if c.Profile != "" {
		needs = append(needs, c.Profile)
	}
	if c.StaticTesting != "" {
		needs = append(needs, c.StaticTesting)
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

// reads are the slots the compile loads or keys on, by the task that writes
// them. No compile reads another's objects.
func (c compilation) reads() map[string][]string {
	reads := map[string][]string{}
	for producer, slot := range c.loaded() {
		reads[producer] = []string{slot}
	}
	for producer, slot := range c.keyed() {
		if !slices.Contains(reads[producer], slot) {
			reads[producer] = append(reads[producer], slot)
		}
	}
	return reads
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
	if c.Profile != "" {
		if err := Consume(env, consumed, "profile", c.Profile); err != nil {
			return identity.Inputs{}, err
		}
	}
	if c.StaticTesting != "" {
		if err := Consume(env, consumed, "tree", c.StaticTesting); err != nil {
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
	var early []string
	if module.Kind == Library {
		early = []string{"interface", "module"}
	}
	return build.checked(module, c, build.built(task.Task{
		Name: c.task(), Role: build.Role, Group: build.Configuration.Group, Configuration: build.Configuration.Name,
		Needs: c.needs(), Reads: c.reads(), Recipe: recipe, Outputs: outputs, Early: early,
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			return build.compileInputs(ctx, env, module, c)
		},
		Run: c.run,
	}))
}

// objects compiles an executable's or a test suite's sources into the
// objects its link reads. Compiling apart from linking lets the objects
// outlive a change that only its libraries' code saw: the compile keys on
// what the compiler loads, the link on the objects and the libraries.
func (build Build) objects(module Module) task.Task {
	c := build.compilation(module)
	return build.checked(module, c, build.built(task.Task{
		Name: c.task(), Role: build.Role, Group: build.Configuration.Group, Configuration: build.Configuration.Name,
		Needs: c.needs(), Reads: c.reads(), Recipe: recipe, Outputs: []string{"objects"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			return build.compileInputs(ctx, env, module, c)
		},
		Run: c.run,
	}))
}

// run compiles the module as described.
func (c compilation) run(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
	chain, err := newToolchain(ctx, env, c.variant, directory)
	if err != nil {
		return nil, err
	}
	if err := chain.staticTesting(ctx, env, c.StaticTesting); err != nil {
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
		found, err := chain.pkgConfig(name, query)
		if err != nil {
			return nil, err
		}
		flags = append(flags, found...)
	}
	return flags, nil
}

// compileCommand runs a compiler from the checkout, which every source is
// named from. DWARF records imported header and module paths and ASan
// records the object name, and each lies in the task's directory, which
// is the same for every execution of the task in a checkout. The prefix
// maps take the checkout's own location out of what remains.
func (chain toolchain) compileCommand(compiler, workspace string) process.Command {
	return chain.command(compiler, workspace)
}

// fromCheckout names a path of the checkout as a compile run there reads
// it. A sanitizer's report and the name of an unnamed type carry a header's
// path as the compiler was given it, which no prefix map rewrites, so clang
// is given none that names where the checkout is. The spelling is the one
// the prefix map gives an absolute path.
func fromCheckout(workspace, path string) string {
	if relative, err := filepath.Rel(workspace, path); err == nil && filepath.IsLocal(relative) {
		return "." + string(filepath.Separator) + relative
	}
	return path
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
func (c compilation) swiftFlags(workspace string, chain toolchain) []string {
	// A cached object outlives the compiler's module cache. Keep source
	// debug information, but omit references to ephemeral Clang modules:
	// their IDs include the extraction times of imported headers.
	// Each compile starts with an empty object directory. The LLVM
	// incremental hash includes unmapped paths and has no reader here.
	flags := append([]string{"-swift-version", "6"}, chain.swiftDebug()...)
	flags = append(flags,
		"-debug-prefix-map", workspace+"=.",
		"-Xfrontend", "-disable-incremental-llvm-codegen",
		"-Xfrontend", "-no-clang-module-breadcrumbs")
	flags = append(flags, c.Swift...)
	if c.LTO != "" {
		flags = append(flags, "-lto="+c.LTO)
	}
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
	}
	flags = append(flags, c.Flags...)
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
	testing, err := importsTesting(files)
	if err != nil {
		return nil, err
	}
	command := chain.compileCommand(chain.swiftc, env.Workspace)
	binary := filepath.Join(directory, "module", c.Module+".swiftmodule")
	shared, release, err := moduleCache(ctx, env, chain)
	if err != nil {
		return nil, err
	}
	defer release()
	object, err := filepath.Rel(env.Workspace, filepath.Join(directory, "objects", c.Module+".o"))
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
	if c.Package == "" && !c.Bundled {
		stem := filepath.Join(directory, "interface", c.Module)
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
	args = append(args, chain.swiftLibrary...)
	args = append(args, c.swiftFlags(env.Workspace, chain)...)
	args = append(args, chain.swiftMap...)
	args = append(args, chain.swiftCodegen...)
	if testing {
		args = append(args, chain.testing...)
	}
	if c.Profile != "" {
		// The sandbox shows the task's directory and not the store.
		path, err := env.Fetch(ctx, c.Profile, "profile")
		if err != nil {
			return nil, err
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return nil, err
		}
		profile := filepath.Join(directory, "profdata")
		if err := os.WriteFile(profile, data, 0644); err != nil {
			return nil, err
		}
		args = append(args, "-Xfrontend", "-ir-profile-use="+profile)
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
	if c.Package != "" || c.Bundled {
		// A third-party or bundled module has no interface: clients
		// compile against its binary module.
		interfaces = modules
	}
	result := map[string]string{
		"interface": filepath.Join(directory, "interface.tar"),
		"module":    filepath.Join(directory, "module.tar"),
	}
	written := false
	write := func() error {
		// The driver on Linux also wraps the binary module into an object
		// beside it for a debugger, which no client reads and no library
		// links. The compiler describes a resilient module's ABI, which no
		// client reads either: the public baselines come from an extraction
		// of their own.
		for _, unread := range []string{".o", ".abi.json"} {
			if err := os.Remove(filepath.Join(modules, c.Module+unread)); err != nil && !os.IsNotExist(err) {
				return err
			}
		}
		written = true
		return errors.Join(archive.Write(interfaces, result["interface"]), archive.Write(modules, result["module"]))
	}
	// Clients compile against the module while its object still compiles.
	offer := func(context.Context, io.Writer) error {
		if err := write(); err != nil {
			return err
		}
		return env.Offer(maps.Clone(result))
	}
	if err := c.swiftActions(ctx, env, command, args, files, directory, offer); err != nil {
		return nil, err
	}
	if !written {
		if err := write(); err != nil {
			return nil, err
		}
	}
	if err := (linking{Swift: true, Testing: testing}).write(objects); err != nil {
		return nil, err
	}
	result["objects"] = filepath.Join(directory, "objects.tar")
	return result, archive.Write(objects, result["objects"])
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
	command, work := chain.compileCommand(chain.clang, env.Workspace), filepath.Dir(objects)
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
		object := fmt.Sprintf("%03d-%s.o", i, filepath.Base(file))
		args := append(slices.Clone(flags), "-c", source, "-o", filepath.Join(work, "objects", object))
		if c.Role == role.Windows {
			// CodeView's S_OBJNAME bypasses Clang's source prefix maps.
			args = append(args, "-Xclang", "-object-file-name="+object)
		}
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
	flags := slices.Clone(chain.clangTarget)
	if chain.platform != Windows {
		// A COFF image relocates without position-independent code.
		flags = append(flags, "-fPIC")
	}
	flags = append(flags, "-g", "-ffile-prefix-map="+env.Workspace+"=.")
	flags = append(flags, chain.clangMap...)
	if c.Package == "" {
		flags = append(flags, "-Werror")
	}
	flags = append(flags, c.C...)
	if mode, ok := strings.CutPrefix(c.LTO, "llvm-"); ok {
		flags = append(flags, "-flto="+mode)
	}
	if c.Sanitizer != "" {
		flags = append(flags, "-fsanitize="+c.Sanitizer)
	}
	flags = append(flags, "-I", filepath.Join(root, "include"), "-I", root, "-I", chain.include)
	if c.Include != "" {
		flags = append(flags, "-I", filepath.Join(env.Workspace, c.Include))
	}
	for _, path := range paths {
		flags = append(flags, "-I", path)
	}
	flags = append(flags, c.Flags...)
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
	if err != nil {
		return nil, err
	}
	flags = append(flags, system...)
	// Clang is given no path that names where the checkout is.
	for i, flag := range flags {
		if path, joined := strings.CutPrefix(flag, "-I"); joined && filepath.IsAbs(path) {
			flags[i] = "-I" + fromCheckout(env.Workspace, path)
		} else if filepath.IsAbs(flag) {
			flags[i] = fromCheckout(env.Workspace, flag)
		}
	}
	return flags, nil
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
