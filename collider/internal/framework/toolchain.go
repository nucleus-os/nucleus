package framework

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/compile"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/compile/macos"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/compile/windows"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/macroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/wincross"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/winroot"
)

// toolchain is the role's compilers and the flags every compile and link
// takes.
type toolchain struct {
	swiftc, clang string
	variables     []string
	// swiftMap and clangMap keep the location of Xcode, the Windows Swift
	// distribution or a Linux checkout out of a compile's debug records.
	swiftMap, clangMap []string
	// swiftCodegen are the code generator options of a Swift compile.
	swiftCodegen []string
	// swiftTarget and clangTarget name the platform and its code
	// generation: the macOS target and SDK; on Linux, whose toolchain targets
	// its host, frame pointers, which arm64 Apple platforms always keep and
	// the backtracer and profilers unwind.
	swiftTarget, clangTarget []string
	// include holds <swift/bridging>, which C++ modules include.
	include string
	// dispatch holds libdispatch's headers on Linux, where they come with
	// the Swift toolchain.
	dispatch string
	// testing reaches Swift Testing's module and macros, testingLink its
	// library, and runtime the variables that load the toolchain's
	// libraries when a product runs: products carry no path into a
	// toolchain, which differs between machines.
	testing, testingLink, runtimeVariables []string
	// testingArchive is the static Swift Testing's, when a program links it.
	testingArchive string
	// runtime is the Swift runtime's library directory on Linux.
	runtime string
	// linker is the role's linker, on Windows LLD's lld-link, which also
	// makes import libraries.
	linker string
	// swiftLibrary are the flags of a Swift library's compile alone.
	swiftLibrary []string
	// link are the flags of every program's link.
	link []string
	// isolated runs the role's commands in the sandbox.
	isolated bool
	// root is the filesystem the role's commands run in on Linux, made of
	// the environment's trees.
	root     *process.Root
	platform Platform
}

// newToolchain is the role's toolchain for a task's run. On Linux it is the
// Swift toolchain tree at its one path inside a root of the environment's
// trees, where the checkout is read-only and each of writable, a directory
// the run writes, is not.
func newToolchain(ctx context.Context, env *task.Env, v variant, writable ...string) (toolchain, error) {
	if v.Role == role.MacOS {
		return macToolchain(env, v.Target, writable...)
	}
	if v.Role == role.Windows {
		return nativeWindowsToolchain(env, writable...)
	}
	if v.Target == Windows {
		return windowsToolchain(ctx, env, v.DynamicWindowsRuntime, writable...)
	}
	root, err := linuxroot.Compile.Root(ctx, env)
	if err != nil {
		return toolchain{}, err
	}
	chain := linuxToolchain(env.Workspace)
	chain.root = root.Read(env.Workspace).Write(writable...)
	return chain, nil
}

// planned is the role's toolchain as a compile's plan names it: every path a
// host decides is a place, and no root is opened.
func (v variant) planned(baseline role.Baseline) toolchain {
	switch {
	case v.Role == role.MacOS:
		return appleChain(macos.Xcode, v.Target).portable()
	case v.Role == role.Windows:
		return installedToolchain(windows.Installation(baseline)).portable()
	case v.Target == Windows:
		return crossToolchain(v.DynamicWindowsRuntime)
	}
	return linuxToolchain(compile.Checkout)
}

// portable spells the paths of chain's compiles as a plan does, on a host
// whose separator is another.
func (chain toolchain) portable() toolchain {
	chain.swiftc, chain.clang, chain.include = compile.Portable(chain.swiftc), compile.Portable(chain.clang), compile.Portable(chain.include)
	for _, flags := range []*[]string{&chain.swiftTarget, &chain.clangTarget, &chain.swiftMap, &chain.clangMap, &chain.testing} {
		spelled := slices.Clone(*flags)
		for i, flag := range spelled {
			spelled[i] = compile.Portable(flag)
		}
		*flags = spelled
	}
	return chain
}

// linuxToolchain is the Linux role's own, in a root of its trees, for the
// checkout at workspace.
func linuxToolchain(workspace string) toolchain {
	usr := linuxroot.SwiftRoot + "/usr"
	swiftc := linuxroot.SwiftBin + "/swiftc"
	runtime := usr + "/lib/swift/linux"
	return toolchain{
		swiftc: swiftc, clang: linuxroot.SwiftBin + "/clang",
		// The compositor's system libraries resolve through the checkout's
		// pkg-config aggregates.
		variables: []string{
			"HOME=" + process.Home,
			"PATH=" + linuxroot.SwiftBin + ":/usr/bin",
			"PKG_CONFIG_PATH=" + workspace + "/" + role.PkgConfig,
		},
		swiftTarget: linuxSwiftTarget(),
		clangTarget: linuxClangTarget(),
		// The compiler says a macro's expansion is in /tmp, and writes a path
		// relative to the compile's directory when both share a first
		// component. A relative directory shares none, wherever the checkout is.
		swiftMap:         []string{"-file-compilation-dir", "."},
		include:          usr + "/include",
		dispatch:         usr + "/lib/swift",
		testing:          []string{"-plugin-path", plugins(swiftc)},
		runtime:          runtime,
		runtimeVariables: []string{"LD_LIBRARY_PATH=" + runtime},
		isolated:         true,
		platform:         Linux,
	}
}

// windowsToolchain builds for Windows on a Linux host: the Swift toolchain's
// compilers and LLD in the same root as a Linux build, beside the trees
// wincross holds. Deployed programs hold the Swift runtime.
// The SDK uses the dynamic runtime, as SwiftPM clients do. Both link the
// framework objects statically.
func windowsToolchain(ctx context.Context, env *task.Env, dynamicRuntime bool, writable ...string) (toolchain, error) {
	root, err := linuxroot.Compile.Root(ctx, env)
	if err != nil {
		return toolchain{}, err
	}
	chain := crossToolchain(dynamicRuntime)
	chain.root = root.Read(env.Workspace).Write(writable...)
	chain.root.Binds = append(chain.root.Binds, wincross.Bind(env.Workspace))
	if !dynamicRuntime {
		static, err := windowsStatic(filepath.Join(env.Workspace, wincross.Directory, strings.TrimPrefix(wincross.Layout().SDK, wincross.Mount+"/")))
		if err != nil {
			return toolchain{}, err
		}
		chain.link = append(static, chain.link...)
	}
	return chain, nil
}

// crossToolchain is what a Linux host builds for Windows with, inside its
// root.
func crossToolchain(dynamicRuntime bool) toolchain {
	layout := wincross.Layout()
	target := layout.SwiftFlags()
	if !dynamicRuntime {
		target = append(target, "-I", layout.SDK+"/usr/lib/swift_static/windows")
	}
	// The root's paths are a Linux host's, whichever host names them.
	list := func(directories []string) string { return filepath.ToSlash(strings.Join(directories, ";")) }
	swiftc := linuxroot.SwiftBin + "/swiftc"
	testing := []string{"-plugin-path", plugins(swiftc)}
	var testingLink []string
	if dynamicRuntime {
		// Swift Testing ships as a DLL over the runtime's own.
		modules := wincross.Mount + "/" + wincross.Testing + "/lib/swift/windows"
		testing = append(testing, "-I", modules)
		testingLink = []string{"-L", modules + "/x86_64"}
	}
	return toolchain{
		swiftc: swiftc, clang: linuxroot.SwiftBin + "/clang", linker: linuxroot.SwiftBin + "/lld-link",
		variables: []string{
			"HOME=" + process.Home,
			"PATH=" + linuxroot.SwiftBin + ":/usr/bin",
			// swiftc names no library directory to its linker, and a compiler
			// it starts for a module's interface no header directory: both
			// read what a developer prompt would set.
			"INCLUDE=" + list(layout.Headers()),
			"LIB=" + list(layout.Libraries()),
		},
		swiftTarget: target,
		// Without the second flag a COFF object holds the time of its compile.
		clangTarget:  append(layout.ClangFlags(), "-gcodeview", "-mno-incremental-linker-compatible"),
		swiftLibrary: []string{"-static"},
		link:         []string{"-Xlinker", "/Brepro", "-Xlinker", "/PDBALTPATH:%_PDB%", "-Xlinker", "/noimplib"},
		include:      linuxroot.SwiftRoot + "/usr/include",
		testing:      testing,
		testingLink:  testingLink,
		isolated:     true,
		platform:     Windows,
	}
}

// nativeWindowsToolchain is the Windows role's own: the Swift toolchain's
// compilers and LLD where the swift.org installer put them, building against
// the toolset and the Windows SDK of the host's Visual Studio, every command
// in an AppContainer that reads the role's trees and the checkout and
// writes the first of writable, which also holds its home. A program links
// its frameworks statically and loads the Swift runtime's DLLs, as Swift
// Testing's own DLL does.
func nativeWindowsToolchain(env *task.Env, writable ...string) (toolchain, error) {
	if len(writable) == 0 {
		return toolchain{}, fmt.Errorf("a Windows task names the directory it owns")
	}
	installation, err := winroot.Locate(env.Baseline)
	if err != nil {
		return toolchain{}, err
	}
	chain := installedToolchain(installation)
	if chain.root, chain.variables, err = installation.Action(writable[0]); err != nil {
		return toolchain{}, err
	}
	chain.root.Read(env.Workspace).Write(writable[1:]...)
	return chain, nil
}

// installedToolchain is the Windows role's trees where installation has them.
func installedToolchain(installation winroot.Installation) toolchain {
	layout := installation.Layout()
	testing := installation.Testing()
	return toolchain{
		swiftc: installation.Tool("swiftc"), clang: installation.Tool("clang"), linker: installation.Tool("lld-link"),
		swiftTarget:  layout.SwiftFlags(),
		clangTarget:  append(layout.ClangFlags(), "-gcodeview"),
		swiftMap:     installation.SwiftMap(),
		clangMap:     installation.ClangMap(),
		swiftLibrary: []string{"-static"},
		link:         []string{"-Xlinker", "/Brepro", "-Xlinker", "/PDBALTPATH:%_PDB%", "-Xlinker", "/noimplib"},
		include:      installation.Include(),
		testing:      testing.Compile,
		testingLink:  testing.Link,
		isolated:     true,
		platform:     Windows,
	}
}

// windowsStatic are the link flags that take the Swift SDK's static
// libraries where its import libraries share their names. The driver
// searches the import libraries first, so it would load the DLLs of
// Dispatch, BlocksRuntime and ICU beside a program's static runtime.
func windowsStatic(sdk string) ([]string, error) {
	shared, err := os.ReadDir(filepath.Join(sdk, "usr", "lib", "swift", "windows", "x86_64"))
	if err != nil {
		return nil, err
	}
	const static = "usr/lib/swift_static/windows/x86_64"
	var flags []string
	for _, entry := range shared {
		if filepath.Ext(entry.Name()) == ".lib" && exists(filepath.Join(sdk, static, entry.Name())) {
			flags = append(flags, "-Xlinker", "/nodefaultlib:"+entry.Name(), "-Xlinker", path.Join(wincross.Mount, "sdk", static, entry.Name()))
		}
	}
	return flags, nil
}

// macToolchain is Xcode's toolchain for a task that owns the first of
// writable: every command runs the role's Xcode by path under a profile
// that shows Xcode, the system volume and the checkout to read and each of
// writable to write, with the fixed environment of a macOS action.
func macToolchain(env *task.Env, target Platform, writable ...string) (toolchain, error) {
	if len(writable) == 0 {
		return toolchain{}, fmt.Errorf("a macOS task names the directory it owns")
	}
	xcode, err := macroot.Role(env.Baseline.MacOS.Xcode)
	if err != nil {
		return toolchain{}, err
	}
	chain := appleChain(xcode, target)
	if chain.root, chain.variables, err = xcode.Action(writable[0]); err != nil {
		return toolchain{}, err
	}
	chain.root.Read(env.Workspace).Write(writable[1:]...)
	return chain, nil
}

func appleChain(x macroot.Xcode, target Platform) toolchain {
	if target == "" {
		target = MacOS
	}
	chain := xcodeToolchain(x, target)
	chain.isolated = true
	// A macro's plugin runs inside the action's profile, where the compiler
	// can apply no second one.
	chain.swiftTarget = append(chain.swiftTarget, "-disable-sandbox")
	chain.swiftMap = []string{"-debug-prefix-map", x.Map()}
	// LLVM's early if-conversion chooses between a branch and a select by a
	// trace estimate that differs between runs of one compiler on one input.
	// Without it the compiler writes the same bytes every time.
	chain.swiftCodegen = []string{"-Xllvm", "-aarch64-enable-early-ifcvt=false"}
	chain.clangMap = []string{"-ffile-prefix-map=" + x.Map()}
	return chain
}

// xcodeToolchain is the compilers, the SDK and Swift Testing of xcode by
// path, as an action under the profile and a program the host starts both
// name them.
func xcodeToolchain(xcode macroot.Xcode, target Platform) toolchain {
	triple := macroot.Target
	if target.mobileApple() {
		destination := macroot.Device
		if target == IOSSimulator {
			destination = macroot.Simulator
		}
		xcode.Platform = destination.Platform(xcode)
		xcode.SDK = destination.Sysroot(xcode)
		triple = destination.Triple
	}
	compilers := filepath.Join(xcode.Toolchain(), "bin")
	swiftc := filepath.Join(compilers, "swiftc")
	frameworks := filepath.Join(xcode.Platform, "Developer", "Library", "Frameworks")
	libraries := filepath.Join(xcode.Platform, "Developer", "usr", "lib")
	return toolchain{
		swiftc: swiftc, clang: filepath.Join(compilers, "clang"),
		swiftTarget:      []string{"-target", triple, "-sdk", xcode.SDK},
		clangTarget:      []string{"-target", triple, "-isysroot", xcode.SDK},
		include:          filepath.Join(xcode.Toolchain(), "include"),
		testing:          []string{"-F", frameworks, "-plugin-path", plugins(swiftc)},
		testingLink:      []string{"-F", frameworks},
		runtimeVariables: []string{"DYLD_FRAMEWORK_PATH=" + frameworks, "DYLD_LIBRARY_PATH=" + libraries},
		platform:         target,
	}
}

// command is a command of the role in directory, inside the toolchain's
// root when it has one.
func (chain toolchain) command(path, directory string, args ...string) process.Command {
	return process.Command{Path: path, Args: args, Dir: directory, Env: chain.variables, Isolated: chain.isolated, Root: chain.root}
}

// hostTree is the Swift toolchain tree's directory on a Linux host, for a
// program the host itself starts. It is empty on macOS, which reads Xcode
// where it is installed.
func (build Build) hostTree(ctx context.Context, env *task.Env) (string, error) {
	if build.Role != role.Linux {
		return "", nil
	}
	return env.Environment(ctx, linuxroot.Swift)
}

// hostToolchain is the role's toolchain as a program the host starts reads
// it: on macOS the Xcode the role declares as xcode, by path, and on Linux
// the Swift toolchain tree at tree, its directory in the account's cache,
// beside the host's own system headers and libraries. An editor's language
// server and a lane that needs the host's devices use it.
func hostToolchain(owner, xcode, workspace, tree string) (toolchain, error) {
	if owner == role.MacOS {
		xcode, err := macroot.Role(xcode)
		if err != nil {
			return toolchain{}, err
		}
		chain := xcodeToolchain(xcode, MacOS)
		// A program the host starts keeps the caller's home and reaches
		// the role's Xcode through the launchers of /usr/bin.
		chain.variables = append(hostVariables(), "DEVELOPER_DIR="+xcode.Developer, "PATH=/usr/bin:/bin")
		return chain, nil
	}
	usr := filepath.Join(tree, "usr")
	bin := filepath.Join(usr, "bin")
	runtime := filepath.Join(usr, "lib", "swift", "linux")
	swiftc := filepath.Join(bin, "swiftc")
	// The compositor's system libraries resolve through the checkout's
	// pkg-config aggregates.
	variables := append(hostVariables(),
		"PATH="+bin+":/usr/bin:/bin",
		"PKG_CONFIG_PATH="+filepath.Join(workspace, role.PkgConfig),
	)
	return toolchain{
		swiftc: swiftc, clang: filepath.Join(bin, "clang"), variables: variables,
		swiftTarget:      linuxSwiftTarget(),
		clangTarget:      linuxClangTarget(),
		include:          filepath.Join(usr, "include"),
		dispatch:         filepath.Join(usr, "lib", "swift"),
		testing:          []string{"-plugin-path", plugins(swiftc)},
		runtime:          runtime,
		runtimeVariables: []string{"LD_LIBRARY_PATH=" + runtime},
		isolated:         true,
		platform:         Linux,
	}, nil
}

// linuxSwiftTarget and linuxClangTarget are Linux's code generation: the
// processor every Linux product requires, and frame pointers.
func linuxSwiftTarget() []string {
	return append(linuxroot.SwiftProcessor(), "-Xcc", "-fno-omit-frame-pointer")
}

func linuxClangTarget() []string {
	return append(linuxroot.ClangProcessor(), "-fno-omit-frame-pointer")
}

// staticTesting makes the toolchain use the static Swift Testing that
// producer's tree holds, when it names one.
func (chain *toolchain) staticTesting(ctx context.Context, env *task.Env, producer string) error {
	if producer == "" {
		return nil
	}
	tree, err := env.Tree(ctx, producer)
	if err != nil {
		return err
	}
	chain.testing = append([]string{"-I", tree}, chain.testing...)
	chain.testingLink = append([]string{"-L", tree}, chain.testingLink...)
	chain.testingArchive = filepath.Join(tree, "libTesting.a")
	return nil
}

// plugins is the directory of Swift Testing's macro plugin, which the
// compiler's default plugin path does not search.
func plugins(swiftc string) string {
	return path.Join(path.Dir(path.Dir(filepath.ToSlash(swiftc))), "lib", "swift", "host", "plugins", "testing")
}

// systemLinks are the linker flags pkg-config has for each of the system
// libraries names on Linux.
func (chain toolchain) systemLinks(names []string) ([]string, error) {
	var flags []string
	for _, name := range names {
		command := chain.command("/usr/bin/pkg-config", "", "--libs", name).Exec()
		var stderr bytes.Buffer
		command.Stderr = &stderr
		output, err := command.Output()
		if err != nil {
			return nil, fmt.Errorf("pkg-config --libs %s: %w: %s", name, err, stderr.String())
		}
		flags = append(flags, strings.Fields(string(output))...)
	}
	return flags, nil
}

// libraryName is a unit's shared library file on platform.
func libraryName(name string, platform Platform) string {
	switch platform {
	case MacOS:
		return "lib" + name + ".dylib"
	case Windows:
		return name + ".dll"
	}
	return "lib" + name + ".so"
}

// programName is an executable's file on platform.
func programName(name string, platform Platform) string {
	if platform == Windows {
		return name + ".exe"
	}
	return name
}

// sourceFiles lists the files under the module's directory with one of
// extensions, sorted, leaving out its exclusions.
func (c compilation) sourceFiles(root string, extensions ...string) ([]string, error) {
	excluded := map[string]bool{}
	for _, exclusion := range c.Exclude {
		excluded[filepath.Join(root, exclusion)] = true
	}
	var files []string
	err := filepath.WalkDir(root, func(path string, entry os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if excluded[path] {
			if entry.IsDir() {
				return filepath.SkipDir
			}
			return nil
		}
		if !entry.IsDir() {
			for _, extension := range extensions {
				if filepath.Ext(path) == extension {
					files = append(files, path)
				}
			}
		}
		return nil
	})
	return files, err
}

// importsTesting reports whether any of files, which read opens, imports
// Swift Testing, as test suites and their support modules do.
func importsTesting(files []string, read func(string) ([]byte, error)) (bool, error) {
	for _, file := range files {
		data, err := read(file)
		if err != nil {
			return false, err
		}
		for line := range strings.Lines(string(data)) {
			fields := strings.Fields(line)
			if len(fields) >= 2 && fields[len(fields)-1] == "Testing" && fields[len(fields)-2] == "import" {
				return true, nil
			}
		}
	}
	return false, nil
}

// hostVariables are what a program the host starts keeps of the caller's
// environment: its home and its temporary directory.
func hostVariables() []string {
	variables := []string{"HOME=" + os.Getenv("HOME")}
	if temporary, ok := os.LookupEnv("TMPDIR"); ok {
		variables = append(variables, "TMPDIR="+temporary)
	}
	return variables
}

// RunEnvironment contains the toolchain settings needed to launch a built program.
type RunEnvironment struct {
	Swiftc, Runtime             string
	Variables, RuntimeVariables []string
	Isolated                    bool
	// Root is the filesystem the program runs in, when it runs apart from
	// the host's, and Toolchain the host directory that holds the
	// toolchain's usr either way.
	Root      *process.Root
	Toolchain string
}

// TestRoot is the Linux environment the programs of roots run in when they
// need nothing of the host: the test environment, with ICU for a program
// that holds Hermes, whose Intl loads the system's when a runtime starts.
func (build Build) TestRoot(roots []string) linuxroot.Environment {
	environment := linuxroot.TestRun
	for _, root := range roots {
		programs := append([]string{root}, build.executables(build.Graph.Module(root))...)
		for _, program := range programs {
			if build.usesHermes(append([]string{program}, build.linkDependencies(build.Graph.Module(program))...)...) {
				environment.Layers = append(slices.Clone(environment.Layers), linuxroot.ICU)
				return environment
			}
		}
	}
	return environment
}

// TestEnvironment launches the built programs of roots, which need nothing
// of the host, inside a root where the checkout is read-only and each of
// writable is not: on Linux a root of the test environment's trees, and on
// macOS the root of an action that owns the first of writable.
func (build Build) TestEnvironment(ctx context.Context, env *task.Env, roots []string, writable ...string) (RunEnvironment, error) {
	if build.Role == role.Windows {
		// The program loads the Swift runtime's DLLs and Swift Testing's
		// from the role's trees, which the action's root shows.
		if len(writable) == 0 {
			return RunEnvironment{}, fmt.Errorf("a Windows run names the directory it owns")
		}
		installation, err := winroot.Locate(env.Baseline)
		if err != nil {
			return RunEnvironment{}, err
		}
		root, variables, err := installation.Action(writable[0])
		if err != nil {
			return RunEnvironment{}, err
		}
		root.Read(env.Workspace).Write(writable[1:]...)
		return RunEnvironment{
			Swiftc: installation.Tool("swiftc"), Isolated: true, Root: root,
			Variables: winroot.Search(variables, installation.Testing().Libraries),
		}, nil
	}
	if build.Role == role.MacOS {
		// A Mac's root shows the same Xcode a compile reads: the program
		// loads Swift Testing from its platform.
		chain, err := macToolchain(env, MacOS, writable...)
		if err != nil {
			return RunEnvironment{}, err
		}
		return RunEnvironment{
			Swiftc: chain.swiftc, Isolated: true, Root: chain.root,
			Variables: chain.variables, RuntimeVariables: chain.runtimeVariables,
			Toolchain: filepath.Dir(filepath.Dir(filepath.Dir(chain.swiftc))),
		}, nil
	}
	root, err := build.TestRoot(roots).Root(ctx, env)
	if err != nil {
		return RunEnvironment{}, err
	}
	root.Read(env.Workspace).Write(writable...)
	toolchain, err := env.Environment(ctx, linuxroot.Swift)
	if err != nil {
		return RunEnvironment{}, err
	}
	runtime := linuxroot.SwiftRoot + "/usr/lib/swift/linux"
	return RunEnvironment{
		Swiftc: linuxroot.SwiftBin + "/swiftc", Runtime: runtime, Isolated: true, Root: root, Toolchain: toolchain,
		Variables:        []string{"HOME=" + process.Home, "PATH=" + linuxroot.SwiftBin + ":/usr/bin"},
		RuntimeVariables: []string{"LD_LIBRARY_PATH=" + runtime},
	}, nil
}

// RunEnvironment launches a built program on the host itself, which holds
// the devices and services the program needs. On Linux the program loads
// the Swift runtime of the toolchain's tree and the host's own libraries.
func (build Build) RunEnvironment(ctx context.Context, env *task.Env) (RunEnvironment, error) {
	tree, err := build.hostTree(ctx, env)
	if err != nil {
		return RunEnvironment{}, err
	}
	chain, err := hostToolchain(build.Role, env.Baseline.MacOS.Xcode, env.Workspace, tree)
	if err != nil {
		return RunEnvironment{}, err
	}
	return RunEnvironment{
		Swiftc: chain.swiftc, Runtime: chain.runtime, Isolated: chain.isolated,
		Variables: chain.variables, RuntimeVariables: chain.runtimeVariables,
		Toolchain: filepath.Dir(filepath.Dir(filepath.Dir(chain.swiftc))),
	}, nil
}

// swiftDebug keeps CodeView paired with -g. The public interface loader
// only typechecks, so its target must be usable without either flag.
func (chain toolchain) swiftDebug() []string {
	if chain.platform == Windows {
		return []string{"-g", "-debug-info-format=codeview"}
	}
	return []string{"-g"}
}
