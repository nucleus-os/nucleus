package main

import (
	"fmt"
	"os"
	"runtime/debug"

	"github.com/spf13/cobra"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
)

// fillsCache marks a command that can add to the account cache; after it
// ends, successfully or not, idle entries are reclaimed toward the budget.
const fillsCache = "fills-cache"

// rootCommand builds Collider's command tree.
func rootCommand() *cobra.Command {
	root := &cobra.Command{Use: "collider", Short: "Build, test, and operate the Bitmeadow repository", SilenceUsage: true}
	root.AddCommand(
		buildCommand(), testCommand(), affectedCommand(), planCommand(), graphCommand(), generateCommand(), runCommand(), protonCommand(), setupCommand(),
		runsCommand(), logsCommand(), locksCommand(), reportCommand(), explainCommand(), cacheCommand(), environmentCommand(), ciCommand(),
		sdkCommand(), bspCommand(), lspCommand(), toolchainCommand(), mobileCommand(),
	)
	root.CompletionOptions.DisableDefaultCmd = true
	markFillers(root)
	return root
}

func main() {
	if len(os.Args) > 1 && os.Args[1] == process.SocketFilterArgument {
		err := process.RunSocketFiltered(os.Args[2:])
		fmt.Fprintf(os.Stderr, "collider: %v\n", err)
		os.Exit(127)
	}
	if len(os.Args) > 1 && os.Args[1] == process.ContainerArgument {
		status, err := process.RunContained(os.Args[2:])
		if err != nil {
			fmt.Fprintf(os.Stderr, "collider: %v\n", err)
			os.Exit(127)
		}
		os.Exit(status)
	}
	root := rootCommand()
	if info, ok := debug.ReadBuildInfo(); ok {
		root.Version = info.GoVersion
	}
	executed, err := root.ExecuteC()
	if executed != nil && executed.Annotations[fillsCache] == "true" {
		if pruneErr := pruneAccount(cache.Budget); pruneErr != nil {
			fmt.Fprintf(os.Stderr, "warning: reclaim the account cache: %v\n", pruneErr)
		}
	}
	if err != nil {
		os.Exit(1)
	}
}

// markFillers annotates the commands that fetch or execute.
func markFillers(command *cobra.Command) {
	for _, child := range command.Commands() {
		switch child.Name() {
		case "build", "test", "affected", "generate", "run", "fetch", "baseline", "mobile":
			if child.Annotations == nil {
				child.Annotations = map[string]string{}
			}
			child.Annotations[fillsCache] = "true"
		}
		markFillers(child)
	}
}

func cacheCommand() *cobra.Command {
	command := &cobra.Command{Use: "cache", Short: "Inspect and reclaim the account cache"}
	var budget int64
	prune := &cobra.Command{
		Use:   "prune",
		Short: "Reclaim idle account cache entries, least recently used first, to a byte budget",
		Long: "Collider reclaims idle entries toward its budget after every command that " +
			"fills the cache; prune does so on request, to that budget or a smaller one. " +
			"Entries a running command holds stay.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			stores, err := cache.Account()
			if err != nil {
				return err
			}
			// The account's budget is this host's, so no default of the
			// flag states it: the command's help is the same on every host.
			if !cmd.Flags().Changed("budget") {
				budget = cache.Budget
			}
			total, err := cache.Prune(budget, stores...)
			if err != nil {
				return err
			}
			fmt.Fprintf(cmd.OutOrStdout(), "the account cache holds %d bytes\n", total)
			return nil
		},
	}
	prune.Flags().Int64Var(&budget, "budget", 0, "Byte budget to reclaim toward, in place of the account's, which collider cache usage shows")
	usage := &cobra.Command{
		Use:   "usage",
		Short: "Show the account cache's entries, least recently used first",
		Args:  cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			stores, err := cache.Account()
			if err != nil {
				return err
			}
			entries, total, err := cache.Entries(stores...)
			if err != nil {
				return err
			}
			for _, entry := range entries {
				fmt.Fprintf(cmd.OutOrStdout(), "%s  %12d  %s\n", entry.Used.UTC().Format("2006-01-02T15:04:05Z"), entry.Size, entry.Path)
			}
			fmt.Fprintf(cmd.OutOrStdout(), "%d bytes of a %d byte budget\n", total, cache.Budget)
			return nil
		},
	}
	command.AddCommand(prune, usage)
	return command
}

func pruneAccount(budget int64) error {
	stores, err := cache.Account()
	if err != nil {
		return err
	}
	_, err = cache.Prune(budget, stores...)
	return err
}
