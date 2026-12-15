package main

import (
	"bufio"
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"text/tabwriter"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/javapackage"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/testlane"
	"github.com/nucleus-os/nucleus/collider/internal/tracy"
)

// TracyBridge reads the checkout's Tracy headers and implementation.
// Android also resolves its local Swift packages from the checkout.
var buildSubmodules = append([]string{tracy.Gitlink}, javapackage.LocalPackages...)

// Initialize only missing submodules. A checked-out submodule may carry
// local work or point to a different revision.
func absentSubmodules(ctx context.Context, workspace string) ([]string, error) {
	command := exec.CommandContext(ctx, "git", append([]string{"-C", workspace, "submodule", "status", "--"}, buildSubmodules...)...)
	output, err := command.Output()
	if err != nil {
		return nil, fmt.Errorf("read build submodules: %w", err)
	}
	var absent []string
	for line := range strings.Lines(string(output)) {
		if strings.HasPrefix(line, "-") {
			if fields := strings.Fields(line); len(fields) >= 2 {
				absent = append(absent, fields[1])
			}
		}
	}
	return absent, nil
}

func setupCommand() *cobra.Command {
	var install bool
	command := &cobra.Command{
		Use:   "setup",
		Short: "Compare this host with its declared role, and install what is missing",
		Long: "Setup compares this host with the role collider/roles.json declares for it.\n" +
			"A host that matches builds under the declared keys and can publish; one that\n" +
			"differs builds under its own toolchains' keys and keeps those results local.\n" +
			"With --install, setup initializes missing Tracy and Swift Java submodules,\n" +
			"installs the collider command in ~/.local/bin, and\n" +
			"on Linux installs the declared packages that are missing through apt and,\n" +
			"with sudo, the test seat the GPU and session test lanes run on; on macOS it\n" +
			"downloads the selected Xcode's Metal Toolchain when it is missing. Setup\n" +
			"installs no Swift toolchain: on macOS, select the declared Xcode with\n" +
			"xcode-select or DEVELOPER_DIR; on Linux, put the declared Swift release\n" +
			"first on PATH, for example with swiftly.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, args []string) error {
			workspace := os.Getenv("NUCLEUS_WORKSPACE_ROOT")
			host, err := role.Host()
			if err != nil {
				return err
			}
			baseline, err := role.Load(workspace)
			if err != nil {
				return err
			}
			if host == role.Linux {
				if err := requireDebian(); err != nil {
					return err
				}
			}
			facts, err := plan.Survey(cmd.Context(), baseline, host)
			if err != nil {
				return err
			}
			out := cmd.OutOrStdout()
			table := tabwriter.NewWriter(out, 0, 4, 2, ' ', 0)
			fmt.Fprintln(table, "FACT\tDECLARED\tTHIS HOST\t")
			var packages []string
			swift, ndk, metal := true, true, true
			for _, fact := range facts {
				observed, mark := fact.Observed, "differs"
				if observed == "" {
					observed = "missing"
				}
				if fact.Matches {
					mark = "ok"
				}
				fmt.Fprintf(table, "%s\t%s\t%s\t%s\n", fact.Name, fact.Declared, observed, mark)
				switch {
				case fact.Matches:
				case fact.Name == "swift":
					swift = false
				case fact.Name == role.AndroidNDKTool:
					ndk = false
				case fact.Name == plan.MetalToolchain:
					metal = false
				case fact.Name != "xcode" && fact.Observed == "":
					// An installed package of another version is this
					// host's own: apt installs only what is missing.
					packages = append(packages, fact.Name)
				}
			}
			absent, err := absentSubmodules(cmd.Context(), workspace)
			if err != nil {
				return err
			}
			for _, path := range buildSubmodules {
				state := "ok"
				if slices.Contains(absent, path) {
					state = "not checked out"
				}
				fmt.Fprintf(table, "%s\t\t\t%s\n", path, state)
			}
			shimStatus, ready, err := shimState()
			if err != nil {
				return err
			}
			fmt.Fprintf(table, "collider command\t\t\t%s\n", shimStatus)
			if err := table.Flush(); err != nil {
				return err
			}
			if install {
				if len(absent) > 0 {
					if err := run(cmd, workspace, "git", append([]string{"submodule", "update", "--init", "--"}, absent...)...); err != nil {
						return err
					}
				}
				if !ready {
					if err := installShim(); err != nil {
						return err
					}
					if shimStatus, _, err = shimState(); err != nil {
						return err
					}
					if shimStatus != "installed" {
						path, _ := shimPath()
						fmt.Fprintf(out, "\nInstalled %s, which is %s: put its directory first on PATH.\n", path, shimStatus)
					}
				}
			} else if len(absent) > 0 || !ready {
				fmt.Fprintln(out, "\nRun collider setup --install to initialize missing submodules and install the collider command.")
			}
			if host == role.MacOS {
				if !facts[0].Matches {
					fmt.Fprintf(out, "\nSelect %s with xcode-select or DEVELOPER_DIR to build under the declared keys.\n", facts[0].Declared)
				}
				if !metal && install {
					return run(cmd, workspace, "xcodebuild", "-downloadComponent", "MetalToolchain")
				} else if !metal {
					fmt.Fprintln(out, "\nInstall the Metal Toolchain: xcodebuild -downloadComponent MetalToolchain\nOr run collider setup --install.")
				}
				return nil
			}
			if _, err := exec.LookPath("bwrap"); err != nil {
				packages = append(packages, "bubblewrap")
			}
			if !ndk {
				fmt.Fprintf(out, "\nInstall NDK %s with the Android SDK manager: sdkmanager \"ndk;%s\"\n", baseline.Linux.AndroidNDK, baseline.Linux.AndroidNDK)
			}
			if len(packages) > 0 && !install {
				fmt.Fprintf(out, "\nInstall the missing packages: sudo apt-get install %s\nOr run collider setup --install.\n", strings.Join(packages, " "))
			} else if len(packages) > 0 {
				if err := run(cmd, workspace, "sudo", append([]string{"apt-get", "install", "-y"}, packages...)...); err != nil {
					return err
				}
			}
			if !swift {
				fmt.Fprintf(out, "\nPut Swift %s first on PATH, for example with swiftly, to build under the declared keys.\n", baseline.SwiftLinux)
			}
			// The test seat the GPU and session lanes run on.
			if err := testlane.TestSeatReady(workspace); err != nil {
				if !install {
					fmt.Fprintf(out, "\nThe test seat is not installed (%v).\n", err)
					fmt.Fprintln(out, testSeatPieces)
					fmt.Fprintln(out, "Run collider setup --install to install it.")
					return nil
				}
				fmt.Fprintln(out, "\nInstalling the test seat with sudo:")
				fmt.Fprintln(out, testSeatPieces)
				user := os.Getenv("USER")
				if user == "" {
					return fmt.Errorf("USER is not set; the test seat's devices belong to the user it names")
				}
				return run(cmd, workspace, "sudo", filepath.Join(workspace, "tools/session-testing/install"), user)
			}
			return nil
		},
	}
	command.Flags().BoolVar(&install, "install", false, "Initialize missing build submodules, install the collider command, and on Linux the declared packages that are missing and the test seat")
	return command
}

// testSeatPieces says what tools/session-testing/install puts in place.
const testSeatPieces = `It holds the virtual displays and input devices the gpu-drm and session-kms
lanes run on, apart from the desktop on seat0:
  - vkms, loaded at boot with no default device (/etc/modules-load.d, /etc/modprobe.d)
  - the test seat's udev rule (/etc/udev/rules.d/72-nucleus-test-seat.rules)
  - the vkms device helper and its unit template (nucleus-vkms@.service)
  - the unit template that unplugs one of a device's connectors
  - a polkit rule letting this user start and stop those templates only`

// requireDebian rejects Linux hosts whose package versions dpkg cannot
// report, since those versions are what such a host's keys record.
func requireDebian() error {
	file, err := os.Open("/etc/os-release")
	if err != nil {
		return fmt.Errorf("read /etc/os-release: %w", err)
	}
	defer file.Close()
	lines := bufio.NewScanner(file)
	for lines.Scan() {
		key, value, _ := strings.Cut(lines.Text(), "=")
		value = strings.Trim(value, `"`)
		if (key == "ID" || key == "ID_LIKE") && strings.Contains(" "+value+" ", " debian ") || key == "ID" && value == "ubuntu" {
			return nil
		}
	}
	return fmt.Errorf("Linux development hosts are Debian-based: their keys record dpkg's package versions")
}

func run(cmd *cobra.Command, directory, name string, args ...string) error {
	command := exec.CommandContext(cmd.Context(), name, args...)
	command.Dir = directory
	command.Stdin, command.Stdout, command.Stderr = os.Stdin, cmd.OutOrStdout(), cmd.ErrOrStderr()
	return command.Run()
}
