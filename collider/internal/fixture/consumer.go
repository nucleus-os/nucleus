// Package fixture builds and runs the integration fixtures that consume
// Nucleus as a third party does.
package fixture

import (
	"bytes"
	"context"
	"debug/elf"
	"debug/macho"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/macroot"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdkfixture"
	"github.com/nucleus-os/nucleus/collider/internal/sdklayout"
	"github.com/nucleus-os/nucleus/collider/internal/sdkrepo"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/fixture"

const (
	consumer = "integration-tests/sdk-consumer"
	// application is the fixture's program that renders through Nucleus,
	// which the build links and no headless run starts.
	application = "SDKConsumer"
)

// Record is the passing result of a fixture run.
type Record struct {
	Fixture string   `json:"fixture"`
	Package string   `json:"package"`
	Ran     []string `json:"ran"`
}

// linuxPackages are the system libraries an application loads, which every
// desktop installs, and the Vulkan driver the GPU client renders through
// without a GPU. None is a development package: the SDK holds what a link
// needs of these libraries.
var linuxPackages = []string{
	"libdrm2", "libfontconfig1", "libgbm1", "libsystemd0", "libvulkan1", "libwayland-client0", "libxkbcommon0",
	"mesa-vulkan-drivers",
}

// toolchainPackages are what the stock Swift toolchain asks of an Ubuntu
// host beyond its base system to resolve, compile and link a package: the
// shared libraries SwiftPM and the driver load, the linker its clang
// starts, and the C library's and GCC's development files. The toolchain's
// own installation instructions name them. SwiftPM also starts git, which
// the launcher requires before any task runs.
var toolchainPackages = []string{
	"binutils", "libc6-dev", "libcurl4t64", "libgcc-15-dev", "libncurses6", "libsqlite3-0", "libstdc++-15-dev",
	"libxml2-16",
}

// staticRuntime are the arguments the README gives for a program that holds
// the Swift runtime. The default linker drops symbols the static Foundation
// needs, so LLD links it.
var staticRuntime = []string{"--static-swift-stdlib", "-Xswiftc", "-use-ld=lld"}

// holdsSwift requires the program at path to load no library of the Swift
// runtime.
func holdsSwift(path string) error {
	file, err := elf.Open(path)
	if err != nil {
		return err
	}
	defer file.Close()
	libraries, err := file.ImportedLibraries()
	if err != nil {
		return err
	}
	for _, library := range libraries {
		for _, runtime := range []string{"libswift", "libFoundation", "lib_Foundation", "libdispatch", "libBlocksRuntime"} {
			if strings.HasPrefix(library, runtime) {
				return fmt.Errorf("%s loads %s", path, library)
			}
		}
	}
	return nil
}

// loadsOnlyTheSystem requires the macOS program at path to load nothing an
// application would have to embed and sign.
func loadsOnlyTheSystem(path string) error {
	file, err := macho.Open(path)
	if err != nil {
		return err
	}
	defer file.Close()
	libraries, err := file.ImportedLibraries()
	if err != nil {
		return err
	}
	for _, library := range libraries {
		if !strings.HasPrefix(library, "/usr/lib/") && !strings.HasPrefix(library, "/System/Library/") {
			return fmt.Errorf("%s loads %s", path, library)
		}
	}
	return nil
}

// checksProcessor requires the program at path to hold the SDK's check of
// the processor it starts on.
func checksProcessor(path string) error {
	file, err := elf.Open(path)
	if err != nil {
		return err
	}
	defer file.Close()
	symbols, err := file.Symbols()
	if err != nil {
		return err
	}
	if !slices.ContainsFunc(symbols, func(symbol elf.Symbol) bool {
		return symbol.Name == sdklayout.ProcessorCheck && symbol.Section != elf.SHN_UNDEF
	}) {
		return fmt.Errorf("%s does not check its processor", path)
	}
	return nil
}

// Consumer resolves the platform's finished SDK package, which the task pkg
// assembles, as an application resolves a public version: from a repository
// at the package's own tree, with the very downloads a version carries,
// against the checksums the manifest names. It builds the consumer fixture
// against it with the role's plain
// swift build, debug and release, and runs the headless clients of each. On
// Linux nothing reaches the network, and the release build holds the Swift
// runtime. It runs on
// the host itself, as an application developer's build does: on Linux with
// the stock toolchain of the Swift tree, the host's own installation of what
// that toolchain asks of a host, and the system libraries a desktop has.
func Consumer(name, owner, pkg string) task.Task {
	tools := []string{"swift"}
	if owner == role.Linux {
		tools = slices.Concat(toolchainPackages, linuxPackages)
	}
	return task.Task{
		Name:    name,
		Role:    owner,
		Needs:   []string{pkg},
		Recipe:  recipe,
		Outputs: []string{"record"},
		Tools:   tools,
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			digest, err := env.Digest(pkg, "release")
			if err != nil {
				return identity.Inputs{}, err
			}
			consumed := map[string]string{"release": digest}
			if owner == role.Linux {
				if err := linuxroot.Toolchain.Consume(env, consumed); err != nil {
					return identity.Inputs{}, err
				}
			}
			sources, err := identity.GitSources(ctx, env.Workspace, []string{consumer})
			return identity.Inputs{Sources: sources, Consumed: consumed}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			finished, err := env.Fetch(ctx, pkg, "release")
			if err != nil {
				return nil, err
			}
			state := filepath.Join(directory, "swiftpm-state")
			cache := filepath.Join(state, "cache")
			staged, err := sdkrepo.Stage(ctx, finished, filepath.Join(directory, "sdk"), cache)
			if err != nil {
				return nil, err
			}
			work := filepath.Join(directory, "consumer")
			if err := os.CopyFS(work, os.DirFS(filepath.Join(env.Workspace, consumer))); err != nil {
				return nil, err
			}
			if err := sdkfixture.Select(work, staged.Version); err != nil {
				return nil, err
			}
			swift := "/usr/bin/swift"
			// SwiftPM clones the mirror with git from PATH. The consumer
			// resolves as a fresh machine does: the account's fingerprint store
			// and repository cache take no part.
			variables := []string{"HOME=" + directory}
			if owner == role.Linux {
				tree, err := env.Environment(ctx, linuxroot.Swift)
				if err != nil {
					return nil, err
				}
				swift = filepath.Join(tree, "usr", "bin", "swift")
			} else {
				// The launchers of /usr/bin lead to the Xcode the host
				// selects, and SwiftPM's build service asks the host for
				// that selection whatever its environment names. The check
				// is of the role's Xcode, so the host selects it.
				xcode, err := macroot.Role(env.Baseline.MacOS.Xcode)
				if err != nil {
					return nil, err
				}
				selection, err := macroot.Selection()
				if err != nil {
					return nil, err
				}
				if selected, err := macroot.At(selection); err != nil || selected.Developer != xcode.Developer {
					return nil, fmt.Errorf("%s builds with the Xcode this host selects, %s, and checks %s: sudo xcode-select -s %s", name, selection, xcode.Version, xcode.Developer)
				}
				variables = append(variables, "DEVELOPER_DIR="+xcode.Developer)
				// SwiftPM reports a missing Metal compiler as a shader that
				// fails to compile, and never says why.
				metal := exec.CommandContext(ctx, "/usr/bin/xcrun", "metal", "--version")
				metal.Env = append(slices.Clone(variables), "PATH=/usr/bin:/bin")
				if out, err := metal.CombinedOutput(); err != nil {
					return nil, fmt.Errorf("%s compiles an application's Metal shaders, and this host cannot run the Metal compiler: xcodebuild -downloadComponent MetalToolchain: %w: %s", name, err, bytes.TrimSpace(out))
				}
			}
			variables = append(variables, "PATH="+filepath.Dir(swift)+":/usr/bin:/bin")
			isolation := []string{"--security-path", filepath.Join(state, "security"), "--cache-path", cache}
			command := func(args ...string) process.Command {
				return process.Command{Path: swift, Args: args, Dir: work, Env: variables, Isolated: owner == role.Linux}
			}
			build := func(args ...string) process.Command {
				return command(slices.Concat([]string{"build", "--disable-automatic-resolution"}, isolation, args)...)
			}
			actions := []task.Action{
				{Name: name + ".mirror", Command: command("package", "config", "set-mirror", "--original", sdkfixture.URL, "--mirror", staged.Mirror)},
				{
					Name: name + ".resolve", After: []string{name + ".mirror"},
					Command: command(append([]string{"package", "resolve"}, isolation...)...),
				},
				{Name: name + ".build", After: []string{name + ".resolve"}, Exclusive: true, Command: build()},
			}
			clients := []string{"GPUConsumer", "FoundationConsumer", "RetainedLayoutConsumer"}
			if owner == role.Linux {
				clients = append(clients, "DesktopConsumer")
			}
			after := name + ".build"
			for _, client := range clients {
				action := name + ".run." + client
				actions = append(actions, task.Action{
					Name: action, After: []string{after},
					Command: command(append(append([]string{"run", "--skip-build"}, isolation...), client)...),
				})
				after = action
			}
			release := filepath.Join(work, ".build", "release")
			// The programs an application ships.
			shipped := []string{"-c", "release"}
			if owner == role.Linux {
				shipped = append(shipped, staticRuntime...)
			}
			actions = append(actions, task.Action{
				Name: name + ".build-release", After: []string{after}, Exclusive: true, Command: build(shipped...),
			})
			for _, client := range clients {
				actions = append(actions, task.Action{
					Name: name + ".run-release." + client, After: []string{name + ".build-release"},
					Command: process.Command{Path: filepath.Join(release, client), Dir: release, Env: variables, Isolated: owner == role.Linux},
				})
			}
			if err := env.Execute(ctx, actions); err != nil {
				return nil, err
			}
			if owner == role.Linux {
				for _, client := range append(slices.Clone(clients), application) {
					if err := holdsSwift(filepath.Join(release, client)); err != nil {
						return nil, err
					}
				}
				// The SDK is compiled for the processor Linux products need,
				// and every program linked from it checks for that processor,
				// by either linker and however little of Nucleus it uses.
				for _, configuration := range []string{"debug", "release"} {
					if err := checksProcessor(filepath.Join(work, ".build", configuration, "FoundationConsumer")); err != nil {
						return nil, err
					}
				}
			}
			if owner == role.MacOS {
				for _, client := range append(slices.Clone(clients), application) {
					if err := loadsOnlyTheSystem(filepath.Join(release, client)); err != nil {
						return nil, err
					}
				}
			}
			digest, err := env.Digest(pkg, "release")
			if err != nil {
				return nil, err
			}
			record, err := json.Marshal(Record{Fixture: consumer, Package: digest, Ran: clients})
			if err != nil {
				return nil, fmt.Errorf("encode the fixture record: %w", err)
			}
			path := filepath.Join(directory, "record")
			return map[string]string{"record": path}, os.WriteFile(path, record, 0644)
		},
	}
}
