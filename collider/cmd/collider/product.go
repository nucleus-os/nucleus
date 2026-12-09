package main

import (
	"fmt"

	"github.com/nucleus-os/nucleus/collider/internal/product"
	"github.com/spf13/cobra"
	"oras.land/oras-go/v2/registry/remote"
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
	check.Flags().StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON")
	if err := check.MarkFlagRequired("trusted-root"); err != nil {
		panic(err)
	}
	group.AddCommand(check)
	return group
}
