package main

import (
	"encoding/json"
	"fmt"
	"os"
	"strings"

	digest "github.com/opencontainers/go-digest"
	"github.com/spf13/cobra"
	"oras.land/oras-go/v2/registry/remote"
	"oras.land/oras-go/v2/registry/remote/auth"

	"github.com/nucleus-os/nucleus/collider/internal/product"
)

func productCommand() *cobra.Command {
	var trustedRoot string
	group := &cobra.Command{Use: "product", Short: "Inspect registry products"}
	check := &cobra.Command{
		Use:   "verify REPOSITORY REFERENCE",
		Short: "Verify a product's protected-main provenance",
		Args:  cobra.ExactArgs(2),
		RunE: func(cmd *cobra.Command, args []string) error {
			repository, err := remote.NewRepository(args[0])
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
	group.AddCommand(check, publishProductCommand(), fetchProductCommand(), inspectProductCommand(), attachProofCommand())
	return group
}

func publishProductCommand() *cobra.Command {
	return &cobra.Command{
		Use:   "publish REPOSITORY KEY SLOT=FILE...",
		Short: "Publish file outputs and print the immutable attestation subject",
		Args:  cobra.MinimumNArgs(3),
		RunE: func(cmd *cobra.Command, args []string) error {
			repository, err := productRepository(args[0], true)
			if err != nil {
				return err
			}
			outputs := make(map[string]product.Output)
			for _, arg := range args[2:] {
				slot, file, ok := strings.Cut(arg, "=")
				if !ok || slot == "" || file == "" {
					return fmt.Errorf("expected SLOT=FILE, got %q", arg)
				}
				if _, exists := outputs[slot]; exists {
					return fmt.Errorf("duplicate output slot %q", slot)
				}
				outputs[slot] = product.Output{Path: file, MediaType: "application/octet-stream"}
			}
			descriptor, err := product.Publish(cmd.Context(), repository, args[1], outputs)
			if err != nil {
				return err
			}
			_, err = fmt.Fprintf(cmd.OutOrStdout(), "%s@%s\n", args[0], descriptor.Digest)
			return err
		},
	}
}

func fetchProductCommand() *cobra.Command {
	var trustedRoot string
	command := &cobra.Command{
		Use:   "fetch REPOSITORY KEY SLOT FILE",
		Short: "Verify and materialize a product output",
		Args:  cobra.ExactArgs(4),
		RunE: func(cmd *cobra.Command, args []string) error {
			repository, err := remote.NewRepository(args[0])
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
			repository, err := remote.NewRepository(args[0])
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
	repository, err := remote.NewRepository(name)
	if err != nil || !write {
		return repository, err
	}
	username, password := os.Getenv("COLLIDER_REGISTRY_USER"), os.Getenv("COLLIDER_REGISTRY_TOKEN")
	if username == "" || password == "" {
		return nil, fmt.Errorf("publishing requires registry credentials")
	}
	repository.Client = &auth.Client{
		Cache: auth.NewCache(),
		Credential: auth.StaticCredential(repository.Reference.Registry, auth.Credential{
			Username: username, Password: password,
		}),
	}
	return repository, nil
}

func attachProofCommand() *cobra.Command {
	return &cobra.Command{
		Use:   "attach-proof REPOSITORY BUNDLE SUBJECTS",
		Short: "Attach one Sigstore bundle to every product subject it covers",
		Args:  cobra.ExactArgs(3),
		RunE: func(cmd *cobra.Command, args []string) error {
			repository, err := productRepository(args[0], true)
			if err != nil {
				return err
			}
			bundle, err := os.ReadFile(args[1])
			if err != nil {
				return err
			}
			listing, err := os.ReadFile(args[2])
			if err != nil {
				return err
			}
			var subjects []digest.Digest
			for _, line := range strings.Split(strings.TrimSpace(string(listing)), "\n") {
				if fields := strings.Fields(line); len(fields) == 2 {
					subjects = append(subjects, digest.NewDigestFromEncoded(digest.SHA256, fields[0]))
				} else if line != "" {
					return fmt.Errorf("invalid subject line %q", line)
				}
			}
			if err := product.AttachProof(cmd.Context(), repository, bundle, subjects); err != nil {
				return err
			}
			verifier, err := product.NewVerifier("")
			if err != nil {
				return err
			}
			for _, subject := range subjects {
				if _, err := verifier.Resolve(cmd.Context(), repository, subject.String()); err != nil {
					return err
				}
				fmt.Fprintln(cmd.OutOrStdout(), "verified", subject)
			}
			return nil
		},
	}
}
