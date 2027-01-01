package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"strconv"
	"sync/atomic"
	"time"

	"github.com/spf13/cobra"
	"oras.land/oras-go/v2/registry"
	"oras.land/oras-go/v2/registry/remote"
	"oras.land/oras-go/v2/registry/remote/auth"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cijobs"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cirun"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
)

// ciCommand groups the plumbing hosted CI runs: the run's job plan and
// product verification, inspection, and transfer.
func ciCommand() *cobra.Command {
	var trustedRoot string
	group := &cobra.Command{Use: "ci", Short: "Product and SDK plumbing for hosted CI"}
	check := &cobra.Command{
		Use:   "verify REPOSITORY REFERENCE",
		Short: "Verify a product's protected-main provenance",
		Args:  cobra.ExactArgs(2),
		RunE: func(cmd *cobra.Command, args []string) error {
			repository, err := productRepository(args[0])
			if err != nil {
				return err
			}
			verifier, err := product.NewVerifier(trustedRoot)
			if err != nil {
				return err
			}
			descriptor, err := verifier.Resolve(cmd.Context(), repository, args[1])
			if err != nil {
				return err
			}
			_, err = fmt.Fprintln(cmd.OutOrStdout(), descriptor.Digest)
			return err
		},
	}
	check.Flags().StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	group.AddCommand(check, jobsCommand(), verdictCommand(), qualifiedCommand(), undeliveredCommand(), assembleCommand(), joinedCommand(), previewCommand(), changesCommand(), publishedCommand(), versionsCommand(), inventoryCommand(), fetchProductCommand(), inspectProductCommand())
	return group
}

func fetchProductCommand() *cobra.Command {
	var trustedRoot string
	command := &cobra.Command{
		Use:   "fetch REPOSITORY KEY SLOT FILE",
		Short: "Verify and materialize a product output",
		Args:  cobra.ExactArgs(4),
		RunE: func(cmd *cobra.Command, args []string) error {
			repository, err := productRepository(args[0])
			if err != nil {
				return err
			}
			verifier, err := product.NewVerifier(trustedRoot)
			if err != nil {
				return err
			}
			metadata, err := verifier.Lookup(cmd.Context(), repository, args[1])
			if err != nil {
				return err
			}
			output, exists := metadata.Outputs[args[2]]
			if !exists {
				return fmt.Errorf("product %s has no output %q", args[1], args[2])
			}
			return product.MaterializeCached(cmd.Context(), repository, output, args[3])
		},
	}
	command.Flags().StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	return command
}

func inspectProductCommand() *cobra.Command {
	var trustedRoot string
	command := &cobra.Command{
		Use:   "inspect REPOSITORY KEY",
		Short: "Print verified output digests without downloading their payloads",
		Args:  cobra.ExactArgs(2),
		RunE: func(cmd *cobra.Command, args []string) error {
			repository, err := productRepository(args[0])
			if err != nil {
				return err
			}
			verifier, err := product.NewVerifier(trustedRoot)
			if err != nil {
				return err
			}
			verified, err := verifier.Lookup(cmd.Context(), repository, args[1])
			if err != nil {
				return err
			}
			return json.NewEncoder(cmd.OutOrStdout()).Encode(verified)
		},
	}
	command.Flags().StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	return command
}

func productRepository(name string) (*remote.Repository, error) {
	return product.OpenRepository(name, nil, nil)
}

// witnessRepository writes records beside the products: reproductions,
// qualifications, inventories and a delivery's. It also writes the join of a
// push's packages. Reproduction and the join follow a run's publishers, one
// job to a role at most, and the plan and the qualification
// run when no publisher does, so each takes an equal part of the registry's
// capacity and none is divided as the publishers' is. A delivery runs beside
// a later run's publishers and writes a few small records, which the
// headroom above the publishers' budget holds.
func witnessRepository(name string) (*remote.Repository, error) {
	reference, err := registry.ParseReference(name)
	if err != nil {
		return nil, err
	}
	username, password := os.Getenv("COLLIDER_REGISTRY_USER"), secrets.registry
	if username == "" || password == "" {
		return nil, fmt.Errorf("recording in the product store requires registry credentials")
	}
	credential := auth.StaticCredential(reference.Registry, auth.Credential{Username: username, Password: password})
	rate := cijobs.RegistryLimit / len(cijobs.Runners)
	return product.OpenRepository(name, credential, func() int { return rate })
}

func publisherRepository(ctx context.Context, name string) (*remote.Repository, error) {
	reference, err := registry.ParseReference(name)
	if err != nil {
		return nil, err
	}
	username, password := os.Getenv("COLLIDER_REGISTRY_USER"), secrets.registry
	if username == "" || password == "" {
		return nil, fmt.Errorf("publishing requires registry credentials")
	}
	credential := auth.StaticCredential(reference.Registry, auth.Credential{Username: username, Password: password})
	job := os.Getenv("COLLIDER_JOB")
	var shares map[string]int
	if err := json.Unmarshal([]byte(os.Getenv("COLLIDER_REGISTRY_SHARES")), &shares); err != nil {
		return nil, fmt.Errorf("read publisher shares: %w", err)
	}
	initial, err := cijobs.Rate(shares, job, nil)
	if err != nil {
		return nil, err
	}
	var rate atomic.Int64
	rate.Store(int64(initial))
	fmt.Fprintf(os.Stderr, "registry: %s starts at %d requests/min\n", job, initial)
	run, err := strconv.ParseInt(os.Getenv("GITHUB_RUN_ID"), 10, 64)
	if err != nil || run <= 0 {
		return nil, fmt.Errorf("invalid publisher run ID")
	}
	attempt, err := strconv.Atoi(os.Getenv("GITHUB_RUN_ATTEMPT"))
	if err != nil || attempt <= 0 {
		return nil, fmt.Errorf("invalid publisher attempt")
	}
	if len(shares) > 1 {
		go func() {
			client := cirun.ReadClient(password)
			tick := time.NewTicker(time.Minute)
			defer tick.Stop()
			for {
				select {
				case <-ctx.Done():
					return
				case <-tick.C:
					finished, err := cirun.FinishedPublishers(ctx, client, run, attempt)
					if err != nil {
						fmt.Fprintf(os.Stderr, "registry: retaining allocation: %v\n", err)
						continue
					}
					next, err := cijobs.Rate(shares, job, finished)
					if err == nil && int64(next) > rate.Load() {
						rate.Store(int64(next))
						fmt.Fprintf(os.Stderr, "registry: %s raised to %d requests/min\n", job, next)
					}
				}
			}
		}()
	}
	return product.OpenRepository(name, credential, func() int { return int(rate.Load()) })
}
