package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"time"

	"github.com/spf13/cobra"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/catalog"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/devruntime"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sessionprefix"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/systrace"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/tracy"
)

func runCommand() *cobra.Command {
	var options plan.Options
	var repositoryName, trustedRoot, valgrindLog string
	var selection devruntime.Selection
	launch := devruntime.Launch{Scale: 1}
	var seconds, profilePort int
	var valgrind, profile bool
	var trace traceOptions
	var profileName string
	command := &cobra.Command{
		Use:   "run [-- COMPOSITOR-ARGUMENTS...]",
		Short: "Build the development runtime and run a Bitmeadow session on this seat",
		Long: "Resolve the Linux development runtime for the selected build, as build " +
			"does, then start nucomp session from it on this machine's DRM device, " +
			"with the compositor as its child. Run it from a free virtual terminal, " +
			"not inside another Wayland or X11 session. --profile builds the runtime " +
			"with Tracy, records the session with Tracy's capture tool, and summarizes " +
			"the capture under .bitmeadow/profiles.",
		RunE: func(cmd *cobra.Command, args []string) (result error) {
			if runtime.GOOS != "linux" {
				return errors.New("collider run starts a DRM session, which only Linux hosts")
			}
			if os.Getenv("WAYLAND_DISPLAY") != "" || os.Getenv("DISPLAY") != "" {
				return errors.New("cannot start the DRM compositor inside an existing Wayland or X11 session; switch to a free virtual terminal")
			}
			if valgrind && selection.Sanitizer != "" {
				return errors.New("--valgrind and --sanitize cannot be combined")
			}
			if profile && valgrind {
				return errors.New("--profile and --valgrind cannot be combined")
			}
			if err := trace.validate(cmd); err != nil {
				return err
			}
			selection.Tracy = profile
			if seconds < 0 {
				return errors.New("--seconds must be positive")
			}
			xwayland, err := exec.LookPath("Xwayland")
			if err != nil {
				return errors.New("Xwayland is required on PATH")
			}
			launch.Xwayland, launch.Compositor = xwayland, args
			variables := devruntime.SanitizerOptions(selection.Sanitizer)
			if launch.Validation {
				home, _ := os.UserHomeDir()
				layer, err := devruntime.ValidationLayer(os.Getenv, home)
				if err != nil {
					return err
				}
				variables = append(variables, "VK_LAYER_PATH="+strings.Join(append([]string{layer}, filepath.SplitList(os.Getenv("VK_LAYER_PATH"))...), ":"))
			}

			options.Workspace = os.Getenv("BITMEADOW_WORKSPACE_ROOT")
			options.Log = cmd.ErrOrStderr()
			if options.Repository, err = productRepository(repositoryName); err != nil {
				return err
			}
			if options.Verifier, err = product.NewVerifier(trustedRoot); err != nil {
				return err
			}
			runtime, err := devruntime.Tasks(catalog.Graph(), selection, "skia.prebuilt.linux-x86_64")
			if err != nil {
				return err
			}
			tasks := catalog.Merge(catalog.Tasks(configuration(selection.Debug)), runtime)
			selected := []string{selection.Name(), selection.ShellName()}
			receivers := tracy.Task()
			if profile {
				selected = append(selected, receivers.Name)
			}
			session, err := plan.Run(cmd.Context(), options, tasks, selected)
			if session == nil {
				return err
			}
			defer session.Close()
			if err != nil {
				return err
			}
			tree, err := session.Fetch(cmd.Context(), selection.Name(), "runtime")
			if err != nil {
				return err
			}
			shell, err := session.Fetch(cmd.Context(), selection.ShellName(), "runtime")
			if err != nil {
				return err
			}
			prefix, err := materialize(options.Workspace, selection.Name(), func(prefix string) error {
				return sessionprefix.Install(prefix, tree, shell)
			})
			if err != nil {
				return err
			}
			if valgrind {
				if valgrindLog == "" {
					valgrindLog = filepath.Join(options.Workspace, ".bitmeadow", "profiles", time.Now().UTC().Format("20060102T150405Z"), "valgrind.log")
				}
				if err := os.MkdirAll(filepath.Dir(valgrindLog), 0755); err != nil {
					return err
				}
				launch.Valgrind = valgrindLog
				fmt.Fprintf(cmd.ErrOrStderr(), "valgrind log: %s\n", valgrindLog)
			}
			if trace.enabled {
				if err := systrace.Ready(options.Workspace, trace.sources); err != nil {
					return err
				}
				recording, err := systrace.Start(cmd.Context(), filepath.Join(options.Workspace, ".bitmeadow", "traces", time.Now().UTC().Format("20060102T150405Z"), "session.pftrace"), launch.RenderDevice, trace.sources, nil)
				if err != nil {
					return err
				}
				fmt.Fprintf(cmd.ErrOrStderr(), "system trace: %s\n", recording.Path)
				defer func() { result = errors.Join(result, recording.Stop()) }()
			}
			// The launcher inherits the shell. An untraced session must
			// not pick up marker or pass requests from an earlier capture.
			variables = append(variables, systrace.Variables(trace.selected())...)
			if !profile {
				path, arguments, err := launch.Command(prefix)
				if err != nil {
					return err
				}
				return runSession(cmd.Context(), path, arguments, variables, time.Duration(seconds)*time.Second)
			}
			tree, err = session.Fetch(cmd.Context(), receivers.Name, "tree")
			if err != nil {
				return err
			}
			tools, err := materialize(options.Workspace, receivers.Name, func(prefix string) error {
				return archive.Extract(tree, prefix)
			})
			if err != nil {
				return err
			}
			if profileName == "" {
				profileName = time.Now().UTC().Format("20060102T150405Z")
			}
			capture := profiling{
				directory: filepath.Join(options.Workspace, ".bitmeadow", "profiles", profileName),
				tools:     tools,
				port:      profilePort,
				seconds:   seconds,
				log:       cmd.ErrOrStderr(),
			}
			return capture.run(cmd.Context(), launch, prefix, variables, selection)
		},
	}
	flags := command.Flags()
	flags.BoolVar(&selection.Debug, "debug", false, "Build the runtime without optimization, to step through it in a debugger; nothing published serves it")
	flags.StringVar(&selection.Sanitizer, "sanitize", "", "Build the runtime with a SwiftPM sanitizer: address, undefined, or thread")
	flags.Float64Var(&launch.Scale, "scale", 1, "Output scale")
	flags.StringArrayVar(&launch.DisplayDevices, "display-device", nil, "DRM primary node to display on; repeat it to name several (default: every display device of the seat)")
	flags.StringVar(&launch.RenderDevice, "render-device", "", "DRM render node of the GPU that renders for display devices without a GPU of their own (default: the boot GPU among those driving a display)")
	flags.StringVar(&launch.Seat, "seat", "", "udev seat whose display and input devices the session takes (default: seat0)")
	flags.StringVar(&launch.Wallpaper, "wallpaper", "", "Wallpaper image")
	flags.BoolVar(&launch.Validation, "vk-validation", false, "Enable the Vulkan validation layer")
	flags.BoolVar(&launch.Diagnostics, "trace-diagnostics", false, "Trace the compositor's protocol and DRM demand")
	flags.IntVar(&seconds, "seconds", 0, "End the session after this many seconds, as a success")
	flags.BoolVar(&valgrind, "valgrind", false, "Run the compositor under Valgrind's memcheck")
	flags.StringVar(&valgrindLog, "valgrind-log", "", "Valgrind log path (default: under .bitmeadow/profiles)")
	flags.BoolVar(&profile, "profile", false, "Build with Tracy and record the session with Tracy's capture tool")
	trace.bind(command, "Record a Perfetto system trace of the session under .bitmeadow/traces")
	command.MarkFlagsMutuallyExclusive("profile", "trace")
	flags.StringVar(&profileName, "profile-name", "", "Profile directory name under .bitmeadow/profiles (default: the start time)")
	flags.IntVar(&profilePort, "profile-port", 8086, "First TCP port to try for the Tracy client")
	flags.StringVar(&repositoryName, "repository", "ghcr.io/bitmeadowhq/products", "Product repository")
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	return command
}

// materialize places the runtime tree at a stable per-variant prefix,
// replacing what a previous run left.
func materialize(workspace, name string, install func(string) error) (string, error) {
	root := filepath.Join(workspace, ".bitmeadow", "runtime")
	if err := os.MkdirAll(root, 0755); err != nil {
		return "", err
	}
	staging, err := os.MkdirTemp(root, "."+name+"-")
	if err != nil {
		return "", err
	}
	defer os.RemoveAll(staging)
	if err := install(filepath.Join(staging, "prefix")); err != nil {
		return "", err
	}
	prefix := filepath.Join(root, name)
	if err := os.RemoveAll(prefix); err != nil {
		return "", err
	}
	return prefix, os.Rename(filepath.Join(staging, "prefix"), prefix)
}

// runSession runs the launcher on this terminal. The terminal's interrupt
// reaches the session's own process group; Collider waits for it to end. A
// --seconds deadline ends it with SIGTERM and counts as success.
func runSession(ctx context.Context, path string, args, variables []string, limit time.Duration) error {
	signal.Ignore(os.Interrupt)
	defer signal.Reset(os.Interrupt)
	launcher := exec.Command(path, args...)
	launcher.Stdin, launcher.Stdout, launcher.Stderr = os.Stdin, os.Stdout, os.Stderr
	launcher.Env = append(os.Environ(), variables...)
	if err := launcher.Start(); err != nil {
		return err
	}
	done := make(chan error, 1)
	go func() { done <- launcher.Wait() }()
	var deadline <-chan time.Time
	if limit > 0 {
		deadline = time.After(limit)
	}
	select {
	case err := <-done:
		return err
	case <-ctx.Done():
		_ = launcher.Process.Signal(syscall.SIGTERM)
		<-done
		return ctx.Err()
	case <-deadline:
		_ = launcher.Process.Signal(syscall.SIGTERM)
		<-done
		return nil
	}
}
