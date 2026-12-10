package main

import (
	"fmt"
	"os"
	"path/filepath"
	"syscall"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/role"
)

// lspCommand runs this host role's SourceKit-LSP for an agent or editor
// that speaks the Language Server Protocol, such as Claude Code. SourceKit-LSP
// reaches the frameworks through collider bsp, which .bsp/collider.json
// names.
func lspCommand() *cobra.Command {
	return &cobra.Command{
		Use:   "lsp",
		Short: "Run this host's SourceKit-LSP over standard input and output",
		Long: "Replace this process with the SourceKit-LSP of the toolchain this host builds with: " +
			"Xcode's on macOS, and on Linux the toolchain of the swift on PATH. It serves the checkout " +
			"through collider bsp. On macOS, workspace trust is the client's to grant, as Claude Code " +
			"does before it starts a project's language servers, so Xcode's SourceKit-LSP does not ask " +
			"again; swift.org's has no workspace trust.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			workspace := os.Getenv("NUCLEUS_WORKSPACE_ROOT")
			host, err := role.Host()
			if err != nil {
				return err
			}
			argv := []string{"sourcekit-lsp"}
			path := "/usr/bin/xcrun"
			if host == role.MacOS {
				argv = []string{"xcrun", "sourcekit-lsp", "--bypass-workspace-trust"}
			} else {
				toolchain, err := role.FindLinuxToolchain(cmd.Context())
				if err != nil {
					return fmt.Errorf("find the Swift toolchain: %w", err)
				}
				path = filepath.Join(toolchain.Bin, "sourcekit-lsp")
			}
			if err := os.Chdir(workspace); err != nil {
				return err
			}
			return syscall.Exec(path, argv, os.Environ())
		},
	}
}
