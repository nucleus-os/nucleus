package main

import (
	"context"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"

	"github.com/spf13/cobra"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/catalog"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cijobs"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
)

// joinedCommand finds the join of what a push tested.
func joinedCommand() *cobra.Command {
	var trustedRoot string
	var githubOutput bool
	command := &cobra.Command{
		Use:   "joined VERDICT INDEX",
		Short: "Find whether the product store holds the join of what a push tested",
		Long: "Read what collider ci verdict --record printed of the checked-out commit and " +
			"look in the product store for the release of the packages it tested, with " +
			"the check that SwiftPM resolves it. An earlier push kept both when nothing " +
			"they are made from has changed since. INDEX then receives the index the " +
			"Bitmeadow CLI finds this run's packages by, and nothing is left to join. " +
			"Otherwise write no file: collider ci assemble --rehearse joins them. A " +
			"push that lacks a platform is always joined, since what it leaves out is " +
			"told with the newest version that carries it. Nothing is built.",
		Args: cobra.ExactArgs(2),
		RunE: func(cmd *cobra.Command, args []string) error {
			ctx := cmd.Context()
			revisions, err := firstParents(ctx, os.Getenv("BITMEADOW_WORKSPACE_ROOT"), 1)
			if err != nil {
				return err
			}
			decided, selected, err := rehearsed(args[0], revisions[0])
			if err != nil {
				return err
			}
			release, stored, err := storedJoin(ctx, cmd.ErrOrStderr(), trustedRoot, selected)
			if err != nil {
				return err
			}
			if stored {
				if err := discovery(args[1], release.digest, release.record, decided); err != nil {
					return err
				}
			}
			if err := printJSON(cmd, struct {
				Stored  bool   `json:"stored"`
				Release string `json:"release,omitempty"`
			}{stored, release.digest}); err != nil || !githubOutput {
				return err
			}
			return stepOutputs(map[string]string{"stored": strconv.FormatBool(stored)})
		},
	}
	flags := command.Flags()
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.BoolVar(&githubOutput, "github-output", false, "Also write this step's output: whether the store holds the join")
	return command
}

// storedJoin finds the resolved release of the selected packages in the
// store.
func storedJoin(ctx context.Context, log io.Writer, trustedRoot string, selected cijobs.Rehearsal) (resolved, bool, error) {
	if len(selected.Lacking) > 0 || selected.Unpublished {
		return resolved{}, false, nil
	}
	records, err := openRecords(ctx, trustedRoot)
	if err != nil {
		return resolved{}, false, err
	}
	wanted := assembly{carried: catalog.Platforms, packages: selected.Packages}
	options, tasks, err := records.joining(log, wanted)
	if err != nil {
		return resolved{}, false, err
	}
	options.DryRun = true
	session, err := plan.Run(ctx, options, tasks, []string{catalog.SDKResolution})
	if session == nil {
		return resolved{}, false, err
	}
	defer session.Close()
	if err != nil {
		return resolved{}, false, err
	}
	if err := wanted.holds(session); err != nil {
		return resolved{}, false, err
	}
	check, checked := session.Stored(catalog.SDKResolution)
	release, kept := session.Stored(catalog.SDKRelease)
	if !checked || !kept {
		return resolved{}, false, nil
	}
	scratch, err := os.MkdirTemp("", "sdk-joined-")
	if err != nil {
		return resolved{}, false, err
	}
	defer os.RemoveAll(scratch)
	path := filepath.Join(scratch, "record.json")
	if err := product.MaterializeCached(ctx, records.repository, check.Outputs["record"], path); err != nil {
		return resolved{}, false, fmt.Errorf("read the record of the stored join: %w", err)
	}
	record, err := readRecord(path)
	return resolved{release.Outputs["release"].Digest.String(), record}, err == nil, err
}
