package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"syscall"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/macroot"
	"github.com/nucleus-os/nucleus/collider/internal/role"
)

// roleXcode finds the Xcode the checkout's macOS role declares where this
// host holds it.
func roleXcode(workspace string) (macroot.Xcode, error) {
	baseline, err := role.Load(workspace)
	if err != nil {
		return macroot.Xcode{}, err
	}
	return macroot.Role(baseline.MacOS.Xcode)
}

// hostXcode is the caller's environment for a program of xcode the host
// starts: what the program starts through a launcher of /usr/bin is that
// Xcode's too, whichever one the host selects.
func hostXcode(xcode macroot.Xcode) []string {
	variables := []string{"DEVELOPER_DIR=" + xcode.Developer}
	for _, variable := range os.Environ() {
		if !strings.HasPrefix(variable, "DEVELOPER_DIR=") {
			variables = append(variables, variable)
		}
	}
	return variables
}

// toolchainCommand runs a program of the Swift toolchain this host's role
// builds with. A Linux host installs none: what starts one of its programs
// outside a build, as the hygiene check starts swift-format, starts it here.
func toolchainCommand() *cobra.Command {
	command := &cobra.Command{
		Use:   "toolchain PROGRAM [ARGUMENT]...",
		Short: "Run a program of the Swift toolchain this host builds with",
		Long: "Replace this process with a program of the Swift toolchain this host's role builds with, " +
			"in the caller's directory and environment: on macOS a program of the declared Xcode, " +
			"whichever Xcode the host selects, and on Linux " +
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
				xcode, err := roleXcode(workspace)
				if err != nil {
					return err
				}
				program, err := xcode.Tool(args[0])
				if err != nil {
					return err
				}
				return syscall.Exec(program, args, hostXcode(xcode))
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
