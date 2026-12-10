package main

import (
	"bufio"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"text/tabwriter"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/android"
	"github.com/nucleus-os/nucleus/collider/internal/cache"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/role"
)

func setupCommand() *cobra.Command {
	var install bool
	command := &cobra.Command{
		Use:   "setup",
		Short: "Compare this host with its declared role, and install what is missing",
		Long: "Setup compares this host with the role collider/roles.json declares for it.\n" +
			"A host that matches builds under the declared keys and can publish; one that\n" +
			"differs builds under its own toolchains' keys and keeps those results local.\n" +
			"With --install, setup checks out the Android package's local packages that\n" +
			"were never checked out, installs the collider command in ~/.local/bin, and\n" +
			"on Linux installs the declared packages through apt and the pinned Swift\n" +
			"toolchain into the account cache. On macOS, select the declared Xcode with\n" +
			"xcode-select or DEVELOPER_DIR.",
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
			swift, ndk := true, true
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
				case fact.Name != "xcode":
					packages = append(packages, fact.Name)
				}
			}
			absent, err := absentPackages(cmd.Context(), workspace)
			if err != nil {
				return err
			}
			for _, path := range android.LocalPackages {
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
				fmt.Fprintln(out, "\nRun collider setup --install to check out the local packages and install the collider command.")
			}
			if host == role.MacOS {
				if !facts[0].Matches {
					fmt.Fprintf(out, "\nSelect %s with xcode-select or DEVELOPER_DIR to build under the declared keys.\n", facts[0].Declared)
				}
				return nil
			}
			if _, err := exec.LookPath("bwrap"); err != nil {
				packages = append(packages, "bubblewrap")
			}
			prefix, err := toolchainPrefix(baseline)
			if err != nil {
				return err
			}
			if !ndk {
				fmt.Fprintf(out, "\nInstall NDK %s with the Android SDK manager: sdkmanager \"ndk;%s\"\n", baseline.Linux.AndroidNDK, baseline.Linux.AndroidNDK)
			}
			if !install {
				if len(packages) > 0 {
					fmt.Fprintf(out, "\nInstall the packages: sudo apt-get install %s\n", strings.Join(packages, " "))
				}
				if !swift {
					fmt.Fprintf(out, "Install the pinned Swift toolchain: tools/install-swift-toolchain-linux.sh swift-sdk/toolchain-inputs.json %s\n", prefix)
				}
				if len(packages) > 0 || !swift {
					fmt.Fprintln(out, "Or run collider setup --install.")
				}
				return nil
			}
			if len(packages) > 0 {
				if err := run(cmd, workspace, "sudo", append([]string{"apt-get", "install", "-y"}, packages...)...); err != nil {
					return err
				}
			}
			if !swift {
				installer := filepath.Join(workspace, "tools", "install-swift-toolchain-linux.sh")
				if err := run(cmd, workspace, installer, filepath.Join(workspace, "swift-sdk", "toolchain-inputs.json"), prefix); err != nil {
					return err
				}
				fmt.Fprintf(out, "\nPut the pinned toolchain first on PATH: export PATH=%s:$PATH\n", filepath.Join(prefix, "usr", "bin"))
			}
			return nil
		},
	}
	command.Flags().BoolVar(&install, "install", false, "Check out the local packages, install the collider command, and on Linux the declared packages and Swift toolchain")
	return command
}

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

// toolchainPrefix is where setup installs the pinned Swift toolchain.
func toolchainPrefix(baseline role.Baseline) (string, error) {
	root, err := cache.Root()
	if err != nil {
		return "", err
	}
	return filepath.Join(root, "toolchains", "swift-"+baseline.SwiftLinux[:16]), nil
}

func run(cmd *cobra.Command, directory, name string, args ...string) error {
	command := exec.CommandContext(cmd.Context(), name, args...)
	command.Dir = directory
	command.Stdin, command.Stdout, command.Stderr = os.Stdin, cmd.OutOrStdout(), cmd.ErrOrStderr()
	return command.Run()
}
