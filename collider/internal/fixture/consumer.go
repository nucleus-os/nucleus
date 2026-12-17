// Package fixture builds and runs the integration fixtures that consume
// Nucleus as a third party does.
package fixture

import (
	"context"
	"encoding/json"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"slices"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/macroot"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdkrepo"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/fixture"

const (
	consumer = "integration-tests/sdk-consumer"
	// application is the fixture's program that renders through Nucleus,
	// which the build links and no headless run starts.
	application = "SDKConsumer"
	sdkURL      = "https://github.com/nucleus-os/nucleus-sdk"
)

// Record is the passing result of a fixture run.
type Record struct {
	Fixture string   `json:"fixture"`
	Package string   `json:"package"`
	Ran     []string `json:"ran"`
}

// LinuxPackages are the development packages the SDK's README tells a Linux
// application developer to install, and the Vulkan driver the GPU client
// renders through without a GPU.
var LinuxPackages = []string{
	"libdrm-dev", "libfontconfig-dev", "libfreetype-dev", "libgbm-dev", "libsystemd-dev", "libvulkan-dev",
	"libwayland-dev", "libxkbcommon-dev", "mesa-vulkan-drivers", "pkgconf", "zlib1g-dev",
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

// Consumer resolves the platform's SDK slice as the published package,
// builds the consumer fixture against it with the role's plain
// swift build, and runs the headless clients. On Linux, dependency resolution
// reaches the network and the build and run are offline. It runs on the
// host itself, as an application developer's build does: on Linux with the
// stock toolchain of the Swift tree and the host's own installation of what
// that toolchain asks of a host and of the packages the README names.
func Consumer(name, owner, slice string) task.Task {
	tools := []string{"swift"}
	if owner == role.Linux {
		tools = slices.Concat(toolchainPackages, LinuxPackages)
	}
	return task.Task{
		Name:    name,
		Role:    owner,
		Needs:   []string{slice},
		Recipe:  recipe,
		Outputs: []string{"record"},
		Tools:   tools,
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			pkg, err := env.Digest(slice, "package")
			if err != nil {
				return identity.Inputs{}, err
			}
			consumed := map[string]string{"package": pkg}
			if owner == role.Linux {
				if err := linuxroot.Toolchain.Consume(env, consumed); err != nil {
					return identity.Inputs{}, err
				}
			}
			sources, err := identity.GitSources(ctx, env.Workspace, []string{consumer})
			return identity.Inputs{Sources: sources, Consumed: consumed}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			pkg, err := env.Fetch(ctx, slice, "package")
			if err != nil {
				return nil, err
			}
			repository := filepath.Join(directory, "sdk")
			if _, err := sdkrepo.Materialize(ctx, pkg, repository); err != nil {
				return nil, err
			}
			work := filepath.Join(directory, "consumer")
			if err := os.CopyFS(work, os.DirFS(filepath.Join(env.Workspace, consumer))); err != nil {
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
			}
			variables = append(variables, "PATH="+filepath.Dir(swift)+":/usr/bin:/bin")
			state := filepath.Join(directory, "swiftpm-state")
			isolation := []string{"--security-path", filepath.Join(state, "security"), "--cache-path", filepath.Join(state, "cache")}
			command := func(offline bool, args ...string) process.Command {
				return process.Command{Path: swift, Args: args, Dir: work, Env: variables, Isolated: offline && owner == role.Linux}
			}
			mirror := (&url.URL{Scheme: "file", Path: filepath.Join(repository, "nucleus-sdk.git")}).String()
			actions := []task.Action{
				{Name: name + ".mirror", Command: command(false, "package", "config", "set-mirror", "--original", sdkURL, "--mirror", mirror)},
				{
					Name: name + ".resolve", After: []string{name + ".mirror"},
					Command: command(false, append([]string{"package", "resolve", "--disable-dependency-cache"}, isolation...)...),
				},
				{
					Name: name + ".build", After: []string{name + ".resolve"}, Exclusive: true,
					Command: command(true, append([]string{"build", "--disable-automatic-resolution", "--disable-dependency-cache"}, isolation...)...),
				},
			}
			clients := []string{"GPUConsumer", "FoundationConsumer", "LayoutHostConsumer", "LayoutTreeConsumer", "LayoutCombinedConsumer", "RetainedLayoutConsumer"}
			if owner == role.Linux {
				clients = append(clients, "DesktopConsumer")
			}
			after := name + ".build"
			for _, client := range clients {
				action := name + ".run." + client
				actions = append(actions, task.Action{
					Name: action, After: []string{after},
					Command: command(true, append(append([]string{"run", "--skip-build"}, isolation...), client)...),
				})
				after = action
			}
			if err := env.Execute(ctx, actions); err != nil {
				return nil, err
			}
			if owner == role.Linux {
				// The SDK's Skia is compiled for the processor Linux products
				// need and carries its mark, so the application a developer
				// links from it is refused by name on a lesser processor.
				if err := linuxroot.RequireProcessor(filepath.Join(work, ".build", "debug", application)); err != nil {
					return nil, err
				}
			}
			digest, err := env.Digest(slice, "package")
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
