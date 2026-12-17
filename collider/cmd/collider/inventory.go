package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"slices"
	"strconv"
	"strings"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/cijobs"
	"github.com/nucleus-os/nucleus/collider/internal/cirun"
	"github.com/nucleus-os/nucleus/collider/internal/product"
)

// attemptInventory is what the store records of one run attempt.
type attemptInventory struct {
	Run     int64 `json:"run"`
	Attempt int   `json:"attempt"`
	// State is how the attempt stands: complete, partial, running,
	// interrupted, swept or unrecorded.
	State  string            `json:"state"`
	Opened *cijobs.Inventory `json:"opened,omitempty"`
	Closed *cijobs.Inventory `json:"closed,omitempty"`
	Swept  *cijobs.Inventory `json:"swept,omitempty"`
	// Records are the digests of the manifests that hold each stage.
	Records map[string]string `json:"records"`
	// Added is what the attempt's close names that its plan did not: what
	// the attempt published. Since is what its newest stage names that the
	// newest stage of the attempt given with --since did not.
	Added *cijobs.Measure `json:"added,omitempty"`
	Since *cijobs.Measure `json:"since,omitempty"`
}

// inventoryCommand reads the inventories the store records for a run attempt.
func inventoryCommand() *cobra.Command {
	var trustedRoot, since string
	command := &cobra.Command{
		Use:   "inventory RUN ATTEMPT",
		Short: "Read the product store inventories of a run attempt",
		Long: "Read the inventories protected main recorded for one attempt of a run: " +
			"the opened one its plan wrote before any job published, the closed one " +
			"written once its checks had ended, and a sweep's. Each lists every hosted " +
			"task with its key, the manifest and layers the store held for it and what " +
			"it reads, and counts what it keeps once by digest. Print them with how the " +
			"attempt stands: complete, partial, running or interrupted when its plan " +
			"was recorded and its close was not, swept, or unrecorded. With " +
			"--since RUN/ATTEMPT, also " +
			"measure what this attempt names that the other did not. The inventory " +
			"names what to keep and grants no authority to reuse or release it.",
		Args: cobra.ExactArgs(2),
		RunE: func(cmd *cobra.Command, args []string) error {
			run, attempt, err := runAttempt(args[0], args[1])
			if err != nil {
				return err
			}
			repository, err := productRepository(productStore)
			if err != nil {
				return err
			}
			verifier, err := product.NewVerifier(trustedRoot)
			if err != nil {
				return err
			}
			read := func(ctx context.Context, run int64, attempt int) (attemptInventory, error) {
				found := attemptInventory{Run: run, Attempt: attempt, Records: map[string]string{}}
				for _, stage := range []string{product.Opened, product.Closed, product.Swept} {
					listing, _, descriptor, ok, err := verifier.Inventory(ctx, repository, product.Stage{Run: run, Attempt: attempt, Stage: stage})
					if err != nil {
						return attemptInventory{}, fmt.Errorf("read the %s inventory of %d/%d: %w", stage, run, attempt, err)
					}
					if !ok {
						continue
					}
					var inventory cijobs.Inventory
					if err := json.Unmarshal(listing, &inventory); err != nil {
						return attemptInventory{}, fmt.Errorf("read the %s inventory of %d/%d: %w", stage, run, attempt, err)
					}
					found.Records[stage] = descriptor.Digest.String()
					switch stage {
					case product.Opened:
						found.Opened = &inventory
					case product.Closed:
						found.Closed = &inventory
					default:
						found.Swept = &inventory
					}
				}
				// Only an attempt that opened and never closed needs asking
				// whether its jobs have ended.
				running := false
				if found.Opened != nil && found.Closed == nil {
					jobs, err := cirun.Conclusions(ctx, cirun.ReadClient(os.Getenv("COLLIDER_COVERAGE_TOKEN")), run, attempt)
					if err != nil {
						return attemptInventory{}, fmt.Errorf("read the jobs of %d/%d: %w", run, attempt, err)
					}
					running = slices.ContainsFunc(jobs, func(job cirun.Conclusion) bool { return !ended(job.Result) })
				}
				found.State = cijobs.Standing(found.Opened, found.Closed, found.Swept, running)
				if found.Opened != nil && found.Closed != nil {
					added := found.Closed.Growth(*found.Opened)
					found.Added = &added
				}
				return found, nil
			}
			found, err := read(cmd.Context(), run, attempt)
			if err != nil {
				return err
			}
			if since != "" {
				earlierRun, earlierAttempt, ok := strings.Cut(since, "/")
				if !ok {
					return fmt.Errorf("--since takes RUN/ATTEMPT, not %q", since)
				}
				run, attempt, err := runAttempt(earlierRun, earlierAttempt)
				if err != nil {
					return err
				}
				earlier, err := read(cmd.Context(), run, attempt)
				if err != nil {
					return err
				}
				now, then := found.newest(), earlier.newest()
				if now == nil || then == nil {
					return fmt.Errorf("growth needs an inventory of both attempts: %d/%d is %s and %d/%d is %s",
						found.Run, found.Attempt, found.State, earlier.Run, earlier.Attempt, earlier.State)
				}
				growth := now.Growth(*then)
				found.Since = &growth
			}
			for _, inventory := range []*cijobs.Inventory{found.Opened, found.Closed, found.Swept} {
				if inventory != nil {
					inventory.Report(cmd.ErrOrStderr())
				}
			}
			fmt.Fprintf(cmd.ErrOrStderr(), "Run %d attempt %d is %s.\n", found.Run, found.Attempt, found.State)
			encoder := json.NewEncoder(cmd.OutOrStdout())
			encoder.SetIndent("", "  ")
			return encoder.Encode(found)
		},
	}
	flags := command.Flags()
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.StringVar(&since, "since", "", "Also measure what this attempt names that RUN/ATTEMPT did not")
	return command
}

// newest is the attempt's latest inventory: its sweep, its close or its plan.
func (found attemptInventory) newest() *cijobs.Inventory {
	for _, inventory := range []*cijobs.Inventory{found.Swept, found.Closed, found.Opened} {
		if inventory != nil {
			return inventory
		}
	}
	return nil
}

// runAttempt reads a run and an attempt as the numbers GitHub gives them.
func runAttempt(run, attempt string) (int64, int, error) {
	id, err := strconv.ParseInt(run, 10, 64)
	if err != nil || id <= 0 {
		return 0, 0, fmt.Errorf("invalid run %q", run)
	}
	number, err := strconv.Atoi(attempt)
	if err != nil || number <= 0 {
		return 0, 0, fmt.Errorf("invalid attempt %q", attempt)
	}
	return id, number, nil
}
