package main

import (
	"encoding/json"
	"fmt"
	"os"
	"strconv"

	"github.com/spf13/cobra"
	"oras.land/oras-go/v2/registry"
	"oras.land/oras-go/v2/registry/remote"
	"oras.land/oras-go/v2/registry/remote/auth"

	"github.com/nucleus-os/nucleus/collider/internal/product"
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
			repository, err := productRepository(args[0], false)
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
	group.AddCommand(check, jobsCommand(), fetchProductCommand(), inspectProductCommand())
	return group
}

func fetchProductCommand() *cobra.Command {
	var trustedRoot string
	command := &cobra.Command{
		Use:   "fetch REPOSITORY KEY SLOT FILE",
		Short: "Verify and materialize a product output",
		Args:  cobra.ExactArgs(4),
		RunE: func(cmd *cobra.Command, args []string) error {
			repository, err := productRepository(args[0], false)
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
			repository, err := productRepository(args[0], false)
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

// productRepository opens a product repository, anonymously unless the command
// writes to it.
func productRepository(name string, write bool) (*remote.Repository, error) {
	var credential auth.CredentialFunc
	if write {
		reference, err := registry.ParseReference(name)
		if err != nil {
			return nil, err
		}
		username, password := os.Getenv("COLLIDER_REGISTRY_USER"), os.Getenv("COLLIDER_REGISTRY_TOKEN")
		if username == "" || password == "" {
			return nil, fmt.Errorf("publishing requires registry credentials")
		}
		credential = auth.StaticCredential(reference.Registry, auth.Credential{Username: username, Password: password})
	}
	budget := 0
	if raw := os.Getenv("COLLIDER_REGISTRY_REQUESTS_PER_MINUTE"); write && raw != "" {
		rate, err := strconv.Atoi(raw)
		if err != nil || rate < 1 || rate > 2000 {
			return nil, fmt.Errorf("invalid publisher request budget %q", raw)
		}
		budget = rate
	}
	return product.OpenRepository(name, credential, budget)
}
