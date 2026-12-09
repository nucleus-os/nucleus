package main

import (
	"fmt"
	"os"
	"runtime"
	"runtime/debug"

	"github.com/spf13/cobra"
)

func main() {
	root := &cobra.Command{Use: "collider", SilenceUsage: true}
	root.AddCommand(
		runsCommand(), logsCommand(), productCommand(), swiftManifestCommand(), skiaBundleCommand(), skiaArchiveCommand(), skiaHeadersCommand(), swiftManifestKeyCommand(), skiaProducerCommand(), skiaKeyCommand(), swiftClosureCommand(), sdkSnapshotCommand(), sdkManifestCommand(), sdkSourcePackageCommand(), sdkSnapshotKeyCommand(),
		&cobra.Command{
			Use:   "status",
			Short: "Show the current workspace",
			Args:  cobra.NoArgs,
			Run: func(cmd *cobra.Command, args []string) {
				fmt.Fprintln(cmd.OutOrStdout(), os.Getenv("NUCLEUS_WORKSPACE_ROOT"))
			},
		},
		&cobra.Command{
			Use:   "doctor",
			Short: "Show the Go launcher toolchain and host",
			Args:  cobra.NoArgs,
			Run: func(cmd *cobra.Command, args []string) {
				fmt.Fprintf(cmd.OutOrStdout(), "%s %s/%s\n", runtime.Version(), runtime.GOOS, runtime.GOARCH)
			},
		},
	)
	if info, ok := debug.ReadBuildInfo(); ok {
		root.Version = info.GoVersion
	}
	if err := root.Execute(); err != nil {
		os.Exit(1)
	}
}
