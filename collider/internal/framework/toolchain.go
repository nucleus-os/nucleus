package framework

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/macroot"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// toolchain is the role's compilers and the flags every compile and link
// takes.
type toolchain struct {
	swiftc, clang string
	// dsymutil is the debug information bundler of a confined Mac.
	dsymutil  string
	variables []string
	// swiftMap and clangMap name Xcode's developer directory, which a
	// confined Mac's compilers are given by path, as its usual place in
	// what a compile writes.
	swiftMap, clangMap []string
	// swiftTarget and clangTarget name the platform and its code
	// generation: the macOS target and SDK; on Linux, whose toolchain targets
	// its host, frame pointers, which arm64 Apple platforms always keep and
	// the backtracer and profilers unwind.
	swiftTarget, clangTarget []string
	// include holds <swift/bridging>, which C++ modules include.
	include string
	// testing reaches Swift Testing's module and macros, testingLink its
	// library, and runtime the variables that load the toolchain's
	// libraries when a product runs: products carry no path into a
	// toolchain, which differs between machines.
	testing, testingLink, runtimeVariables []string
	// runtime is the Swift runtime's library directory on Linux.
	runtime string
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
func newToolchain(ctx context.Context, env *task.Env, owner string, writable ...string) (toolchain, error) {
	if owner == role.MacOS && env.Confined {
		return confinedToolchain(env, writable...)
	}
	if owner == role.MacOS {
		return hostToolchain(ctx, owner, env.Workspace, "")
	}
	root, err := linuxroot.Compile.Root(ctx, env)
	if err != nil {
		return toolchain{}, err
	}
	root.Read(env.Workspace).Write(writable...)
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
			"PKG_CONFIG_PATH=" + filepath.Join(env.Workspace, role.PkgConfig),
		},
		swiftTarget:      linuxSwiftTarget(),
		clangTarget:      linuxClangTarget(),
		include:          usr + "/include",
		testing:          []string{"-plugin-path", plugins(swiftc)},
		runtime:          runtime,
		runtimeVariables: []string{"LD_LIBRARY_PATH=" + runtime},
		isolated:         true,
		root:             root,
		platform:         Linux,
	}, nil
}

// confinedToolchain is Xcode's toolchain for a task that owns the first of
// writable: every command runs Xcode's programs by path under a profile
// that shows Xcode, the system volume and the checkout to read and each of
// writable to write, with the fixed environment of a macOS action.
func confinedToolchain(env *task.Env, writable ...string) (toolchain, error) {
	if len(writable) == 0 {
		return toolchain{}, fmt.Errorf("a confined macOS task names the directory it owns")
	}
	xcode, err := macroot.Selected()
	if err != nil {
		return toolchain{}, err
	}
	root, variables, err := xcode.Action(writable[0])
	if err != nil {
		return toolchain{}, err
	}
	root.Read(env.Workspace).Write(writable[1:]...)
	tools := map[string]string{}
	for _, name := range []string{"swiftc", "clang", "dsymutil"} {
		if tools[name], err = xcode.Tool(name); err != nil {
			return toolchain{}, err
		}
	}
	frameworks := filepath.Join(xcode.Platform, "Developer", "Library", "Frameworks")
	libraries := filepath.Join(xcode.Platform, "Developer", "usr", "lib")
	return toolchain{
		swiftc: tools["swiftc"], clang: tools["clang"], dsymutil: tools["dsymutil"], variables: variables,
		// A macro's plugin runs inside the action's profile, where the
		// compiler can apply no second one.
		swiftTarget:      []string{"-target", macOSTarget, "-sdk", xcode.SDK, "-disable-sandbox"},
		clangTarget:      []string{"-target", macOSTarget, "-isysroot", xcode.SDK},
		swiftMap:         []string{"-debug-prefix-map", xcode.Map()},
		clangMap:         []string{"-ffile-prefix-map=" + xcode.Map()},
		include:          filepath.Join(xcode.Toolchain(), "include"),
		testing:          []string{"-F", frameworks, "-plugin-path", plugins(tools["swiftc"])},
		testingLink:      []string{"-F", frameworks},
		runtimeVariables: []string{"DYLD_FRAMEWORK_PATH=" + frameworks, "DYLD_LIBRARY_PATH=" + libraries},
		isolated:         true,
		root:             root,
		platform:         MacOS,
	}, nil
}

// command is a command of the role in directory, inside the toolchain's
// root when it has one.
func (chain toolchain) command(path, directory string, args ...string) process.Command {
	return process.Command{Path: path, Args: args, Dir: directory, Env: chain.variables, Isolated: chain.isolated, Root: chain.root}
}

// symbols is the command that gathers a linked image's debug information
// into a bundle. An unconfined Mac finds the program through xcrun.
func (chain toolchain) symbols(directory string, args ...string) process.Command {
	if chain.dsymutil == "" {
		return process.Command{Path: "/usr/bin/xcrun", Args: append([]string{"dsymutil"}, args...), Dir: directory, Env: chain.variables}
	}
	return chain.command(chain.dsymutil, directory, args...)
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
// it: Xcode's on macOS, and on Linux the Swift toolchain tree at tree, its
// directory in the account's cache, beside the host's own system headers
// and libraries. An editor's language server, a lane that needs the host's
// devices and Xcode's builds use it.
func hostToolchain(ctx context.Context, owner, workspace, tree string) (toolchain, error) {
	if owner == role.MacOS {
		variables := Xcode()
		query := func(args ...string) (string, error) {
			command := exec.CommandContext(ctx, "/usr/bin/xcrun", args...)
			command.Env = variables
			var stderr bytes.Buffer
			command.Stderr = &stderr
			output, err := command.Output()
			if err != nil {
				return "", fmt.Errorf("xcrun %s: %w: %s", strings.Join(args, " "), err, stderr.String())
			}
			return strings.TrimSpace(string(output)), nil
		}
		swiftc, err := query("--find", "swiftc")
		if err != nil {
			return toolchain{}, err
		}
		clang, err := query("--find", "clang")
		if err != nil {
			return toolchain{}, err
		}
		sdk, err := query("--sdk", "macosx", "--show-sdk-path")
		if err != nil {
			return toolchain{}, err
		}
		platform, err := query("--sdk", "macosx", "--show-sdk-platform-path")
		if err != nil {
			return toolchain{}, err
		}
		frameworks := filepath.Join(platform, "Developer", "Library", "Frameworks")
		libraries := filepath.Join(platform, "Developer", "usr", "lib")
		return toolchain{
			swiftc: swiftc, clang: clang, variables: variables,
			swiftTarget:      []string{"-target", macOSTarget, "-sdk", sdk},
			clangTarget:      []string{"-target", macOSTarget, "-isysroot", sdk},
			include:          filepath.Join(filepath.Dir(filepath.Dir(swiftc)), "include"),
			testing:          []string{"-F", frameworks, "-plugin-path", plugins(swiftc)},
			testingLink:      []string{"-F", frameworks},
			runtimeVariables: []string{"DYLD_FRAMEWORK_PATH=" + frameworks, "DYLD_LIBRARY_PATH=" + libraries},
			platform:         MacOS,
		}, nil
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
		testing:          []string{"-plugin-path", plugins(swiftc)},
		runtime:          runtime,
		runtimeVariables: []string{"LD_LIBRARY_PATH=" + runtime},
		isolated:         true,
		platform:         Linux,
	}, nil
}

const macOSTarget = "arm64-apple-macos27"

// linuxSwiftTarget and linuxClangTarget are Linux's code generation: the
// processor every Linux product requires, and frame pointers.
func linuxSwiftTarget() []string {
	return append(linuxroot.SwiftProcessor(), "-Xcc", "-fno-omit-frame-pointer")
}

func linuxClangTarget() []string {
	return append(linuxroot.ClangProcessor(), "-fno-omit-frame-pointer")
}

// plugins is the directory of Swift Testing's macro plugin, which the
// compiler's default plugin path does not search.
func plugins(swiftc string) string {
	return filepath.Join(filepath.Dir(filepath.Dir(swiftc)), "lib", "swift", "host", "plugins", "testing")
}

// pkgConfig reads a system library's compiler or linker flags on Linux.
func (chain toolchain) pkgConfig(module, query string) ([]string, error) {
	command := chain.command("/usr/bin/pkg-config", "", query, module).Exec()
	var stderr bytes.Buffer
	command.Stderr = &stderr
	output, err := command.Output()
	if err != nil {
		return nil, fmt.Errorf("pkg-config %s %s: %w: %s", query, module, err, stderr.String())
	}
	return strings.Fields(string(output)), nil
}

// libraryName is a unit's shared library file on platform.
func libraryName(name string, platform Platform) string {
	if platform == MacOS {
		return "lib" + name + ".dylib"
	}
	return "lib" + name + ".so"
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

// importsTesting reports whether any of files imports Swift Testing, which
// test suites and their support modules do.
func importsTesting(files []string) (bool, error) {
	for _, file := range files {
		data, err := os.ReadFile(file)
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

// Xcode returns the environment the macOS role's tools run in. /usr/bin
// holds the launchers that lead to the selected Xcode's.
func Xcode() []string {
	variables := hostVariables()
	if developer, ok := os.LookupEnv("DEVELOPER_DIR"); ok {
		variables = append(variables, "DEVELOPER_DIR="+developer)
	}
	return append(variables, "PATH=/usr/bin:/bin")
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

// TestEnvironment launches a built program that needs nothing of the host
// inside a root, where the checkout is read-only and each of writable is
// not: on Linux a root of the test environment's trees, and on macOS the
// root of an action that owns the first of writable.
func (build Build) TestEnvironment(ctx context.Context, env *task.Env, writable ...string) (RunEnvironment, error) {
	if build.Role == role.MacOS {
		// A Mac's root shows the same Xcode a compile reads: the program
		// loads Swift Testing from its platform.
		chain, err := confinedToolchain(env, writable...)
		if err != nil {
			return RunEnvironment{}, err
		}
		return RunEnvironment{
			Swiftc: chain.swiftc, Isolated: true, Root: chain.root,
			Variables: chain.variables, RuntimeVariables: chain.runtimeVariables,
			Toolchain: filepath.Dir(filepath.Dir(filepath.Dir(chain.swiftc))),
		}, nil
	}
	root, err := linuxroot.TestRun.Root(ctx, env)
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
	chain, err := hostToolchain(ctx, build.Role, env.Workspace, tree)
	if err != nil {
		return RunEnvironment{}, err
	}
	return RunEnvironment{
		Swiftc: chain.swiftc, Runtime: chain.runtime, Isolated: chain.isolated,
		Variables: chain.variables, RuntimeVariables: chain.runtimeVariables,
		Toolchain: filepath.Dir(filepath.Dir(filepath.Dir(chain.swiftc))),
	}, nil
}
