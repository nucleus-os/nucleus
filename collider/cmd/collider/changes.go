package main

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/release"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
)

// A comparison is what a release changes of the public version it follows.
// The publisher numbers the version by its breaks, writes the version's
// notes from all of it, and refuses one made against another version than
// the newest.
type comparison struct {
	Follows string   `json:"follows"`
	Breaks  []string `json:"breaks"`
	Commits []commit `json:"commits"`
}

// A commit is one change to what the SDK publishes.
type commit struct {
	Revision string `json:"revision"`
	Title    string `json:"title"`
}

// madeFrom reads the revision a version's commit says it was made from.
var madeFrom = regexp.MustCompile(`(?m)^Generated from nucleus-os/nucleus@([0-9a-f]{40})\.$`)

// changesCommand compares a release with the newest public version.
func changesCommand() *cobra.Command {
	return &cobra.Command{
		Use:   "changes ARCHIVE",
		Short: "List what a release changes of the newest public SDK version",
		Long: "Compare an sdk.release archive the checked-out revision exported with the " +
			"newest version the public SDK repository publishes, and print that version, " +
			"what the release breaks of it and the commits between them that changed " +
			"what the SDK publishes. A break is a removed or changed declaration, a " +
			"removed module or a platform no longer supported, and a break of one " +
			"platform alone names it. Each package carries the API and ABI measured of " +
			"its own build for every platform, and one toolchain compares them all. An " +
			"addition breaks nothing. The publisher advances the minor version for a " +
			"release that breaks anything and the patch version for one that does not, " +
			"and writes the version's notes from the result. The checkout must hold the " +
			"history back to the revision the newest version was made from. This runs " +
			"the pinned toolchain of the Linux role, assembling it first when the " +
			"account holds none.",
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
			result := comparison{Breaks: []string{}, Commits: []commit{}}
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
			workspace := os.Getenv("NUCLEUS_WORKSPACE_ROOT")
			message, err := exec.CommandContext(ctx, "git", "-C", previous, "log", "-1", "--format=%B").Output()
			if err != nil {
				return fmt.Errorf("read the message of %s: %w", result.Follows, err)
			}
			source := madeFrom.FindSubmatch(message)
			if source == nil {
				return fmt.Errorf("%s does not name the revision it was made from", result.Follows)
			}
			commits, err := commitsSince(ctx, workspace, string(source[1]))
			if err != nil {
				return err
			}
			result.Commits = append(result.Commits, commits...)
			toolchain, err := swiftTree(ctx, workspace, cmd.ErrOrStderr())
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

// commitsSince lists the commits after revision, newest first, that changed
// what the SDK publishes.
func commitsSince(ctx context.Context, workspace, revision string) ([]commit, error) {
	paths, err := sdk.Paths(catalog.Graph(), sdk.MacOS, sdk.Linux)
	if err != nil {
		return nil, err
	}
	log := exec.CommandContext(ctx, "git", append([]string{"-C", workspace, "log", "--no-merges", "--format=%H %s", revision + "..HEAD", "--"}, paths...)...)
	output, err := log.Output()
	if err != nil {
		return nil, fmt.Errorf("read the history since %s: %w", revision, err)
	}
	var commits []commit
	for line := range strings.Lines(string(output)) {
		hash, title, _ := strings.Cut(strings.TrimSpace(line), " ")
		commits = append(commits, commit{Revision: hash, Title: title})
	}
	return commits, nil
}
