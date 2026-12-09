package main

import (
	"os"
	"runtime/debug"

	"github.com/spf13/cobra"
)

func main() {
	root := &cobra.Command{Use: "collider", SilenceUsage: true}
	root.AddCommand(
		buildCommand(), testCommand(), planCommand(), generateCommand(), runCommand(), setupCommand(),
		runsCommand(), logsCommand(), ciCommand(),
	)
	if info, ok := debug.ReadBuildInfo(); ok {
		root.Version = info.GoVersion
	}
	if err := root.Execute(); err != nil {
		os.Exit(1)
	}
}
