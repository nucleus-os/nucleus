package fixture

import (
	"context"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/sdkfixture"
	"github.com/nucleus-os/nucleus/collider/internal/sdkrepo"
	"github.com/nucleus-os/nucleus/collider/internal/supervise"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/winroot"
)

// WindowsConsumer resolves the finished Windows package, which the task pkg
// assembles, as an application resolves a public version, with the very
// download a version carries. The installed Windows toolchain builds the
// consumer against it, debug and release, and each build runs.
func WindowsConsumer(name, pkg string) task.Task {
	// The client has no C++ of its own, so it does not enable C++
	// interoperability. Swift Build compiles against the newest
	// toolset installed, whose C++ library can refuse the Clang
	// that Swift carries, and only interoperability reads it.
	const (
		manifest = "Package.swift"
		source   = "Sources/WindowsConsumer/WindowsConsumer.swift"
		app      = "Sources/WindowsAppConsumer/WindowsAppConsumer.swift"
	)
	return task.Task{
		Name: name, Role: role.Windows, Configuration: "sdk", Needs: []string{pkg},
		Recipe: recipe, Tools: winroot.Tools, Outputs: []string{"record"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			digest, err := env.Digest(pkg, "release")
			if err != nil {
				return identity.Inputs{}, err
			}
			sources, err := identity.GitSources(ctx, env.Workspace, []string{consumer + "/" + manifest, consumer + "/" + source, consumer + "/" + app})
			return identity.Inputs{Sources: sources, Consumed: map[string]string{"release": digest}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			finished, err := env.Fetch(ctx, pkg, "release")
			if err != nil {
				return nil, err
			}
			state := filepath.Join(directory, "swiftpm-state")
			// SwiftPM locks a cached download with a file in the temporary
			// directory named by the download's whole path, address and all.
			// Windows refuses it past 260 characters. A checkout's path
			// would count twice, so the cache and the profile that holds
			// the temporary directory lie in a short one of the account.
			// The staged SDK's downloads move into the cache, so it lies
			// on the same volume.
			base, err := os.UserCacheDir()
			if err != nil {
				return nil, err
			}
			private, err := os.MkdirTemp(base, "nw")
			if err != nil {
				return nil, err
			}
			defer os.RemoveAll(private)
			cache := filepath.Join(private, "c")
			staged, err := sdkrepo.Stage(ctx, finished, filepath.Join(private, "sdk"), cache)
			if err != nil {
				return nil, err
			}
			client := filepath.Join(directory, "client")
			for _, file := range []string{manifest, source, app} {
				destination := filepath.Join(client, filepath.FromSlash(file))
				if err := os.MkdirAll(filepath.Dir(destination), 0755); err != nil {
					return nil, err
				}
				if err := sdk.CopyFile(filepath.Join(env.Workspace, consumer, filepath.FromSlash(file)), destination); err != nil {
					return nil, err
				}
			}
			if err := sdkfixture.Select(client, staged.Version); err != nil {
				return nil, err
			}
			git, err := exec.LookPath("git")
			if err != nil {
				return nil, fmt.Errorf("SwiftPM clones the SDK with Git: %w", err)
			}
			installation, err := winroot.Locate(env.Baseline)
			if err != nil {
				return nil, err
			}
			_, variables, err := installation.Action(private)
			if err != nil {
				return nil, err
			}
			// Like the macOS consumer, exercise SwiftPM's own build service
			// as a stock developer tool. Its compiler subprocesses have
			// faulted with invalid handles inside the Windows AppContainer.
			// The package and all SwiftPM state remain this check's own.
			isolation := []string{
				"--cache-path", cache,
				"--config-path", filepath.Join(state, "configuration"),
				"--security-path", filepath.Join(state, "security"),
			}
			for i, variable := range variables {
				if name, value, _ := strings.Cut(variable, "="); strings.EqualFold(name, "PATH") {
					variables[i] = name + "=" + value + string(os.PathListSeparator) + filepath.Dir(git)
				}
			}
			command := process.Command{
				Path: installation.Tool("swift"), Dir: client,
				Env: append(variables, "SWIFT_BACKTRACE=enable=yes,interactive=no,color=no,threads=crashed"),
			}
			arguments := func(head []string, tail ...string) []string {
				return slices.Concat(head, isolation, tail)
			}
			// Keep SwiftPM's dependency resolution, compilation and
			// application execution independently observable. Give the
			// installed toolchain time to load SDK interfaces while
			// bounding hangs inside any one stage.
			actions := []task.Action{
				consumerAction(name+".mirror", task.Compile, command, 2*time.Minute,
					arguments([]string{"package"}, "config", "set-mirror", "--original", sdkfixture.URL, "--mirror", staged.Mirror)...),
				consumerAction(name+".resolve", task.Compile, command, 2*time.Minute, arguments([]string{"package", "resolve"}, "--verbose")...),
			}
			for _, configuration := range []string{"debug", "release"} {
				actions = append(actions,
					consumerAction(name+".build-"+configuration, task.Compile, command, 10*time.Minute,
						arguments([]string{"build"}, "--verbose", "--configuration", configuration)...),
					consumerAction(name+".run-"+configuration, task.Test, command, time.Minute,
						arguments([]string{"run"}, "--skip-build", "--configuration", configuration, "WindowsConsumer", "--layout-check")...),
				)
			}
			// Resolve the same bytes through the CLI's candidate layout too.
			// Keep the disposable tree beside the user's store at its real
			// depth, outside either the CLI cache or its eviction scope.
			_, entry := sdkrepo.WindowsWorkspace(base, client, pkg)
			root := filepath.Join(private, entry)
			override := command
			override.Dir = filepath.Join(root, "app")
			if err := os.CopyFS(override.Dir, os.DirFS(client)); err != nil {
				return nil, err
			}
			local, err := sdkrepo.Mount(finished, filepath.Join(root, "distribution"))
			if err != nil {
				return nil, err
			}
			original, err := os.ReadFile(filepath.Join(override.Dir, manifest))
			if err != nil {
				return nil, err
			}
			if err := os.WriteFile(filepath.Join(override.Dir, "Package@swift-6.4.swift"), sdkrepo.Override(original, local), 0644); err != nil {
				return nil, err
			}
			args := append([]string{"package"}, sdkrepo.SwiftPMPaths(root)...)
			actions = append(actions, consumerAction(name+".candidate", task.Compile, override, 2*time.Minute, append(args, "resolve")...))
			for i := 1; i < len(actions); i++ {
				actions[i].After = []string{actions[i-1].Name}
			}
			if err := env.Execute(ctx, actions); err != nil {
				return nil, err
			}
			record := filepath.Join(directory, "record")
			return map[string]string{"record": record}, os.WriteFile(record, []byte("passed\n"), 0644)
		},
	}
}

// A timeout is scoped to this command. The session remains available to
// report other actions and publish the products that already succeeded.
func consumerAction(name, class string, command process.Command, limit time.Duration, args ...string) task.Action {
	command.Args = args
	return task.Action{
		Name: name, Class: class,
		Func: func(ctx context.Context, log io.Writer) error {
			ctx, cancel := context.WithTimeout(ctx, limit)
			defer cancel()
			fmt.Fprintf(log, "$ swift %v\n", args)
			runner := supervise.Runner{Silence: 4 * time.Minute}
			_, err := runner.Run(ctx, command, log)
			if ctx.Err() == context.DeadlineExceeded {
				return fmt.Errorf("%s exceeded %s: %w", name, limit, ctx.Err())
			}
			return err
		},
	}
}
