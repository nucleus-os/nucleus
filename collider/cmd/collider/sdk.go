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

func skiaKeyCommand() *cobra.Command {
	var swift, clang, ar, goToolchain string
	var explain bool
	command := &cobra.Command{
		Use:   "linux-skia-sdk-key PREBUILT_DIGEST",
		Short: "Compute the Linux Skia SDK product key",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			key, inputs, err := sdk.LinuxSkiaKey(cmd.Context(), os.Getenv("NUCLEUS_WORKSPACE_ROOT"), args[0], swift, clang, ar, goToolchain)
			if err != nil {
				return err
			}
			if explain {
				if _, err := fmt.Fprintln(cmd.ErrOrStderr(), string(inputs)); err != nil {
					return err
				}
			}
			_, err = fmt.Fprintln(cmd.OutOrStdout(), key)
			return err
		},
	}
	command.Flags().StringVar(&swift, "swift", "", "Declared Swift toolchain identity")
	command.Flags().StringVar(&clang, "clang", "", "Declared Clang identity")
	command.Flags().StringVar(&ar, "ar", "", "Declared llvm-ar identity")
	command.Flags().StringVar(&goToolchain, "go", "", "Declared Go toolchain identity")
	command.Flags().BoolVar(&explain, "explain-identity", false, "Print canonical task inputs to stderr")
	return command
}

func sdkSnapshotCommand() *cobra.Command {
	return &cobra.Command{
		Use:   "export-sdk-snapshot SOURCE_PACKAGE XCFRAMEWORK LINUX_ZIP OUTPUT",
		Short: "Write a local SDK mirror with the macOS and Linux Skia artifacts",
		Args:  cobra.ExactArgs(4),
		RunE: func(cmd *cobra.Command, args []string) error {
			version, err := sdk.ExportSnapshot(cmd.Context(), args[0], args[1], args[2], args[3])
			if err != nil {
				return err
			}
			_, err = fmt.Fprintln(cmd.OutOrStdout(), version)
			return err
		},
	}
}

func sdkManifestCommand() *cobra.Command {
	return &cobra.Command{
		Use:   "render-sdk-manifest MACOS_MANIFEST LINUX_MANIFEST PACKAGE_RESOLVED",
		Short: "Generate the local SwiftPM manifest for the Nucleus SDK",
		Args:  cobra.ExactArgs(3),
		RunE: func(cmd *cobra.Command, args []string) error {
			var files []*os.File
			for _, name := range args {
				file, err := os.Open(name)
				if err != nil {
					return err
				}
				defer file.Close()
				files = append(files, file)
			}
			return sdk.RenderManifest(files[0], files[1], files[2], cmd.OutOrStdout())
		},
	}
}

func sdkSourcePackageCommand() *cobra.Command {
	return &cobra.Command{
		Use:   "prepare-sdk-sources MACOS_MANIFEST LINUX_MANIFEST OUTPUT",
		Short: "Stage the SDK sources and the generated SwiftPM manifest",
		Args:  cobra.ExactArgs(3),
		RunE: func(cmd *cobra.Command, args []string) error {
			return sdk.PrepareSourcePackage(os.Getenv("NUCLEUS_WORKSPACE_ROOT"), args[0], args[1], args[2])
		},
	}
}

func sdkSnapshotKeyCommand() *cobra.Command {
	var gitVersion string
	var explain bool
	command := &cobra.Command{
		Use:   "sdk-snapshot-key MACOS_MANIFEST LINUX_MANIFEST XCFRAMEWORK_DIGEST LINUX_ZIP_DIGEST",
		Short: "Compute the SDK snapshot key from its consumed inputs",
		Args:  cobra.ExactArgs(4),
		RunE: func(cmd *cobra.Command, args []string) error {
			key, inputs, err := sdk.SnapshotKey(cmd.Context(), os.Getenv("NUCLEUS_WORKSPACE_ROOT"), args[0], args[1], args[2], args[3], gitVersion)
			if err != nil {
				return err
			}
			if explain {
				if _, err := fmt.Fprintln(cmd.ErrOrStderr(), string(inputs)); err != nil {
					return err
				}
			}
			_, err = fmt.Fprintln(cmd.OutOrStdout(), key)
			return err
		},
	}
	command.Flags().StringVar(&gitVersion, "git", "", "Declared Git toolchain identity")
	command.Flags().BoolVar(&explain, "explain-identity", false, "Print canonical task inputs to stderr")
	return command
}
