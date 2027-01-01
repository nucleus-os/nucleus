package main

import (
	"fmt"
	"text/tabwriter"
	"time"

	"github.com/spf13/cobra"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/hold"
)

// locksCommand shows what the account's commands hold of the machine.
func locksCommand() *cobra.Command {
	return &cobra.Command{
		Use:   "locks",
		Short: "Show what commands hold or wait for on this machine",
		Long: "Show each hold on a machine resource, in every checkout of this account: the machine, " +
			"which every action shares and a measurement has alone, and the seats session tests take. " +
			"A command that died holds nothing.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			machine, err := hold.Account()
			if err != nil {
				return err
			}
			holders, err := machine.Holders()
			if err != nil {
				return err
			}
			if len(holders) == 0 {
				_, err := fmt.Fprintln(cmd.OutOrStdout(), "no command holds anything")
				return err
			}
			table := tabwriter.NewWriter(cmd.OutOrStdout(), 0, 0, 2, ' ', 0)
			fmt.Fprintln(table, "RESOURCE\tACCESS\tFOR\tPID\tWORK\tCHECKOUT")
			for _, holder := range holders {
				access := "alone"
				if holder.Shared {
					access = "shared"
				}
				if holder.Waiting {
					access = "waiting, " + access
				}
				fmt.Fprintf(table, "%s\t%s\t%s\t%d\t%s\t%s\n", holder.Resource, access,
					time.Since(holder.Since).Round(time.Second), holder.PID, holder.Work, holder.Checkout)
			}
			return table.Flush()
		},
	}
}
