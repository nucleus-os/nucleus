package main

import (
	"cmp"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/product"
	"github.com/nucleus-os/nucleus/collider/internal/testlane"
	"github.com/nucleus-os/nucleus/collider/internal/winproton"
)

func protonCommand() *cobra.Command {
	var options plan.Options
	var repositoryName, trustedRoot, renderNode string
	var dpi int
	command := &cobra.Command{
		Use:   "proton EXECUTABLE [-- ARGUMENTS...]",
		Short: "Build a Windows executable on this Linux host and run it under Proton on this display",
		Long: "Build the named Windows executable as build does, from the Windows trees the " +
			"checkout holds, then run it under the checkout's Proton tree on the X display " +
			"this command runs in, with the arguments that follow it. It renders on one " +
			"GPU, which must be NVIDIA's, and runs in a sandbox with a fresh prefix and no " +
			"network. The command exits as the program exits.",
		Args: cobra.MinimumNArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			if runtime.GOOS != "linux" {
				return errors.New("collider proton runs Windows programs on a Linux host")
			}
			display := os.Getenv("DISPLAY")
			if display == "" {
				return errors.New("collider proton draws to an X display, and DISPLAY names none")
			}
			executable, arguments := args[0], args[1:]
			graph := catalog.Graph()
			roots := graph.Roots(framework.Windows)
			if !slices.Contains(roots, executable) || graph.Module(executable).Kind != framework.Executable {
				return fmt.Errorf("%s is no Windows executable the checkout declares", executable)
			}
			node, err := testlane.RenderNode(cmp.Or(renderNode, os.Getenv("NUCLEUS_TEST_DRM_RENDER_NODE")))
			if err != nil {
				return err
			}
			gpu, err := winproton.GPU(node)
			if err != nil {
				return err
			}
			options.Workspace = os.Getenv("NUCLEUS_WORKSPACE_ROOT")
			options.Log = cmd.ErrOrStderr()
			if options.Repository, err = productRepository(repositoryName); err != nil {
				return err
			}
			if options.Verifier, err = product.NewVerifier(trustedRoot); err != nil {
				return err
			}
			selected := []string{catalog.Windows(graph).ProductTask(executable)}
			session, err := plan.Run(cmd.Context(), options, catalog.Local(framework.Release, selected), selected)
			if session == nil {
				return err
			}
			defer session.Close()
			if err != nil {
				return err
			}
			tree, err := session.Env().Tree(cmd.Context(), selected[0])
			if err != nil {
				return err
			}
			lease, err := winproton.Use(cmd.Context(), winproton.Store(options.Workspace), winproton.Tree, "")
			if err != nil {
				return err
			}
			defer lease.Release()
			var settings []winproton.Setting
			if dpi != 0 {
				settings = append(settings, winproton.DPI(dpi))
			}
			sandbox := winproton.Sandbox(lease.Path, filepath.Join(tree, "bin"))
			sandbox = append(append(sandbox, gpu...), winproton.HostDisplay(display, os.Getenv("XAUTHORITY"))...)
			bindings, overrides := winproton.Direct3D12(lease.Path)
			sandbox = append(append(append(sandbox, bindings...), winproton.Run(executable+".exe", false, settings)...), arguments...)
			run := exec.CommandContext(cmd.Context(), "bwrap", sandbox...)
			// Wine's own reports stay quiet unless WINEDEBUG asks for them.
			winedebug, set := os.LookupEnv("WINEDEBUG")
			if !set {
				winedebug = "-all"
			}
			run.Env = append(winproton.Environment(winedebug), overrides...)
			run.Stdin, run.Stdout, run.Stderr = os.Stdin, cmd.OutOrStdout(), cmd.ErrOrStderr()
			fmt.Fprintf(cmd.ErrOrStderr(), "running %s under Proton on %s, rendering on %s\n", executable, display, node)
			err = run.Run()
			var exit *exec.ExitError
			if errors.As(err, &exit) {
				return fmt.Errorf("%s exited with status %d", executable, exit.ExitCode())
			}
			return err
		},
	}
	flags := command.Flags()
	flags.StringVar(&renderNode, "render-node", "", "DRM render node of the GPU to render on (default: NUCLEUS_TEST_DRM_RENDER_NODE, else the GPU driving the console)")
	flags.IntVar(&dpi, "dpi", 0, "Display DPI the program sees: 96 is a scale of 1, 144 of 1.5 (default: Wine's 96)")
	flags.StringVar(&repositoryName, "repository", "ghcr.io/nucleus-os/products", "Product repository")
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	return command
}
