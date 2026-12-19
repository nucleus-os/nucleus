package main

import (
	"context"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"syscall"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/cache"
	"github.com/nucleus-os/nucleus/collider/internal/environment"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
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
			"the declared Xcode's on macOS, and on Linux the pinned Swift toolchain tree, which the command " +
			"assembles first when the account holds none. It serves the checkout " +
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
			argv, variables := []string{"sourcekit-lsp"}, os.Environ()
			var path string
			if host == role.MacOS {
				xcode, err := roleXcode(workspace)
				if err != nil {
					return err
				}
				if path, err = xcode.Tool("sourcekit-lsp"); err != nil {
					return err
				}
				argv, variables = append(argv, "--bypass-workspace-trust"), hostXcode(xcode)
			} else {
				// Standard output is the protocol's.
				toolchain, err := swiftTree(cmd.Context(), workspace, cmd.ErrOrStderr())
				if err != nil {
					return fmt.Errorf("provision the Swift toolchain: %w", err)
				}
				// The language server holds the tree it runs from.
				if err := toolchain.Bequeath(); err != nil {
					return err
				}
				path = filepath.Join(toolchain.Path, "usr", "bin", "sourcekit-lsp")
			}
			if err := os.Chdir(workspace); err != nil {
				return err
			}
			return syscall.Exec(path, argv, variables)
		},
	}
}

// swiftTree leases the account's copy of the Swift toolchain tree for a
// command that starts the toolchain's programs on the host itself,
// assembling it from the checkout's pins first when the account holds none.
func swiftTree(ctx context.Context, workspace string, log io.Writer) (cache.Lease, error) {
	checkout, err := environment.Open(workspace)
	if err != nil {
		return cache.Lease{}, err
	}
	return checkout.Provision(ctx, linuxroot.Swift, func() func(error) {
		fmt.Fprintf(log, "%-30s assembling from its pins\n", linuxroot.Swift)
		return func(error) {}
	})
}
