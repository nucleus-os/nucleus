package main

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/release"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
)

// A comparison is what a release breaks of the public version it follows.
// The publisher numbers the version by it, and refuses one made against
// another version than the newest.
type comparison struct {
	Follows string   `json:"follows"`
	Breaks  []string `json:"breaks"`
}

// breaksCommand compares a release with the newest public version.
func breaksCommand() *cobra.Command {
	return &cobra.Command{
		Use:   "breaks ARCHIVE",
		Short: "List what a release breaks of the newest public SDK version",
		Long: "Compare the interfaces an exported sdk.release archive carries with those " +
			"of the newest version the public SDK repository publishes, and print that " +
			"version and what the release breaks of it: each removed or changed " +
			"declaration, each removed module and each platform no longer supported. " +
			"A break of one platform alone names it. Each package carries the API and " +
			"ABI measured of its own build for every platform, and one toolchain " +
			"compares them all. An addition breaks nothing. The publisher advances " +
			"the minor version for a release that breaks anything and the patch " +
			"version for one that does not. This runs the pinned toolchain of the " +
			"Linux role, assembling it first when the account holds none.",
		Args: cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			ctx := cmd.Context()
			if host, err := role.Host(); err != nil {
				return err
			} else if host != role.Linux {
				return fmt.Errorf("the comparison runs the %s role's toolchain", role.Linux)
			}
			versions, err := publicVersions(ctx)
			if err != nil {
				return err
			}
			result := comparison{Breaks: []string{}}
			if len(versions) == 0 {
				return printJSON(cmd, result)
			}
			result.Follows = versions[len(versions)-1].Version
			scratch, err := os.MkdirTemp("", "sdk-release-")
			if err != nil {
				return err
			}
			defer os.RemoveAll(scratch)
			candidate, previous := filepath.Join(scratch, "release"), filepath.Join(scratch, "previous")
			if err := archive.Extract(args[0], candidate); err != nil {
				return err
			}
			clone := exec.CommandContext(ctx, "git", "clone", "--quiet", "--depth=1", "--branch", result.Follows,
				"-c", "advice.detachedHead=false", "https://github.com/"+sdk.Repository+".git", previous)
			clone.Stderr = cmd.ErrOrStderr()
			if err := clone.Run(); err != nil {
				return fmt.Errorf("fetch %s: %w", result.Follows, err)
			}
			toolchain, err := swiftTree(ctx, os.Getenv("NUCLEUS_WORKSPACE_ROOT"), cmd.ErrOrStderr())
			if err != nil {
				return err
			}
			defer toolchain.Release()
			digester := filepath.Join(toolchain.Path, "usr", "bin", "swift-api-digester")
			breaks, err := release.Breaks(ctx, digester, previous, filepath.Join(candidate, release.PackageDirectory))
			if err != nil {
				return err
			}
			result.Breaks = append(result.Breaks, breaks...)
			return printJSON(cmd, result)
		},
	}
}
