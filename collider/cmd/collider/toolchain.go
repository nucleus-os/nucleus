package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"syscall"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/role"
)

// toolchainCommand runs a program of the Swift toolchain this host's role
// builds with. A Linux host installs none: what starts one of its programs
// outside a build, as the hygiene check starts swift-format, starts it here.
func toolchainCommand() *cobra.Command {
	command := &cobra.Command{
		Use:   "toolchain PROGRAM [ARGUMENT]...",
		Short: "Run a program of the Swift toolchain this host builds with",
		Long: "Replace this process with a program of the Swift toolchain this host's role builds with, " +
			"in the caller's directory and environment: Xcode's on macOS, through xcrun, and on Linux " +
			"a program of the pinned Swift toolchain tree, which the command assembles first when the " +
			"account holds none and puts first on the program's PATH. Everything after the program's " +
			"name is the program's own. A Linux host installs no Swift toolchain: " +
			"`collider toolchain swift-format lint` is how the hygiene check formats.",
		Args: cobra.MinimumNArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			workspace := os.Getenv("NUCLEUS_WORKSPACE_ROOT")
			host, err := role.Host()
			if err != nil {
				return err
			}
			if filepath.Base(args[0]) != args[0] {
				return fmt.Errorf("%q names no program of the toolchain", args[0])
			}
			if host == role.MacOS {
				return syscall.Exec("/usr/bin/xcrun", append([]string{"xcrun"}, args...), os.Environ())
			}
			// Standard output is the program's.
			toolchain, err := swiftTree(cmd.Context(), workspace, cmd.ErrOrStderr())
			if err != nil {
				return fmt.Errorf("provision the Swift toolchain: %w", err)
			}
			bin := filepath.Join(toolchain.Path, "usr", "bin")
			program := filepath.Join(bin, args[0])
			if _, err := os.Stat(program); err != nil {
				toolchain.Release()
				return fmt.Errorf("the Swift toolchain has no %s", args[0])
			}
			// The program holds the tree it runs from.
			if err := toolchain.Bequeath(); err != nil {
				return err
			}
			variables := []string{"PATH=" + bin + string(os.PathListSeparator) + os.Getenv("PATH")}
			for _, variable := range os.Environ() {
				if !strings.HasPrefix(variable, "PATH=") {
					variables = append(variables, variable)
				}
			}
			return syscall.Exec(program, args, variables)
		},
	}
	// The program's flags are its own.
	command.Flags().SetInterspersed(false)
	return command
}
