package main

import (
	"fmt"
	"os"
	"os/exec"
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
		Long: "Replace this process with the SourceKit-LSP of this host's declared toolchain: " +
			"Xcode's on macOS, the one beside the pinned swift on Linux. It serves the checkout " +
			"through collider bsp. Workspace trust is the client's to grant, as Claude Code does " +
			"before it starts a project's language servers, so SourceKit-LSP does not ask again.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			workspace := os.Getenv("NUCLEUS_WORKSPACE_ROOT")
			host, err := role.Host()
			if err != nil {
				return err
			}
			argv := []string{"sourcekit-lsp", "--bypass-workspace-trust"}
			path := "/usr/bin/xcrun"
			if host == role.MacOS {
				argv = append([]string{"xcrun"}, argv...)
			} else {
				swift, err := exec.LookPath("swift")
				if err != nil {
					return fmt.Errorf("find the Swift toolchain: %w; run collider setup --install", err)
				}
				path = filepath.Join(filepath.Dir(swift), "sourcekit-lsp")
			}
			if err := os.Chdir(workspace); err != nil {
				return err
			}
			return syscall.Exec(path, argv, os.Environ())
		},
	}
}
