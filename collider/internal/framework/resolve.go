package framework

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/wincross"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/winroot"
)

const recipe = identity.Module + "/internal/framework"

// Configuration is how modules compile: optimization, instrumentation, and
// the CI group whose job builds them.
type Configuration struct {
	Name  string
	Swift []string
	C     []string
	// PackageOptimization are the flags of the public frameworks in a
	// product whose clients compile against their interfaces. They keep
	// library evolution. The product's other first-party Swift libraries
	// reach a client only as objects, so they compile as Bundled ones.
	// Either way imported binary modules are inputs.
	PackageOptimization []string
	// Bundled builds first-party Swift for a product that ships with its
	// own frameworks: without library evolution or textual interfaces.
	// Clients compile in the layouts and bodies they import, so they key
	// on binary modules.
	Bundled bool
	// Separate compiles each source of a first-party Swift library into an
	// object of its own, in several frontends at once. The optimizer reads a
	// whole module, so only an unoptimized configuration can.
	Separate bool
	// Static links every library a program reaches into the program.
	Static bool
	// LTO is the Swift driver's link-time optimization mode, for Static
	// programs. LLD links them.
	LTO string
	// Link are the flags of a Static program's link alone.
	Link []string
	// Profile is a task whose "profile" output guides the optimization of
	// first-party Swift libraries.
	Profile string
	// Testing is a task whose tree is a static Swift Testing, for programs
	// that hold the Swift runtime.
	Testing        string
	DisableTesting bool
	// PrivateNames puts the symbols of every Swift library outside the
	// public frameworks under a module name of Bitmeadow's own. A program
	// that links Bitmeadow can then hold a module or package of the same name.
	PrivateNames bool
	// Sanitizer is the sanitizer the configuration instruments with.
	Sanitizer string
	Group     string
}

// Release serves tests, benchmarks and editors. Deployed serves the
// desktop's programs: each is one image that holds its frameworks and the
// Swift runtime, optimized across modules. Its compiles name the static
// runtime too, since an object records the libraries it links. Debug is
// unoptimized and local. Sanitizer workloads require test access.
var (
	Deployed = Configuration{
		Name: "deployed", Swift: []string{"-O", "-cross-module-optimization", "-static-stdlib"}, C: []string{"-Os"},
		Bundled: true, Static: true, DisableTesting: true, Group: "tests",
	}
	Release   = Configuration{Name: "release", Swift: []string{"-O"}, C: []string{"-Os"}, Group: "tests"}
	Debug     = Configuration{Name: "debug", Swift: []string{"-Onone", "-DDEBUG"}, C: []string{"-O0", "-DDEBUG=1"}, Separate: true, Group: "tests"}
	Address   = sanitized("address")
	Thread    = sanitized("thread")
	Undefined = sanitized("undefined")
)

// DeployedTests is Deployed for programs that reach internals, such as test
// suites: with test access, and the static Swift Testing testing builds.
func DeployedTests(testing string) Configuration {
	c := Deployed
	c.Name, c.DisableTesting, c.Testing = "deployed-tests", false, testing
	return c
}

// WindowsTests is Deployed for the test suites a Linux host builds for
// Windows: with test access, and over the Swift runtime's DLLs, which Swift
// Testing's own DLL loads.
func WindowsTests() Configuration {
	c := Deployed
	c.Name, c.DisableTesting = "deployed-tests", false
	c.Swift = slices.DeleteFunc(slices.Clone(c.Swift), func(flag string) bool { return flag == "-static-stdlib" })
	return c
}

// PackageOptimization lets first-party libraries inline and lay out a public
// framework's package declarations while clients outside the package keep
// resilient boundaries. The driver drops either flag, without a diagnostic,
// unless it goes to the frontend.
var PackageOptimization = []string{
	"-Xfrontend", "-allow-non-resilient-access", "-Xfrontend", "-package-cmo",
	// Package optimization needs the module its own compile emits.
	"-no-emit-module-separately-wmo",
}

// Sanitized are the sanitizer configurations.
var Sanitized = []Configuration{Address, Thread, Undefined}

// Traced compiles the Tracy client in, so a profiler can connect.
// Instrumentation preserves the group that builds and installs the trees.
func (configuration Configuration) Traced() Configuration {
	configuration.Name += "-tracy"
	configuration.Swift = append(slices.Clone(configuration.Swift), "-Xcc", "-DTRACY_ENABLE")
	configuration.C = append(slices.Clone(configuration.C), "-DTRACY_ENABLE")
	return configuration
}

func sanitized(sanitizer string) Configuration {
	return Configuration{
		Name: sanitizer, Swift: []string{"-Onone", "-DDEBUG"}, C: []string{"-O0", "-DDEBUG=1"},
		Sanitizer: sanitizer, Group: "sanitize-" + sanitizer,
	}
}

// Build resolves the declarations into the tasks that build modules in one
// configuration on one role. It is the planner's side of a build: each task
// it declares carries the canonical description of everything its run reads
// of the declarations, the task's key hashes that description, and the run
// is given nothing else of the graph. A declaration therefore reaches
// exactly the tasks whose description it changes.
type Build struct {
	Graph         Graph
	Configuration Configuration
	Role          string
	// Skia is the Skia prebuilt's producer on the role.
	Skia string
	// Hermes is the Hermes tree's producer on the role.
	Hermes string
	// Target is the platform the build compiles for, when it is not the
	// role's own: Windows, which the Linux role builds from the trees
	// wincross holds.
	Target Platform
}

// Platform is the target platform of this build.
func (build Build) Platform() Platform {
	if build.Target != "" {
		return build.Target
	}
	return platformOf(build.Role)
}

// platformOf is the platform a role builds for itself.
func platformOf(owner string) Platform {
	switch owner {
	case role.MacOS:
		return MacOS
	case role.Windows:
		return Windows
	}
	return Linux
}

// variant names a configuration's tasks on a role.
type variant struct {
	DynamicWindowsRuntime bool     `json:"dynamicWindowsRuntime,omitempty"`
	Configuration         string   `json:"configuration"`
	Role                  string   `json:"role"`
	Target                Platform `json:"target,omitempty"`
}

func (build Build) variant() variant {
	return variant{
		Configuration: build.Configuration.Name, Role: build.Role, Target: build.Target,
		DynamicWindowsRuntime: build.Target == Windows && !slices.Contains(build.Configuration.Swift, "-static-stdlib"),
	}
}

func (v variant) suffix() string {
	if v.Target != "" {
		return "." + v.Configuration + "." + string(v.Target) + "." + v.Role
	}
	return "." + v.Configuration + "." + v.Role
}

// compileTask names a module's compile.
func (v variant) compileTask(module string) string { return "framework." + module + v.suffix() }

// objectsTask names the compile of an executable's or a test suite's
// sources into objects.
func (v variant) objectsTask(module string) string {
	return "framework." + module + ".objects" + v.suffix()
}

// linkTask names a unit's link.
func (v variant) linkTask(unit string) string { return "framework." + unit + ".library" + v.suffix() }

// productTask names an executable's or test runner's link.
func (v variant) productTask(module string) string { return "framework." + module + v.suffix() }

// publicTask names the check of a public framework's interface.
func (v variant) publicTask(module string) string {
	return "framework." + module + ".public" + v.suffix()
}

// CompileTask names a module's compile.
func (build Build) CompileTask(module string) string { return build.variant().compileTask(module) }

// LinkTask names a unit's link.
func (build Build) LinkTask(unit string) string { return build.variant().linkTask(unit) }

// ProductTask names an executable's or test runner's build.
func (build Build) ProductTask(module string) string { return build.variant().productTask(module) }

// PackageTask names a third-party package's sources.
func PackageTask(name string) string { return "package." + name }

// Tasks declares the tasks that build roots and everything they import.
func (build Build) Tasks(roots []string) []task.Task {
	// Compiles, then links, then products: a unit links once all its
	// members compiled, and test runners copy the executables they launch.
	var tasks, checks, executables, suites []task.Task
	units := map[string]bool{}
	for _, name := range build.closure(roots) {
		module := build.Graph.Module(name)
		switch module.Kind {
		case Executable:
			executables = append(executables, build.objects(module), build.product(module))
		case TestSuite:
			suites = append(suites, build.objects(module), build.product(module))
		default:
			tasks = append(tasks, build.compile(module))
			if module.Kind != SystemLibrary {
				units[build.Graph.unit(name)] = true
			}
			// Nothing ships a sanitizer's build, whose interfaces are
			// those of the build it instruments.
			if module.Kind == Library && module.Public && !build.Configuration.Bundled && build.Configuration.Sanitizer == "" {
				checks = append(checks, build.public(module))
			}
		}
	}
	tasks = append(tasks, checks...)
	if build.Configuration.Static {
		// Programs link the objects: a static library has no image.
		units = nil
	}
	for _, module := range build.Graph.Modules {
		if unit := build.Graph.unit(module.Name); units[unit] {
			tasks = append(tasks, build.link(unit))
			delete(units, unit)
		}
	}
	return append(append(tasks, executables...), suites...)
}

// closure is roots and everything they import on the role, lowest first. A
// unit links all of its members, so reaching one reaches the others, which
// no import need name: C++ that calls a Swift library imports it and links
// into its unit.
func (build Build) closure(roots []string) []string {
	platform := build.Platform()
	reached := map[string]bool{}
	var visit func(name string)
	visit = func(name string) {
		if reached[name] {
			return
		}
		reached[name] = true
		module := build.Graph.Module(name)
		for _, imported := range build.Graph.imports(module, platform) {
			visit(imported)
		}
		if !build.Configuration.Static && (module.Kind == Library || module.Kind == CLibrary) {
			for _, member := range build.Graph.members(build.Graph.unit(name)) {
				visit(member)
			}
		}
	}
	for _, root := range roots {
		visit(root)
	}
	var ordered []string
	for _, module := range build.Graph.Modules {
		if reached[module.Name] {
			ordered = append(ordered, module.Name)
		}
	}
	return ordered
}

// CompileDependencies lists the modules visible to the compiler on
// this role, in prerequisite order. An import must have a path that
// crosses neither a link-only edge nor an executable.
func (build Build) CompileDependencies(module Module) []string {
	return build.reachable(module, false)
}

// linkDependencies also includes providers reached only through the linker.
func (build Build) linkDependencies(module Module) []string {
	return build.reachable(module, true)
}

func (build Build) reachable(module Module, includeLinkOnly bool) []string {
	platform := build.Platform()
	reached := map[string]bool{}
	var visit func(edge Import)
	visit = func(edge Import) {
		if !on(edge.Platforms, platform) || (!includeLinkOnly && edge.Use == LinkOnly) {
			return
		}
		name := edge.Name
		if reached[name] {
			return
		}
		imported := build.Graph.Module(name)
		if imported.Kind == Executable {
			return
		}
		reached[name] = true
		for _, next := range imported.Imports {
			visit(next)
		}
	}
	for _, edge := range module.Imports {
		visit(edge)
	}
	var ordered []string
	for _, candidate := range build.Graph.Modules {
		if reached[candidate.Name] && candidate.Name != module.Name {
			ordered = append(ordered, candidate.Name)
		}
	}
	return ordered
}

// A program must also carry the helpers its linked libraries launch.
func (build Build) executables(module Module) []string {
	var names []string
	for _, owner := range append(build.linkDependencies(module), module.Name) {
		for _, name := range build.Graph.imports(build.Graph.Module(owner), build.Platform()) {
			if build.Graph.Module(name).Kind == Executable && !slices.Contains(names, name) {
				names = append(names, name)
			}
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

// system are the pkg-config modules of the system libraries among
// dependencies, in order, where the role reads them: on Linux.
func (build Build) system(dependencies []string) []string {
	if build.Platform() != Linux {
		return nil
	}
	var names []string
	for _, name := range dependencies {
		if module := build.Graph.Module(name); module.Kind == SystemLibrary && module.PkgConfig != "" {
			names = append(names, module.PkgConfig)
		}
	}
	return names
}

// built gives a build task what its commands see of the system. A macOS
// task's key names Xcode, which the host holds. A Linux task needs the
// environment's trees and keys on their digests: its commands run in a root
// made of them and read nothing else of the host.
func (build Build) built(t task.Task) task.Task {
	if build.Role == role.MacOS {
		t.Tools = []string{"xcode"}
		return t
	}
	if build.Role == role.Windows {
		// The role's trees are the host's, and their digests enter the key.
		t.Tools = winroot.Tools
		return t
	}
	if build.Target == Windows {
		// The Windows trees are this host's own, and their digest a fact
		// of it.
		inputs := t.Inputs
		t.Inputs = func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			in, err := inputs(ctx, env)
			if err != nil {
				return in, err
			}
			digest, err := wincross.Digest(env.Workspace)
			if err != nil {
				return in, err
			}
			if in.Tools == nil {
				in.Tools = map[string]string{}
			}
			in.Tools["windows-sdk"] = digest
			return in, nil
		}
	}
	return linuxroot.Compile.Reads(t)
}

// RequiredTools identifies the host's tools that build and run this
// configuration: Xcode on macOS. A Linux task reads its environment's trees
// instead and keys on their digests.
func (build Build) RequiredTools() []string {
	switch build.Role {
	case role.MacOS:
		return []string{"xcode"}
	case role.Windows:
		return winroot.Tools
	}
	return nil
}

func (build Build) usesSkia(names ...string) bool {
	return slices.ContainsFunc(names, func(name string) bool { return build.Graph.Module(name).Skia })
}

func (build Build) usesHermes(names ...string) bool {
	return slices.ContainsFunc(names, func(name string) bool { return build.Graph.Module(name).Hermes })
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

// described is a task's canonical description as its key's argument.
func described(description any) ([]string, error) {
	encoded, err := json.Marshal(description)
	return []string{string(encoded)}, err
}

// CheckoutSources are the files a pinned submodule's working tree holds
// under checkout's directory, with their paths in the outer checkout. They
// are the sources of a task that reads the directory.
func CheckoutSources(ctx context.Context, workspace string, checkout Checkout) ([]identity.Source, error) {
	root := filepath.Join(workspace, checkout.Submodule)
	// Git answers for the outer checkout from a directory that holds no
	// repository of its own, and would report the directory empty.
	if _, err := os.Stat(filepath.Join(root, ".git")); err != nil {
		return nil, fmt.Errorf("%s is not checked out\nrun: git submodule update --init -- %s", checkout.Submodule, checkout.Submodule)
	}
	sources, err := identity.GitSources(ctx, root, []string{checkout.Directory})
	if err != nil {
		return nil, fmt.Errorf("read %s: %w", checkout.Path(), err)
	}
	if len(sources) == 0 {
		return nil, fmt.Errorf("%s holds no files", checkout.Path())
	}
	for i := range sources {
		sources[i].Path = checkout.Submodule + "/" + sources[i].Path
	}
	return sources, nil
}

// sources returns a module's source inputs: its own directory in the
// checkout and the submodule directory it includes from, or its package's
// tree.
func (build Build) sources(ctx context.Context, env *task.Env, module Module) ([]identity.Source, map[string]string, error) {
	consumed := map[string]string{}
	if module.Package == "" {
		sources, err := identity.GitSources(ctx, env.Workspace, []string{module.Path})
		if err != nil {
			return nil, nil, err
		}
		if module.Checkout != (Checkout{}) {
			included, err := CheckoutSources(ctx, env.Workspace, module.Checkout)
			if err != nil {
				return nil, nil, fmt.Errorf("%s: %w", module.Name, err)
			}
			sources = append(sources, included...)
		}
		return sources, consumed, nil
	}
	digest, err := env.Digest(PackageTask(module.Package), "tree")
	consumed["package"] = digest
	return nil, consumed, err
}

// definitions are the checkout's own pkg-config definitions of system, as
// sources of a task that asks pkg-config about them. pkg-config searches
// them before the role's packages. A definition the checkout does not hold
// is a package of the role, which the task's tools name.
func definitions(ctx context.Context, env *task.Env, system []string) ([]identity.Source, error) {
	if len(system) == 0 {
		return nil, nil
	}
	paths := make([]string, len(system))
	for i, name := range system {
		paths[i] = role.PkgConfig + "/" + name + ".pc"
	}
	return identity.GitSources(ctx, env.Workspace, paths)
}

// label names a consumed output in a key.
func label(producer, slot string) string { return producer + "." + slot }

// Consume records the digest of each producer's slot in consumed.
func Consume(env *task.Env, consumed map[string]string, slot string, producers ...string) error {
	for _, producer := range producers {
		digest, err := env.Digest(producer, slot)
		if err != nil {
			return err
		}
		consumed[label(producer, slot)] = digest
	}
	return nil
}

// short is a digest without its algorithm.
func short(digest string) string { return strings.TrimPrefix(digest, "sha256:") }

// RuntimeLibraries returns the link units loaded by roots and the programs they launch:
// none for Static programs.
func (build Build) RuntimeLibraries(roots []string) []string {
	if build.Configuration.Static {
		return nil
	}
	var units []string
	add := func(name string) {
		for _, unit := range build.units(build.linkDependencies(build.Graph.Module(name))) {
			if !slices.Contains(units, unit) {
				units = append(units, unit)
			}
		}
	}
	for _, root := range roots {
		add(root)
		for _, executable := range build.executables(build.Graph.Module(root)) {
			add(executable)
		}
	}
	return units
}
