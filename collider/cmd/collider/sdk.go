package main

import (
	"fmt"
	"os"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/execution"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/spf13/cobra"
)

func skiaBundleCommand() *cobra.Command {
	return &cobra.Command{
		Use:   "linux-skia-bundle HEADERS ZIP TRIPLE=LIBRARY...",
		Short: "Assemble the Linux Skia SwiftPM artifact bundle",
		Args:  cobra.MinimumNArgs(3),
		RunE: func(cmd *cobra.Command, args []string) error {
			libraries := make(map[string]string)
			for _, arg := range args[2:] {
				triple, library, ok := strings.Cut(arg, "=")
				if !ok || triple == "" || library == "" {
					return fmt.Errorf("expected TRIPLE=LIBRARY, got %q", arg)
				}
				if _, exists := libraries[triple]; exists {
					return fmt.Errorf("duplicate triple %q", triple)
				}
				libraries[triple] = library
			}
			checksum, err := sdk.AssembleLinuxSkia(args[0], libraries, args[1])
			if err != nil {
				return err
			}
			_, err = fmt.Fprintln(cmd.OutOrStdout(), checksum)
			return err
		},
	}
}

func skiaArchiveCommand() *cobra.Command {
	var tool string
	command := &cobra.Command{
		Use:   "linux-skia-archive ARCHIVE_DIRECTORY OUTPUT",
		Short: "Merge the Linux Skia prebuilt static archives",
		Args:  cobra.ExactArgs(2),
		RunE: func(cmd *cobra.Command, args []string) error {
			return sdk.MergeLinuxSkia(cmd.Context(), tool, args[0], args[1], cmd.ErrOrStderr())
		},
	}
	command.Flags().StringVar(&tool, "ar", "llvm-ar", "Archive tool with MRI support")
	return command
}

func skiaHeadersCommand() *cobra.Command {
	var clang string
	command := &cobra.Command{
		Use:   "linux-skia-headers SKIA_HEADERS SWIFT_INCLUDE OUTPUT BRIDGE...",
		Short: "Export the Skia and Swift headers read by the SDK bridges",
		Args:  cobra.MinimumNArgs(4),
		RunE: func(cmd *cobra.Command, args []string) error {
			return sdk.DiscoverSkiaHeaders(cmd.Context(), clang, args[0], args[1], args[2], args[3:], cmd.ErrOrStderr())
		},
	}
	command.Flags().StringVar(&clang, "clang", "clang++", "Clang C++ compiler")
	return command
}

func skiaProducerCommand() *cobra.Command {
	return &cobra.Command{
		Use:   "build-linux-skia-sdk PREBUILT SWIFT_INCLUDE ZIP",
		Short: "Build the Linux Skia SwiftPM artifact from an installed prebuilt",
		Args:  cobra.ExactArgs(3),
		RunE: func(cmd *cobra.Command, args []string) error {
			report := execution.NewReport(cmd.ErrOrStderr(), nil, os.Getenv("GITHUB_ACTIONS") == "true")
			run, err := sdk.BuildLinuxSkia(cmd.Context(), os.Getenv("NUCLEUS_WORKSPACE_ROOT"), args[0], args[1], args[2], report)
			if run != "" {
				fmt.Fprintln(cmd.ErrOrStderr(), "Run:", run)
			}
			return err
		},
	}
}
