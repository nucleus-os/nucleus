package framework

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// member is one module whose objects a unit links.
type member struct {
	Module string `json:"module"`
	// Link are the module's own linker settings on the role's platform.
	Link []string `json:"link,omitempty"`
}

// linkage is the canonical description of one unit's link: everything its
// run reads of the declarations.
type linkage struct {
	variant
	Unit    string   `json:"unit"`
	Members []member `json:"members"`
	// Swift links with the Swift driver, which adds the Swift runtime.
	Swift bool `json:"swift"`
	// Units are the units it links against, lowest first, and System the
	// pkg-config modules whose linker flags it takes.
	Units     []string `json:"units,omitempty"`
	System    []string `json:"system,omitempty"`
	Sanitizer string   `json:"sanitizer,omitempty"`
	// Skia is the prebuilt the Skia unit links.
	Skia string `json:"skia,omitempty"`
}

// linkage resolves unit's link.
func (build Build) linkage(unit string) linkage {
	platform := build.Platform()
	names := build.Graph.members(unit)
	l := linkage{
		variant: build.variant(), Unit: unit, Sanitizer: build.Configuration.Sanitizer,
		Swift: build.Graph.Module(names[0]).Kind == Library,
	}
	var dependencies []string
	for _, name := range names {
		module := build.Graph.Module(name)
		l.Members = append(l.Members, member{Module: name, Link: settings(module.Link, platform)})
		for _, dependency := range build.linkDependencies(module) {
			if !slices.Contains(dependencies, dependency) && !slices.Contains(names, dependency) {
				dependencies = append(dependencies, dependency)
			}
		}
	}
	l.Units = slices.DeleteFunc(build.units(dependencies), func(other string) bool { return other == unit })
	l.System = build.system(dependencies)
	// Only the Skia unit links the prebuilt; every other unit reaches Skia
	// through it.
	if unit == SkiaUnit {
		l.Skia = build.Skia
	}
	return l
}

// link links a unit's members into its shared library against the units
// they import, as a "tree" holding lib/.
func (build Build) link(unit string) task.Task {
	l := build.linkage(unit)
	var needs []string
	for _, member := range l.Members {
		needs = append(needs, l.compileTask(member.Module))
	}
	for _, dependency := range l.Units {
		needs = append(needs, l.linkTask(dependency))
	}
	if l.Skia != "" {
		needs = append(needs, l.Skia)
	}
	return build.built(task.Task{
		Name: l.linkTask(unit), Role: build.Role, Group: build.Configuration.Group, Configuration: build.Configuration.Name,
		Needs: needs, Recipe: recipe, Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			consumed := map[string]string{}
			for _, member := range l.Members {
				if err := Consume(env, consumed, "objects", l.compileTask(member.Module)); err != nil {
					return identity.Inputs{}, err
				}
			}
			for _, dependency := range l.Units {
				if err := Consume(env, consumed, "tree", l.linkTask(dependency)); err != nil {
					return identity.Inputs{}, err
				}
			}
			if l.Skia != "" {
				if err := Consume(env, consumed, "tree", l.Skia); err != nil {
					return identity.Inputs{}, err
				}
			}
			sources, err := definitions(ctx, env, l.System)
			if err != nil {
				return identity.Inputs{}, err
			}
			arguments, err := described(l)
			return identity.Inputs{Arguments: arguments, Sources: sources, Consumed: consumed}, err
		},
		Run: l.run,
	})
}

// extractObjects extracts a compile's objects under directory and returns
// where, with the objects to link in order: the wrapped module, which
// carries the debugger's view of the module on Linux, before the sources'.
func extractObjects(ctx context.Context, env *task.Env, producer, directory string) (string, []string, error) {
	path, err := env.Fetch(ctx, producer, "objects")
	if err != nil {
		return "", nil, err
	}
	extracted := filepath.Join(directory, "objects", producer)
	if err := os.MkdirAll(filepath.Dir(extracted), 0755); err != nil {
		return "", nil, err
	}
	if err := archive.Extract(path, extracted); err != nil {
		return "", nil, err
	}
	objects, err := filepath.Glob(filepath.Join(extracted, "*.o"))
	if err != nil {
		return "", nil, err
	}
	slices.SortStableFunc(objects, func(a, b string) int {
		return strings.Compare(objectOrder(a), objectOrder(b))
	})
	return extracted, objects, nil
}

// objectOrder sorts a source's object, which its compile numbers, after
// any other.
func objectOrder(path string) string {
	name := filepath.Base(path)
	if len(name) > 3 && name[3] == '-' && strings.Trim(name[:3], "0123456789") == "" {
		return "1" + name
	}
	return "0" + name
}

func (l linkage) run(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
	chain, err := newToolchain(ctx, env, l.variant, directory)
	if err != nil {
		return nil, err
	}
	tree := filepath.Join(directory, "tree")
	lib := filepath.Join(tree, "lib")
	if err := os.MkdirAll(lib, 0755); err != nil {
		return nil, err
	}
	var objects, own []string
	testing := false
	for _, member := range l.Members {
		extracted, found, err := extractObjects(ctx, env, l.compileTask(member.Module), directory)
		if err != nil {
			return nil, err
		}
		objects = append(objects, found...)
		own = append(own, member.Link...)
		facts, err := readLinking(extracted)
		if err != nil {
			return nil, err
		}
		testing = testing || facts.Testing
	}
	linked, err := linkFlags(ctx, env, chain, l.variant, l.Units, l.System, own)
	if err != nil {
		return nil, err
	}
	if l.Skia != "" {
		skiaTree, err := env.Tree(ctx, l.Skia)
		if err != nil {
			return nil, err
		}
		linked = append(linked, skiaLink(chain.platform, filepath.Join(skiaTree, "lib"))...)
	}
	file := libraryName(l.Unit, chain.platform)
	compiler := chain.clang
	args := slices.Clone(chain.clangTarget)
	if l.Swift {
		compiler = chain.swiftc
		args = append([]string{"-emit-library", "-module-name", l.Unit}, chain.swiftTarget...)
	} else if chain.platform == MacOS {
		args = append(args, "-dynamiclib", "-lc++")
	} else {
		// The Swift runtime's libraries, such as libdispatch, link by
		// name as they do in a Swift link; products carry no path into
		// the toolchain.
		args = append(args, "-shared", "-lstdc++", "-L", chain.runtime)
	}
	args = append(args, "-o", filepath.Join("tree", "lib", file))
	if chain.platform == MacOS {
		args = append(args, "-Xlinker", "-install_name", "-Xlinker", "@rpath/"+file)
	} else {
		args = append(args, "-Xlinker", "-soname="+file)
	}
	args = append(args, sanitizerLink(l.Sanitizer, l.Role, l.Swift)...)
	if testing {
		args = append(args, chain.testingLink...)
	}
	args = append(args, objects...)
	args = append(args, linked...)
	args = append(args, debugMap(chain.platform, directory)...)
	args = append(args, processorMark(chain.platform)...)
	name := l.linkTask(l.Unit)
	if err := env.Execute(ctx, []task.Action{{
		Name: name + ".link", Class: task.Link,
		Command: chain.command(compiler, directory, args...),
	}}); err != nil {
		return nil, err
	}
	if err := requireProcessor(chain.platform, filepath.Join(directory, "tree", "lib", file)); err != nil {
		return nil, err
	}
	output := filepath.Join(directory, "tree.tar")
	return map[string]string{"tree": output}, archive.Write(tree, output)
}

// debugMap keeps the clock and the checkout's location out of a macOS link.
// The linker's debug map names every object it read and when that file last
// changed, and the image's UUID and signature cover the map. -reproducible
// drops the times and -oso_prefix the task's directory, so the map names
// the objects from the directory every link runs in. An ELF
// link records neither.
func debugMap(platform Platform, directory string) []string {
	if platform != MacOS {
		return nil
	}
	return []string{"-Xlinker", "-reproducible", "-Xlinker", "-oso_prefix", "-Xlinker", directory + string(filepath.Separator)}
}

// processorMark has a Linux link mark its image as needing the processor
// its code is compiled for.
func processorMark(platform Platform) []string {
	if platform != Linux {
		return nil
	}
	return linuxroot.LinkProcessor()
}

// requireProcessor holds the Linux image a link made to that mark.
func requireProcessor(platform Platform, path string) error {
	if platform != Linux {
		return nil
	}
	return linuxroot.RequireProcessor(path)
}

// sanitizerLink instruments a link with a sanitizer: on Linux, UBSan's
// handlers come from libubsan, which swiftc cannot link through -sanitize;
// on macOS clang's own runtime carries them.
func sanitizerLink(sanitizer, owner string, swift bool) []string {
	if sanitizer == "" {
		return nil
	}
	flags := []string{"-fsanitize=" + sanitizer}
	if swift {
		flags = []string{"-sanitize=" + sanitizer}
	}
	if sanitizer == "undefined" && owner == role.Linux {
		if swift {
			flags = nil
		}
		flags = append(flags, "-Xlinker", "-lubsan")
	}
	return flags
}

// linkFlags link against units, the system libraries, and the linked
// modules' own linker settings. Each unit loads through a run path
// relative to the linked file: beside it once installed, and from its
// content-addressed tree while the products run where Collider extracts
// them, every tree under one directory named by its digest.
func linkFlags(ctx context.Context, env *task.Env, chain toolchain, v variant, units, system, own []string) ([]string, error) {
	origin := "$ORIGIN"
	if chain.platform == MacOS {
		origin = "@loader_path"
	}
	var flags []string
	switch chain.platform {
	case Windows:
		// Windows has no run paths: a program loads its DLLs from its own
		// directory, and links its frameworks statically.
		if len(units) > 0 {
			return nil, fmt.Errorf("a Windows program links its frameworks statically, not %s", strings.Join(units, ", "))
		}
	default:
		flags = []string{"-Xlinker", "-rpath", "-Xlinker", origin, "-Xlinker", "-rpath", "-Xlinker", origin + "/../lib"}
	}
	if chain.platform == Linux {
		// Every library and executable binds its symbols at load and maps
		// its relocations read-only.
		flags = append(flags, "-Xlinker", "-z", "-Xlinker", "relro", "-Xlinker", "-z", "-Xlinker", "now")
	}
	for _, unit := range units {
		tree, err := env.Tree(ctx, v.linkTask(unit))
		if err != nil {
			return nil, err
		}
		flags = append(flags, "-L", filepath.Join(tree, "lib"), "-l"+unit)
		digest, err := env.Digest(v.linkTask(unit), "tree")
		if err != nil {
			return nil, err
		}
		flags = append(flags, "-Xlinker", "-rpath", "-Xlinker", origin+"/../../"+short(digest)+"/lib")
	}
	found, err := systemFlags(ctx, chain, system, "--libs")
	if err != nil {
		return nil, err
	}
	return append(append(flags, found...), own...), nil
}

// program is the canonical description of the link of an executable or a
// test suite's runner: everything its run reads of the declarations. The
// objects say what they were compiled from; the link reads them, the
// libraries, and the executables a runner launches, and nothing of the
// sources.
type program struct {
	variant
	Module string `json:"module"`
	Kind   Kind   `json:"kind"`
	// Product is the linked file's name.
	Product string `json:"product"`
	// Link are the module's own linker settings on the role's platform.
	Link []string `json:"link,omitempty"`
	// Swift are the configuration's flags, which the Swift driver links
	// under as it compiled, and Cxx links the C++ standard library.
	Swift     []string `json:"swift"`
	Cxx       bool     `json:"cxx,omitempty"`
	Sanitizer string   `json:"sanitizer,omitempty"`
	Units     []string `json:"units,omitempty"`
	System    []string `json:"system,omitempty"`
	// Loaders are the system libraries of a Windows program, whose import
	// libraries the link makes from the module definitions beside their
	// module maps.
	Loaders []string `json:"loaders,omitempty"`
	// Members are the libraries a static program links by their objects,
	// in place of Units.
	Members []member `json:"members,omitempty"`
	LTO     string   `json:"lto,omitempty"`
	Static  []string `json:"static,omitempty"`
	// Skia is the prebuilt a static program links beside its members.
	Skia string `json:"skia,omitempty"`
	// Testing is the static Swift Testing a static suite links.
	Testing string `json:"testing,omitempty"`
	// Executables are the programs a runner's tests launch from beside it.
	Executables []string `json:"executables,omitempty"`
}

// program resolves the link of module.
func (build Build) program(module Module) program {
	dependencies := build.linkDependencies(module)
	product := module.Product
	if product == "" {
		product = module.Name
	}
	p := program{
		variant: build.variant(), Module: module.Name, Kind: module.Kind, Product: product,
		Link:  settings(module.Link, build.Platform()),
		Swift: build.Configuration.Swift, Cxx: module.Cxx, Sanitizer: build.Configuration.Sanitizer,
		Units: build.units(dependencies), System: build.system(dependencies),
		Executables: build.executables(module),
	}
	if build.Platform() == Windows {
		for _, name := range dependencies {
			if build.Graph.Module(name).Kind == SystemLibrary {
				p.Loaders = append(p.Loaders, name)
			}
		}
	}
	if build.Configuration.Static {
		p.Units, p.LTO, p.Static = nil, build.Configuration.LTO, build.Configuration.Link
		p.Testing = build.Configuration.Testing
		for _, name := range dependencies {
			dependency := build.Graph.Module(name)
			if build.Graph.unit(name) == SkiaUnit {
				p.Skia = build.Skia
			}
			if dependency.Kind == Library || dependency.Kind == CLibrary {
				p.Members = append(p.Members, member{Module: name, Link: settings(dependency.Link, build.Platform())})
			}
		}
	}
	return p
}

// product links an executable or a test suite's runner from its objects as
// a "tree" holding bin/: a runner sits beside the executables its tests
// launch.
func (build Build) product(module Module) task.Task {
	p := build.program(module)
	needs := []string{p.objectsTask(p.Module)}
	for _, unit := range p.Units {
		needs = append(needs, p.linkTask(unit))
	}
	for _, member := range p.Members {
		needs = append(needs, p.compileTask(member.Module))
	}
	for _, loader := range p.Loaders {
		needs = append(needs, p.compileTask(loader))
	}
	for _, tree := range []string{p.Skia, p.Testing} {
		if tree != "" {
			needs = append(needs, tree)
		}
	}
	for _, executable := range p.Executables {
		needs = append(needs, p.productTask(executable))
	}
	return build.built(task.Task{
		Name: p.productTask(p.Module), Role: build.Role, Group: build.Configuration.Group, Configuration: build.Configuration.Name,
		Needs: needs, Recipe: recipe, Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			consumed := map[string]string{}
			if err := Consume(env, consumed, "objects", p.objectsTask(p.Module)); err != nil {
				return identity.Inputs{}, err
			}
			for _, unit := range p.Units {
				if err := Consume(env, consumed, "tree", p.linkTask(unit)); err != nil {
					return identity.Inputs{}, err
				}
			}
			for _, member := range p.Members {
				if err := Consume(env, consumed, "objects", p.compileTask(member.Module)); err != nil {
					return identity.Inputs{}, err
				}
			}
			for _, loader := range p.Loaders {
				if err := Consume(env, consumed, "interface", p.compileTask(loader)); err != nil {
					return identity.Inputs{}, err
				}
			}
			for _, tree := range []string{p.Skia, p.Testing} {
				if tree != "" {
					if err := Consume(env, consumed, "tree", tree); err != nil {
						return identity.Inputs{}, err
					}
				}
			}
			for _, executable := range p.Executables {
				if err := Consume(env, consumed, "tree", p.productTask(executable)); err != nil {
					return identity.Inputs{}, err
				}
			}
			sources, err := definitions(ctx, env, p.System)
			if err != nil {
				return identity.Inputs{}, err
			}
			arguments, err := described(p)
			return identity.Inputs{Arguments: arguments, Sources: sources, Consumed: consumed}, err
		},
		Run: p.run,
	})
}

func (p program) run(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
	chain, err := newToolchain(ctx, env, p.variant, directory)
	if err != nil {
		return nil, err
	}
	if err := chain.staticTesting(ctx, env, p.Testing); err != nil {
		return nil, err
	}
	bin := filepath.Join(directory, "tree", "bin")
	if err := os.MkdirAll(bin, 0755); err != nil {
		return nil, err
	}
	for _, executable := range p.Executables {
		tree, err := env.Tree(ctx, p.productTask(executable))
		if err != nil {
			return nil, err
		}
		if err := os.CopyFS(bin, os.DirFS(filepath.Join(tree, "bin"))); err != nil {
			return nil, err
		}
	}
	extracted, objects, err := extractObjects(ctx, env, p.objectsTask(p.Module), directory)
	if err != nil {
		return nil, err
	}
	if len(objects) == 0 {
		return nil, fmt.Errorf("%s compiled no objects", p.Module)
	}
	facts, err := readLinking(extracted)
	if err != nil {
		return nil, err
	}
	own := slices.Clone(p.Link)
	for _, member := range p.Members {
		_, found, err := extractObjects(ctx, env, p.compileTask(member.Module), directory)
		if err != nil {
			return nil, err
		}
		objects = append(objects, found...)
		own = append(own, member.Link...)
	}
	if len(p.Members) > 0 && chain.platform == Linux {
		// C++ members no longer bring the library their own links named.
		own = append(own, "-lstdc++")
		// The toolchain keeps its C++ overlays' archives beside the shared
		// runtime alone. Reach those two without that directory, where a
		// static runtime's link would find the shared libraries.
		overlays := filepath.Join(directory, "overlays")
		if err := os.Mkdir(overlays, 0755); err != nil {
			return nil, err
		}
		for _, name := range []string{"libswiftCxx.a", "libswiftCxxStdlib.a"} {
			if err := os.Symlink(filepath.Join(chain.runtime, name), filepath.Join(overlays, name)); err != nil {
				return nil, err
			}
		}
		own = append(own, "-L", overlays)
	}
	loaders, err := p.importLibraries(ctx, env, chain, directory)
	if err != nil {
		return nil, err
	}
	own = append(own, loaders...)
	linked, err := linkFlags(ctx, env, chain, p.variant, p.Units, p.System, own)
	if err != nil {
		return nil, err
	}
	compiler := chain.clang
	args := append(slices.Clone(chain.clangTarget), sanitizerLink(p.Sanitizer, p.Role, false)...)
	if facts.Swift {
		compiler = chain.swiftc
		args = append([]string{"-module-name", programModule(p.Module)}, chain.swiftTarget...)
		// The driver links as it compiled: the configuration's optimization
		// and instrumentation, with debug information, which on macOS makes
		// it collect the objects' into a dSYM beside the program.
		args = append(args, chain.swiftDebug()...)
		args = append(args, p.Swift...)
		if p.Sanitizer != "" && p.Sanitizer != "undefined" {
			args = append(args, "-sanitize="+p.Sanitizer)
		}
		if p.Cxx {
			args = append(args, cxxInterop...)
		}
		if p.Kind == TestSuite {
			if p.exportsAbort() {
				args = append(args, "-Xlinker", "--export-dynamic-symbol=abort")
			}
			args = append(args, chain.testingLink...)
		}
		// The debugger finds the module through the linked program: on
		// macOS the linker records where the binary module is, and on Linux
		// the compile wrapped it into an object. The driver would name the
		// module by its absolute path, so the link names it from the
		// task's directory, as the debug map names the objects.
		if module := filepath.Join(extracted, programModule(p.Module)+".swiftmodule"); chain.platform == MacOS && exists(module) {
			relative, err := filepath.Rel(directory, module)
			if err != nil {
				return nil, err
			}
			args = append(args, "-Xlinker", "-add_ast_path", "-Xlinker", relative)
		}
	}
	// The driver's dSYM records the program's path as given.
	args = append(args, "-o", filepath.Join("tree", "bin", programName(p.Product, chain.platform)))
	args = append(args, linked...)
	args = append(args, objects...)
	if facts.Testing && chain.testingArchive != "" {
		// The driver reads which libraries an input needs, and not what those
		// named by -l do: a suite need not import all that Testing does. It
		// writes what it read beside its first input, an object.
		args = append(args, chain.testingArchive)
	}
	if p.Skia != "" {
		tree, err := env.Tree(ctx, p.Skia)
		if err != nil {
			return nil, err
		}
		// What Skia reads at run time from beside the program.
		if runtime := filepath.Join(tree, "bin"); exists(runtime) {
			if err := os.CopyFS(bin, os.DirFS(runtime)); err != nil {
				return nil, err
			}
		}
		// swiftc moves plain -l options ahead of the archives' group.
		for _, flag := range skiaLink(chain.platform, filepath.Join(tree, "lib")) {
			if strings.HasPrefix(flag, "-l") {
				args = append(args, "-Xlinker")
			}
			args = append(args, flag)
		}
	}
	args = append(args, debugMap(chain.platform, directory)...)
	args = append(args, chain.link...)
	args = append(args, p.Static...)
	if p.LTO != "" {
		args = append(args, "-lto="+p.LTO, "-use-ld=lld")
	} else {
		args = append(args, processorMark(chain.platform)...)
	}
	if err := env.Execute(ctx, []task.Action{{
		Name: p.productTask(p.Module) + ".link", Class: task.Link,
		Command: chain.command(compiler, directory, args...),
	}}); err != nil {
		return nil, err
	}
	// LLD cannot mark the processor an image needs, so a program it links
	// is fit only for this machine's measurements.
	if p.LTO == "" {
		if err := requireProcessor(chain.platform, filepath.Join(directory, "tree", "bin", p.Product)); err != nil {
			return nil, err
		}
	}
	output := filepath.Join(directory, "tree.tar")
	return map[string]string{"tree": output}, archive.Write(filepath.Join(directory, "tree"), output)
}

// programModule is the Swift module name of a program's sources.
func programModule(module string) string { return strings.ReplaceAll(module, "-", "_") }

// backtracesAbort reports whether a test runner on the role carries its
// own abort, which its link exports over libc's.
func backtracesAbort(v variant, sanitizer string) bool {
	return v.Target == "" && v.Role == role.Linux && sanitizer == ""
}

func (p program) exportsAbort() bool { return backtracesAbort(p.variant, p.Sanitizer) }

// compileProgram compiles an executable's or a test suite's sources into
// objects: each Swift source into its own, beside the module the debugger
// reads, or each C source when the program has no Swift.
func (c compilation) compileProgram(ctx context.Context, env *task.Env, chain toolchain, root, directory string, paths []string) (map[string]string, error) {
	objects := filepath.Join(directory, "objects")
	if err := os.Mkdir(objects, 0755); err != nil {
		return nil, err
	}
	files, err := c.sourceFiles(root, ".swift")
	if err != nil {
		return nil, err
	}
	if len(files) == 0 {
		// A C program.
		if err := c.compileCSources(ctx, env, chain, root, objects, paths); err != nil {
			return nil, err
		}
	} else if err := c.compileProgramSwift(ctx, env, chain, files, directory, objects, paths); err != nil {
		return nil, err
	}
	output := filepath.Join(directory, "objects.tar")
	return map[string]string{"objects": output}, archive.Write(objects, output)
}

func (c compilation) compileProgramSwift(ctx context.Context, env *task.Env, chain toolchain, files []string, directory, objects string, paths []string) error {
	name := programModule(c.Module)
	args := append([]string{"-c", "-module-name", name}, chain.swiftTarget...)
	shared, release, err := moduleCache(ctx, env, chain)
	if err != nil {
		return err
	}
	defer release()
	args = append(args, "-module-cache-path", shared)
	args = append(args, c.swiftFlags(env.Workspace, chain)...)
	args = append(args, chain.swiftMap...)
	command := chain.compileCommand(chain.swiftc, env.Workspace)
	importer, err := c.clangImporter(ctx, chain, env)
	if err != nil {
		return err
	}
	args = append(args, importer...)
	for _, path := range paths {
		args = append(args, "-I", path)
	}
	library := c.Kind == TestSuite || !slices.ContainsFunc(files, func(file string) bool { return filepath.Base(file) == "main.swift" })
	testing := false
	if c.Kind == TestSuite {
		source := entryPoint
		if c.SuppliesEntry {
			source = ""
		}
		if backtracesAbort(c.variant, c.Sanitizer) {
			// Its own abort precedes libc's for the Swift runtime.
			source += backtracedAbort
		}
		entry := filepath.Join(directory, "entry.swift")
		if err := os.WriteFile(entry, []byte(source), 0644); err != nil {
			return err
		}
		files = append(files, entry)
		args = append(args, chain.testing...)
		testing = true
	}
	if library {
		args = append(args, "-parse-as-library")
	}
	// Each source compiles into its own object, numbered in source order,
	// which is the order they link in.
	if err := relativeSources(env.Workspace, files); err != nil {
		return err
	}
	outputRoot, err := filepath.Rel(env.Workspace, filepath.Join(directory, "objects"))
	if err != nil {
		return err
	}
	outputs := map[string]map[string]string{}
	for i, file := range files {
		object := fmt.Sprintf("%03d-%s.o", i, strings.TrimSuffix(filepath.Base(file), ".swift"))
		// Under LTO the driver writes bitcode where the object would go.
		outputs[file] = map[string]string{"object": filepath.Join(outputRoot, object)}
		if c.LTO != "" {
			outputs[file] = map[string]string{"llvm-bc": filepath.Join(outputRoot, object)}
		}
	}
	encoded, err := json.Marshal(outputs)
	if err != nil {
		return err
	}
	mapping := filepath.Join(directory, "outputs.json")
	if err := os.WriteFile(mapping, encoded, 0644); err != nil {
		return err
	}
	// Only the program's objects and debugger module reach the link.
	args = append(args, "-output-file-map", mapping, "-emit-module-path", filepath.Join(directory, "objects", name+".swiftmodule"),
		"-avoid-emit-module-source-info",
		"-Xfrontend", "-no-serialize-debugging-options")
	if err := c.swiftActions(ctx, env, command, args, files, directory, nil); err != nil {
		return err
	}
	return (linking{Swift: true, Testing: testing}).write(objects)
}

// entryPoint is a test runner's main unless its suite supplies one: Swift
// Testing's own entry point, which runs every test the runner links unless
// its arguments filter them.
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

// importLibraries makes the import library of each of the program's system
// libraries that names its DLL's exports in a module definition: a module
// map names the library its importers link, and Windows links a DLL through
// an import library, which neither Windows nor its SDK supplies for every
// DLL a program loads. The flags reach the libraries made.
func (p program) importLibraries(ctx context.Context, env *task.Env, chain toolchain, directory string) ([]string, error) {
	if len(p.Loaders) == 0 {
		return nil, nil
	}
	made := filepath.Join(directory, "loaders")
	var actions []task.Action
	for _, loader := range p.Loaders {
		path, err := env.Fetch(ctx, p.compileTask(loader), "interface")
		if err != nil {
			return nil, err
		}
		extracted := filepath.Join(directory, "loaders", p.compileTask(loader))
		if err := os.MkdirAll(filepath.Dir(extracted), 0755); err != nil {
			return nil, err
		}
		if err := archive.Extract(path, extracted); err != nil {
			return nil, err
		}
		definitions, err := filepath.Glob(filepath.Join(extracted, "*.def"))
		if err != nil {
			return nil, err
		}
		for _, definition := range definitions {
			if err := os.MkdirAll(made, 0755); err != nil {
				return nil, err
			}
			library := filepath.Join(made, strings.TrimSuffix(filepath.Base(definition), ".def")+".lib")
			actions = append(actions, task.Action{
				Name: p.productTask(p.Module) + ".loader." + filepath.Base(definition), Class: task.Link,
				Command: chain.command(chain.linker, directory, "/lib", "/machine:x64", "/def:"+definition, "/out:"+library),
			})
		}
	}
	if len(actions) == 0 {
		return nil, nil
	}
	if err := env.Execute(ctx, actions); err != nil {
		return nil, err
	}
	return []string{"-L", made}, nil
}
