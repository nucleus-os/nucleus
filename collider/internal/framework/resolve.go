package framework

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"path/filepath"
	"slices"
	"strings"
	"sync"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/role"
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
	// Tools are the role's declarations every build reads.
	Tools []string
}

func (build Build) platform() Platform { return platformOf(build.Role) }

// platformOf is the platform a role builds for itself.
func platformOf(owner string) Platform {
	if owner == role.MacOS {
		return MacOS
	}
	return Linux
}

// variant names a configuration's tasks on a role.
type variant struct {
	Configuration string `json:"configuration"`
	Role          string `json:"role"`
}

func (build Build) variant() variant {
	return variant{Configuration: build.Configuration.Name, Role: build.Role}
}

func (v variant) suffix() string { return "." + v.Configuration + "." + v.Role }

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
			if module.Kind == Library && module.Public {
				checks = append(checks, build.public(module))
			}
		}
	}
	tasks = append(tasks, checks...)
	for _, module := range build.Graph.Modules {
		if unit := build.Graph.unit(module.Name); units[unit] {
			tasks = append(tasks, build.link(unit))
			delete(units, unit)
		}
	}
	return append(append(tasks, executables...), suites...)
}

// closure is roots and everything they import on the role, lowest first.
func (build Build) closure(roots []string) []string {
	platform := build.platform()
	reached := map[string]bool{}
	var visit func(name string)
	visit = func(name string) {
		if reached[name] {
			return
		}
		reached[name] = true
		for _, imported := range build.Graph.imports(build.Graph.Module(name), platform) {
			visit(imported)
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

// A program must also carry the helpers its linked libraries launch.
func (build Build) executables(module Module) []string {
	var names []string
	for _, owner := range append(build.dependencies(module), module.Name) {
		for _, name := range build.Graph.imports(build.Graph.Module(owner), build.platform()) {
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
	if build.platform() != Linux {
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

func (build Build) tools() []string {
	if build.Role == role.MacOS {
		return []string{"xcode"}
	}
	return append([]string{"swift"}, build.Tools...)
}

func (build Build) usesSkia(names ...string) bool {
	return slices.ContainsFunc(names, func(name string) bool { return build.Graph.Module(name).Skia })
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

// pkgConfigDefinitions holds the checkout's pkg-config aggregates, which
// pkg-config searches before the role's packages.
const pkgConfigDefinitions = "swift-sdk/pkgconfig"

// described is a task's canonical description as its key's argument.
func described(description any) ([]string, error) {
	encoded, err := json.Marshal(description)
	return []string{string(encoded)}, err
}

// imported checks, once for each state of a module's sources, that they
// import only what the module declares. It is the planner's check: it reads
// the whole graph, which no key holds, and it runs whether or not a product
// exists for the key, so a declaration that stops allowing an import fails
// the next resolution rather than the next recompile.
func (build Build) imported(module Module, workspace string, sources []identity.Source) error {
	if module.Package != "" {
		// A package's sources are its release's, checked where it is built.
		return nil
	}
	hash := sha256.New()
	fmt.Fprintf(hash, "%s\x00%s\x00", module.Name, build.platform())
	for _, source := range sources {
		fmt.Fprintf(hash, "%s\x00%s\x00", source.Path, source.Object)
	}
	check := build.Graph.checks.of(hex.EncodeToString(hash.Sum(nil)))
	check.once.Do(func() { check.err = build.CheckImports(workspace, module) })
	return check.err
}

// CheckImports fails when one of module's Swift sources in workspace
// imports a declared module its declaration does not reach.
func (build Build) CheckImports(workspace string, module Module) error {
	files, err := build.compilation(module).sourceFiles(filepath.Join(workspace, module.Path), ".swift")
	if err != nil {
		return err
	}
	return build.Graph.checkImports(module, files)
}

type importCheck struct {
	once sync.Once
	err  error
}

// importChecks holds each check a graph has made, by the state of the
// sources it read.
type importChecks struct {
	mu    sync.Mutex
	state map[string]*importCheck
}

func (checks *importChecks) of(state string) *importCheck {
	if checks == nil {
		return new(importCheck)
	}
	checks.mu.Lock()
	defer checks.mu.Unlock()
	check := checks.state[state]
	if check == nil {
		check = new(importCheck)
		checks.state[state] = check
	}
	return check
}

// sources returns a module's source inputs: its own directory in the
// checkout, or its package's tree.
func (build Build) sources(ctx context.Context, env *task.Env, module Module) ([]identity.Source, map[string]string, error) {
	consumed := map[string]string{}
	if module.Package == "" {
		sources, err := identity.GitSources(ctx, env.Workspace, []string{module.Path})
		if err != nil {
			return nil, nil, err
		}
		return sources, consumed, build.imported(module, env.Workspace, sources)
	}
	digest, err := env.Digest(PackageTask(module.Package), "tree")
	consumed["package"] = digest
	return nil, consumed, err
}

// definitions are the checkout's own pkg-config definitions of system, as
// sources of a task that asks pkg-config about them. A definition the
// checkout does not hold is a package of the role, which the task's tools
// name.
func definitions(ctx context.Context, env *task.Env, system []string) ([]identity.Source, error) {
	if len(system) == 0 {
		return nil, nil
	}
	paths := make([]string, len(system))
	for i, name := range system {
		paths[i] = pkgConfigDefinitions + "/" + name + ".pc"
	}
	return identity.GitSources(ctx, env.Workspace, paths)
}

// label names a consumed output in a key.
func label(producer, slot string) string { return producer + "." + slot }

// consume records the digest of each producer's slot in consumed.
func consume(env *task.Env, consumed map[string]string, slot string, producers ...string) error {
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
