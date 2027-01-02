package framework

import (
	"cmp"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/compile"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/compile/linux"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/compile/macos"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/compile/windows"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/skiainclude"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/wincross"
)

// dependency is one module a compile reads, as far as the compiler is
// concerned.
type dependency struct {
	Module string
	Kind   Kind
	// PkgConfig names a system library's pkg-config module, whose compiler
	// flags the compile takes where the role reads them.
	PkgConfig string
	// Contract reports whether its compile writes a contract.
	Contract bool
}

// contract reports whether module's compile writes what its interface tells a
// client, less what only names the compiler, as "contract": on macOS, where
// Xcode's patch releases differ between hosts, for a first-party framework
// whose clients key on its interface.
func (build Build) contract(module Module) bool {
	return build.Role == role.MacOS && module.Kind == Library && module.Package == "" &&
		!build.Configuration.Bundled && len(build.Configuration.PackageOptimization) == 0
}

// compilation describes one module's compile on one role in one
// configuration: everything its plan reads of the declarations. Its settings
// are the ones that apply on the role's platform, in declared order, with no
// trace of the other platforms'.
type compilation struct {
	variant
	Module  string
	Kind    Kind
	Package string
	// Path is the module's directory in the checkout or its package's tree;
	// Exclude removes paths from it.
	Path    string
	Exclude []string
	// The module's own Swift settings.
	Upcoming     []string
	Experimental []string
	Cxx          bool
	SwiftDefines []string
	Flags        []string
	Public       bool
	Client       bool
	Contract     bool
	// Header writes a Swift library's C++ header beside its interface.
	Header bool
	// SuppliesEntry leaves a test runner's main to the suite's sources.
	SuppliesEntry bool
	// The module's own C and C++ settings. Include is the directory of a
	// pinned submodule its sources include from, relative to the checkout,
	// and HeaderSearch the others, relative to Path. PublicHeaders is the
	// directory it publishes to its importers, relative to Path.
	Defines       []string
	Include       string
	HeaderSearch  []string
	PublicHeaders string
	// The configuration's flags.
	Swift         []string
	BinaryImports bool
	Bundled       bool
	Separate      bool
	LTO           string
	Profile       string
	StaticTesting string
	C             []string
	Sanitizer     string
	// Dependencies are the modules on its search paths, lowest first, and
	// Skia the prebuilt whose headers it reads.
	Dependencies []dependency
	Skia         string
	// Hermes is the tree whose headers it reads, and Dispatch whether it
	// reads libdispatch's.
	Hermes   string
	Dispatch bool
}

// compilation resolves module's compile.
func (build Build) compilation(module Module) compilation {
	platform := build.Platform()
	c := compilation{
		variant: build.variant(), Module: module.Name, Kind: module.Kind, Package: module.Package,
		Path: module.Path, Exclude: settings(module.Exclude, platform),
		Upcoming: module.Upcoming, Experimental: module.Experimental, Cxx: module.Cxx,
		SwiftDefines: settings(module.SwiftDefines, platform), Flags: module.Flags,
		Public: module.Public, Client: module.Client, Contract: build.contract(module), SuppliesEntry: module.SuppliesEntry,
		Header:  module.Kind == Library && module.CompatibilityHeader,
		Defines: settings(module.Defines, platform), HeaderSearch: module.HeaderSearch,
		PublicHeaders: cmp.Or(module.PublicHeaders, "include"),
		Swift:         build.Configuration.Swift, C: build.Configuration.C, Sanitizer: build.Configuration.Sanitizer,
	}
	c.LTO = build.Configuration.LTO
	if c.Kind == Library && c.Package == "" {
		c.Profile, c.Separate = build.Configuration.Profile, build.Configuration.Separate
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
			c.BinaryImports = true
			switch {
			case !c.Public:
				// It lays out the public frameworks' types directly. Swift
				// 6.4.4 asserts when a body that does so goes to a client,
				// so its clients take its layouts and no bodies.
				c.Bundled, c.Swift = true, append(slices.Clone(c.Swift), "-disable-cmo")
			case !module.HiddenStorage:
				c.Swift = slices.Concat(build.Configuration.PackageOptimization, c.Swift)
			}
		}
		if c.Kind == Library && !c.Public && !c.Client && build.Configuration.PrivateNames {
			c.Flags = append(slices.Clone(c.Flags), "-module-abi-name", "Bitmeadow_"+c.Module)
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
		entry := dependency{Module: name, Kind: imported.Kind, Contract: build.contract(imported)}
		if platform == Linux && imported.Kind == SystemLibrary {
			entry.PkgConfig = imported.PkgConfig
		}
		c.Dependencies = append(c.Dependencies, entry)
	}
	reached := append([]string{module.Name}, names...)
	if build.usesSkia(reached...) {
		c.Skia = build.Skia
	}
	if build.usesHermes(reached...) {
		c.Hermes = build.Hermes
	}
	c.Dispatch = slices.ContainsFunc(reached, func(name string) bool { return build.Graph.Module(name).Dispatch })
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
	for _, tree := range []string{c.Skia, c.Hermes} {
		if tree != "" {
			needs = append(needs, tree)
		}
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

// loaded are the slots the compiler loads from each dependency, in the order
// it searches them: a Swift framework's binary module, which @testable
// imports need and which holds what textual interfaces do not yet round-trip,
// and a C or system module's headers and module map. A C module loads no
// Swift module: of a Swift framework it reads the C++ header, which lies
// beside the interface.
func (c compilation) loaded() []compile.Import {
	var imports []compile.Import
	for _, dependency := range c.Dependencies {
		slot := "interface"
		if dependency.Kind == Library && c.Kind != CLibrary {
			slot = "module"
		}
		imports = append(imports, compile.Import{Module: dependency.Module, Producer: c.compileTask(dependency.Module), Slot: slot})
	}
	slices.SortFunc(imports, func(a, b compile.Import) int { return cmp.Compare(a.Producer, b.Producer) })
	return imports
}

// keyed are the slots the compile's key reads. A framework keys on its
// dependencies' interfaces though it loads their binary modules: library
// evolution keeps a framework binary-compatible while its interface is
// unchanged. A program is no framework: it imports its dependencies
// @testable and keys on exactly what it loads.
func (c compilation) keyed() []compile.Import {
	imports := c.loaded()
	// Shipping code can inline and use layouts across modules inside
	// Bitmeadow. Only the loaded modules capture these changes.
	if c.program() || c.BinaryImports {
		return imports
	}
	for i, imported := range imports {
		imports[i].Slot = "interface"
		if slices.ContainsFunc(c.Dependencies, func(d dependency) bool { return d.Module == imported.Module && d.Contract }) {
			imports[i].Slot = "contract"
		}
	}
	return imports
}

// reads are the slots the compile loads or keys on, by the task that writes
// them. No compile reads another's objects.
func (c compilation) reads() map[string][]string {
	reads := map[string][]string{}
	for _, imported := range append(c.loaded(), c.keyed()...) {
		if !slices.Contains(reads[imported.Producer], imported.Slot) {
			reads[imported.Producer] = append(reads[imported.Producer], imported.Slot)
		}
	}
	return reads
}

// executors run a plan on each role's host. A compile's recipe is the package
// that does, which is given the plan its key holds and nothing else.
var executors = map[string]struct {
	recipe string
	run    func(context.Context, *task.Env, string, compile.Plan) (map[string]string, error)
}{
	role.Linux:   {identity.Module + "/internal/compile/linux", linux.Run},
	role.MacOS:   {identity.Module + "/internal/compile/macos", macos.Run},
	role.Windows: {identity.Module + "/internal/compile/windows", windows.Run},
}

// planned gives t the key inputs derive returns, whose first argument is a
// plan, and a run of that plan. Its recipe is the role's executor. The key
// holds the plan as the executor is given it: what this package does to derive
// one reaches an output only through it.
func (build Build) planned(t task.Task, derive func(context.Context, *task.Env) (identity.Inputs, error)) task.Task {
	executor := executors[build.Role]
	t.Recipe = executor.recipe
	var mu sync.Mutex
	var keyed string
	t.Inputs = func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
		inputs, err := derive(ctx, env)
		if err != nil {
			return inputs, err
		}
		mu.Lock()
		defer mu.Unlock()
		keyed = inputs.Arguments[0]
		return inputs, nil
	}
	t.Run = func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
		mu.Lock()
		encoded := keyed
		mu.Unlock()
		if encoded == "" {
			return nil, fmt.Errorf("%s runs without a key", t.Name)
		}
		var plan compile.Plan
		if err := json.Unmarshal([]byte(encoded), &plan); err != nil {
			return nil, err
		}
		return executor.run(ctx, env, directory, plan)
	}
	return t
}

// root states the root the plan's commands see on Linux, and their
// environment. Another role's host has one of each for every plan.
func (v variant) root(plan *compile.Plan, chain toolchain) {
	if v.Role != role.Linux {
		return
	}
	plan.Layers, plan.Variables = linuxroot.Compile.Layers, chain.variables
	for _, mount := range linuxroot.Compile.Mounts {
		plan.Mounts = append(plan.Mounts, compile.Mount{Tree: mount.Tree, Target: mount.Target})
	}
	if v.Target == Windows {
		plan.Binds = []compile.Bind{{Source: wincross.Directory, Target: wincross.Mount}}
	}
}

// compileInputs are the compile's key inputs: its plan, its sources, and the
// digests of the dependency slots it keys on.
func (build Build) compileInputs(ctx context.Context, env *task.Env, module Module, c compilation) (identity.Inputs, error) {
	sources, consumed, err := build.sources(ctx, env, module)
	if err != nil {
		return identity.Inputs{}, err
	}
	for _, imported := range c.keyed() {
		if err := Consume(env, consumed, imported.Slot, imported.Producer); err != nil {
			return identity.Inputs{}, err
		}
	}
	for _, tree := range []string{c.Skia, c.Hermes} {
		if tree != "" {
			if err := Consume(env, consumed, "tree", tree); err != nil {
				return identity.Inputs{}, err
			}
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
	arguments, err := build.CompileArguments(env.Baseline, module, sources, reader(env.Workspace))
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
	if c.Contract {
		outputs, early = append(outputs, "contract"), append(early, "contract")
	}
	return build.compiled(module, c, task.Task{Outputs: outputs, Early: early})
}

// compiled completes t, the task of the compile c of module.
func (build Build) compiled(module Module, c compilation, t task.Task) task.Task {
	t.Name, t.Needs, t.Reads = c.task(), c.needs(), c.reads()
	t.Role, t.Group, t.Configuration = build.Role, build.Configuration.Group, build.Configuration.Name
	return build.checked(module, c, build.built(build.planned(t, func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
		return build.compileInputs(ctx, env, module, c)
	})))
}

// objects compiles an executable's or a test suite's sources into the
// objects its link reads. Compiling apart from linking lets the objects
// outlive a change that only its libraries' code saw: the compile keys on
// what the compiler loads, the link on the objects and the libraries.
func (build Build) objects(module Module) task.Task {
	return build.compiled(module, build.compilation(module), task.Task{Outputs: []string{"objects"}})
}

// The extensions of the sources a compiler takes.
var (
	swiftSources = []string{".swift"}
	clangSources = []string{".c", ".cpp", ".cc", ".m", ".mm"}
)

// sourcePaths are the files of held, the sources of the compile's key, that
// lie in the module's directory with one of extensions, outside its
// exclusions. They are named from the directory, in the order a walk of it
// meets them.
func (c compilation) sourcePaths(held []identity.Source, extensions []string) []string {
	var paths []string
	for _, source := range held {
		name, inside := strings.CutPrefix(source.Path, c.Path+"/")
		excluded := slices.ContainsFunc(c.Exclude, func(exclusion string) bool {
			return name == exclusion || strings.HasPrefix(name, exclusion+"/")
		})
		if inside && !excluded && slices.Contains(extensions, path.Ext(name)) {
			paths = append(paths, name)
		}
	}
	slices.SortFunc(paths, func(a, b string) int { return slices.Compare(strings.Split(a, "/"), strings.Split(b, "/")) })
	return paths
}

// evident reports whether the compile checks which modules its sources
// import: a third-party module's are its package's own.
func (c compilation) evident() bool { return c.Package == "" && c.Kind != SystemLibrary }

// reader opens files of the checkout by their path in it.
func reader(workspace string) func(string) ([]byte, error) {
	return func(name string) ([]byte, error) {
		return os.ReadFile(filepath.Join(workspace, filepath.FromSlash(name)))
	}
}

// CompileArguments are the arguments module's compile has in its key when held
// are its sources, each of which read opens by its path in the checkout. The
// checkout itself may hold others.
func (build Build) CompileArguments(baseline role.Baseline, module Module, held []identity.Source, read func(string) ([]byte, error)) ([]string, error) {
	plan, err := build.compilation(module).plan(baseline, held, read)
	if err != nil {
		return nil, err
	}
	return described(plan)
}

// plan states the compile for any host of its role. held are the sources of
// its key, which read opens.
func (c compilation) plan(baseline role.Baseline, held []identity.Source, read func(string) ([]byte, error)) (compile.Plan, error) {
	directory := path.Join(compile.Checkout, c.Path)
	plan := compile.Plan{Task: c.task()}
	if c.Package != "" {
		plan.Trees = append(plan.Trees, PackageTask(c.Package))
		directory = path.Join(compile.Tree(PackageTask(c.Package)), c.Path)
	}
	if c.Kind == SystemLibrary {
		plan.Archives = []compile.Archive{{Slot: "interface", Directory: directory}}
		return plan, nil
	}
	plan.Imports, plan.Evidence = c.loaded(), c.evident()
	for _, tree := range []string{c.Skia, c.Hermes} {
		if tree != "" {
			plan.Trees = append(plan.Trees, tree)
		}
	}
	chain := c.planned(baseline)
	if c.StaticTesting != "" {
		plan.Trees = append(plan.Trees, c.StaticTesting)
		chain.testing = append([]string{"-I", compile.Tree(c.StaticTesting)}, chain.testing...)
	}
	c.root(&plan, chain)
	sources := func(extensions []string) compile.Source {
		if c.Package != "" {
			return compile.Source{Directory: directory, Extensions: extensions, Exclude: c.Exclude}
		}
		return compile.Source{Directory: directory, Paths: c.sourcePaths(held, extensions)}
	}
	objects := compile.Archive{Slot: "objects", Directory: compile.Task + "/objects"}
	plan.Directories = []string{"objects"}
	plan.Sources = sources(swiftSources)
	switch {
	case c.Kind == Library:
		err := c.planLibrary(&plan, chain, read, objects)
		return plan, err
	case c.program() && len(plan.Sources.Paths) > 0:
		err := c.planProgram(&plan, chain, objects)
		return plan, err
	case c.Kind == CLibrary:
		plan.Headers = &compile.Headers{Module: c.Module, Directory: path.Join(directory, c.PublicHeaders), To: "interface"}
		plan.Archives = []compile.Archive{{Slot: "interface", Directory: compile.Task + "/interface"}}
	}
	// A C module, or a C program.
	plan.Sources = sources(clangSources)
	plan.Lists = c.lists(clangLists)
	plan.Files = []compile.File{linking{}.file()}
	plan.Archives = append(plan.Archives, objects)
	plan.Clang = &compile.Clang{
		Path: chain.clang, Args: c.clangFlags(chain, directory), Cxx: cxxSources,
		// CodeView's S_OBJNAME bypasses Clang's source prefix maps.
		NamesObject: c.Role == role.Windows,
	}
	return plan, nil
}

// sourcesPerFrontend is how many of a library's sources one frontend compiles
// when each has an object of its own. The count of frontends follows from the
// sources alone, never from the host's processors. Every frontend loads the
// module's imports again, which this many sources outweigh.
const sourcesPerFrontend = 16

// objectPaths are where sources compile to when each has an object of its
// own: numbered in source order, which is the order they link in.
func objectPaths(sources []string) []string {
	written := make([]string, len(sources))
	for i, source := range sources {
		written[i] = fmt.Sprintf("%s/objects/%03d-%s.o", compile.Out, i, strings.TrimSuffix(path.Base(source), ".swift"))
	}
	return written
}

// planLibrary states a Swift library's compile.
func (c compilation) planLibrary(plan *compile.Plan, chain toolchain, read func(string) ([]byte, error), objects compile.Archive) error {
	args := []string{
		"-c", "-parse-as-library", "-module-name", c.Module,
		"-emit-module-path", compile.Task + "/module/" + c.Module + ".swiftmodule",
		// SourceKit indexes the editor's checkout. A producer's source
		// info embeds absolute paths and timestamps that do not travel.
		"-avoid-emit-module-source-info",
		"-module-cache-path", compile.Modules,
	}
	var written []string
	if c.Separate {
		written = objectPaths(plan.Sources.Paths)
		frontends := (len(written) + sourcesPerFrontend - 1) / sourcesPerFrontend
		args = append(args, "-enable-batch-mode", "-driver-batch-count", strconv.Itoa(frontends))
	} else {
		args = append(args, "-wmo", "-o", compile.Out+"/objects/"+c.Module+".o")
	}
	interfaces := compile.Task + "/interface"
	if c.Package == "" && !c.Bundled {
		stem := interfaces + "/" + c.Module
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
	} else {
		// A third-party or bundled module has no interface: clients
		// compile against its binary module.
		interfaces = compile.Task + "/module"
	}
	if c.Header {
		args = append(args, "-emit-clang-header-path", interfaces+"/"+c.Module+"-Swift.h")
	}
	args = append(args, chain.swiftTarget...)
	args = append(args, chain.swiftLibrary...)
	args = append(args, c.swiftFlags(chain)...)
	args = append(args, chain.swiftMap...)
	args = append(args, chain.swiftCodegen...)
	// No third-party library, whose sources the plan leaves for the run to
	// find, imports Swift Testing.
	files := make([]string, len(plan.Sources.Paths))
	for i, source := range plan.Sources.Paths {
		files[i] = path.Join(c.Path, source)
	}
	testing, err := importsTesting(files, read)
	if err != nil {
		return err
	}
	if testing {
		args = append(args, chain.testing...)
	}
	if c.Profile != "" {
		plan.Fetched = []compile.Fetched{{Producer: c.Profile, Slot: "profile", Path: "profdata"}}
		args = append(args, "-Xfrontend", "-ir-profile-use="+compile.Task+"/profdata")
	}
	args = append(args, c.clangImporter(chain)...)
	plan.Lists = c.lists(swiftLists)
	plan.Directories = append(plan.Directories, "interface", "module")
	plan.Files = []compile.File{linking{Swift: true, Testing: testing}.file()}
	// The driver on Linux also wraps the binary module into an object
	// beside it for a debugger, which no client reads and no library
	// links. The compiler describes a resilient module's ABI, which no
	// client reads either: the public baselines come from an extraction
	// of their own.
	plan.Discarded, plan.Contract = []string{"module/" + c.Module + ".o", "module/" + c.Module + ".abi.json"}, c.Contract
	plan.Archives = []compile.Archive{
		{Slot: "interface", Directory: interfaces, Early: true},
		{Slot: "module", Directory: compile.Task + "/module", Early: true},
		objects,
	}
	if err := c.planSwift(plan, chain, args, written); err != nil {
		return err
	}
	// Clients compile against the module while its object still compiles,
	// where a frontend of its own writes it.
	if slices.ContainsFunc(plan.Commands, func(command compile.Command) bool { return command.Name == moduleCommand }) {
		plan.Emits = moduleCommand
	}
	return nil
}

// planProgram states the compile of an executable's or a test suite's Swift
// sources, each into an object of its own, beside the module the debugger
// reads.
func (c compilation) planProgram(plan *compile.Plan, chain toolchain, objects compile.Archive) error {
	name := programModule(c.Module)
	args := append([]string{"-c", "-module-name", name}, chain.swiftTarget...)
	args = append(args, "-module-cache-path", compile.Modules)
	args = append(args, c.swiftFlags(chain)...)
	args = append(args, chain.swiftMap...)
	args = append(args, c.clangImporter(chain)...)
	sources := plan.Sources.Paths
	library := c.Kind == TestSuite || !slices.ContainsFunc(sources, func(source string) bool { return path.Base(source) == "main.swift" })
	if c.Kind == TestSuite {
		source := entryPoint
		if c.SuppliesEntry {
			source = ""
		}
		if backtracesAbort(c.variant, c.Sanitizer) {
			// Its own abort precedes libc's for the Swift runtime.
			source += backtracedAbort
		}
		const entry = "entry.swift"
		plan.Files, plan.Sources.Files = []compile.File{{Path: entry, Contents: source}}, []string{entry}
		sources = append(slices.Clone(sources), entry)
		args = append(args, chain.testing...)
	}
	if library {
		args = append(args, "-parse-as-library")
	}
	// Under LTO each object holds bitcode.
	written := objectPaths(sources)
	// Only the program's objects and debugger module reach the link.
	args = append(args, "-emit-module-path", compile.Task+"/objects/"+name+".swiftmodule",
		"-avoid-emit-module-source-info",
		"-Xfrontend", "-no-serialize-debugging-options")
	plan.Lists = c.lists(swiftLists)
	plan.Files = append(plan.Files, linking{Swift: true, Testing: c.Kind == TestSuite}.file())
	plan.Archives = []compile.Archive{objects}
	return c.planSwift(plan, chain, args, written)
}

// swiftFlags are the flags the module's Swift compiles with.
func (c compilation) swiftFlags(chain toolchain) []string {
	// A cached object outlives the compiler's module cache. Keep source
	// debug information, but omit references to ephemeral Clang modules:
	// their IDs include the extraction times of imported headers.
	// Each compile starts with an empty object directory. The LLVM
	// incremental hash includes unmapped paths and has no reader here.
	flags := append([]string{"-swift-version", "6"}, chain.swiftDebug()...)
	flags = append(flags,
		"-debug-prefix-map", compile.Checkout+"=.",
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
		flags = append(flags, "-package-name", "BitmeadowClient", "-strict-memory-safety", "-warnings-as-errors", "-Werror", "StrictLanguageFeatures")
	} else if c.Package == "" {
		flags = append(flags,
			"-package-name", "Bitmeadow",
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

// cxxSources are the flags that come before a C++ source's others.
var cxxSources = []string{"-x", "c++", "-std=c++20"}

// headerLists name the lists of a plan that reach headers only the host can
// find: Skia's, of which a platform's prebuilt carries some, and the system
// libraries', which pkg-config names.
type headerLists struct {
	skia, system string
	// prefix hands each argument to the Clang a Swift compiler imports with.
	prefix string
}

var (
	swiftLists = headerLists{skia: "skia", system: "system", prefix: "-Xcc"}
	clangLists = headerLists{skia: "clang.skia", system: "clang.system"}
)

// arguments stand for the lists in a command.
func (names headerLists) arguments() []string {
	return []string{compile.List(names.skia), compile.List(names.system)}
}

// lists are the ones the compile's arguments name.
func (c compilation) lists(names headerLists) map[string]compile.Expansion {
	lists := map[string]compile.Expansion{}
	if c.Skia != "" {
		headers := compile.Expansion{Option: "-isystem", Prefix: names.prefix}
		for _, directory := range skiainclude.Directories {
			headers.Directories = append(headers.Directories, compile.Tree(c.Skia)+"/"+directory)
		}
		lists[names.skia] = headers
	}
	if system := c.system(); len(system) > 0 {
		lists[names.system] = compile.Expansion{Packages: system, Prefix: names.prefix}
	}
	return lists
}

// clangImporter are the flags that let Swift import C and C++ modules, the
// toolchain's headers, Skia's when anything imported reads them, and the
// system libraries' include paths, and those that reach the modules it
// imports.
func (c compilation) clangImporter(chain toolchain) []string {
	flags := []string{"-Xcc", "-I" + chain.include}
	if c.Skia != "" {
		flags = append(flags, compile.List(swiftLists.skia), "-Xcc", "-DSK_GRAPHITE")
	}
	if c.Hermes != "" {
		flags = append(flags, "-Xcc", "-I"+compile.Tree(c.Hermes)+"/"+hermesInclude)
	}
	if len(c.system()) > 0 {
		flags = append(flags, compile.List(swiftLists.system))
	}
	for _, imported := range c.loaded() {
		flags = append(flags, "-I", compile.Imported(imported.Producer))
	}
	return flags
}

// clangFlags are the flags the sources of a C or C++ module in directory
// compile with.
func (c compilation) clangFlags(chain toolchain, directory string) []string {
	flags := slices.Clone(chain.clangTarget)
	if chain.platform != Windows {
		// A COFF image relocates without position-independent code.
		flags = append(flags, "-fPIC")
	}
	flags = append(flags, "-g", "-ffile-prefix-map="+compile.Checkout+"=.")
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
	flags = append(flags, "-I", path.Join(directory, c.PublicHeaders), "-I", directory, "-I", chain.include)
	if c.Include != "" {
		flags = append(flags, "-I", compile.Checkout+"/"+c.Include)
	}
	for _, searched := range c.HeaderSearch {
		flags = append(flags, "-I", path.Join(directory, searched))
	}
	for _, imported := range c.loaded() {
		flags = append(flags, "-I", compile.Imported(imported.Producer))
	}
	flags = append(flags, c.Flags...)
	for _, define := range c.Defines {
		flags = append(flags, "-D"+define)
	}
	if c.Skia != "" {
		flags = append(flags, compile.List(clangLists.skia), "-DSK_GRAPHITE")
	}
	if c.Hermes != "" {
		flags = append(flags, "-I", compile.Tree(c.Hermes)+"/"+hermesInclude)
	}
	if c.Dispatch && chain.dispatch != "" {
		flags = append(flags, "-isystem", chain.dispatch)
	}
	if len(c.system()) > 0 {
		flags = append(flags, compile.List(clangLists.system))
	}
	return flags
}

// linking is what a compile tells the link of its objects: which driver
// links them, and whether they need Swift Testing's library.
type linking struct {
	Swift   bool `json:"swift"`
	Testing bool `json:"testing"`
}

// linkingFile holds a compile's linking facts among its objects.
const linkingFile = "link.json"

// file is where a compile leaves the facts.
func (facts linking) file() compile.File {
	return compile.File{Path: "objects/" + linkingFile, Contents: fmt.Sprintf(`{"swift":%t,"testing":%t}`, facts.Swift, facts.Testing)}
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

func exists(path string) bool {
	_, err := os.Stat(path)
	return err == nil
}
