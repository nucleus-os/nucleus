package main

import (
	"context"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"text/tabwriter"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/environment"
	"github.com/nucleus-os/nucleus/collider/internal/javapackage"
	"github.com/nucleus-os/nucleus/collider/internal/macroot"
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

// checkout is what setup puts in place on every host: the submodules the
// build reads and the collider command.
type checkout struct {
	absent  []string
	command string
	ready   bool
}

func checkoutState(ctx context.Context, workspace string) (checkout, error) {
	absent, err := absentSubmodules(ctx, workspace)
	if err != nil {
		return checkout{}, err
	}
	command, ready, err := shimState()
	return checkout{absent: absent, command: command, ready: ready}, err
}

func (state checkout) write(table io.Writer) {
	for _, path := range buildSubmodules {
		mark := "ok"
		if slices.Contains(state.absent, path) {
			mark = "not checked out"
		}
		fmt.Fprintf(table, "%s\t\t\t%s\n", path, mark)
	}
	fmt.Fprintf(table, "collider command\t\t\t%s\n", state.command)
}

// complete installs what the checkout lacks, or says how to.
func (state checkout) complete(cmd *cobra.Command, workspace string, install bool) error {
	out := cmd.OutOrStdout()
	if !install {
		if len(state.absent) > 0 || !state.ready {
			fmt.Fprintln(out, "\nRun collider setup --install to initialize missing submodules and install the collider command.")
		}
		return nil
	}
	if len(state.absent) > 0 {
		if err := run(cmd, workspace, "git", append([]string{"submodule", "update", "--init", "--"}, state.absent...)...); err != nil {
			return err
		}
	}
	if state.ready {
		return nil
	}
	if err := installShim(); err != nil {
		return err
	}
	status, _, err := shimState()
	if err != nil {
		return err
	}
	if status != "installed" {
		path, _ := shimPath()
		fmt.Fprintf(out, "\nInstalled %s, which is %s: put its directory first on PATH.\n", path, status)
	}
	return nil
}

func setupCommand() *cobra.Command {
	var install bool
	command := &cobra.Command{
		Use:   "setup",
		Short: "Compare this host with its declared role, and install what is missing",
		Long: "Setup compares this host with the role collider/roles.json declares for it.\n" +
			"A host that matches builds under the declared keys and can publish; one\n" +
			"that differs builds under its own toolchain's keys and keeps those results\n" +
			"local.\n" +
			"The Linux role builds in roots of pinned trees, which Collider assembles in\n" +
			"the account's cache when a task first reads one, so setup installs no\n" +
			"compiler, Swift toolchain or build tool. It checks what a root asks of the\n" +
			"host: bubblewrap, unprivileged user namespaces and, where AppArmor restricts\n" +
			"those, a profile that grants them to bubblewrap; and the user's service\n" +
			"manager, which the tests that start sessions run in. It then compares the\n" +
			"host's own packages: the ones the role declares, which the tests on the\n" +
			"host's devices, the tests that start sessions, the Wayland benchmarks and\n" +
			"the SDK's consumer check load or start, and the development packages the\n" +
			"editor's compiler reads beside the pinned Swift toolchain. A task that\n" +
			"names a declared package this host has at another version runs under this\n" +
			"host's key.\n" +
			"With --install, setup initializes missing Tracy and Swift Java submodules,\n" +
			"installs the collider command in ~/.local/bin, and on Linux installs the\n" +
			"packages that are missing through apt and, with sudo, the test seat the GPU\n" +
			"and session test lanes run on.\n" +
			"The macOS role builds under a profile that shows the declared Xcode, the\n" +
			"system volume and a task's declared inputs. Setup finds that Xcode among\n" +
			"the applications of /Applications, whichever Xcode the host selects, and\n" +
			"checks what the profile asks of the host: sandbox-exec, the authenticated\n" +
			"root, which holds the system volume to its system build, and the shell\n" +
			"/bin/sh starts. A Mac without the declared\n" +
			"Xcode, or with an unsealed system volume, builds under keys of its own.\n" +
			"The SDK's consumer check alone builds with the Xcode the host selects.\n" +
			"The Windows role builds in an AppContainer that shows the Swift toolchain,\n" +
			"the C++ toolset and the Windows SDK. Setup compares what each holds with\n" +
			"the role and, with --install, runs the pinned Swift installer. Visual\n" +
			"Studio's own installer adds the other two, under the host's license.",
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
			if host == role.Windows && install {
				fmt.Fprintln(cmd.OutOrStdout(), "Checking the Windows SDK, Visual Studio and Swift toolchain")
			}
			facts, err := plan.Survey(cmd.Context(), baseline, host)
			if err != nil {
				return err
			}
			if host == role.Windows {
				return setupWindows(cmd, workspace, facts, install)
			}
			if host == role.Linux {
				development, err := developmentPackages(cmd.Context(), workspace, baseline)
				if err != nil {
					return err
				}
				facts = append(facts, development...)
			}
			out := cmd.OutOrStdout()
			table := tabwriter.NewWriter(out, 0, 4, 2, ' ', 0)
			fmt.Fprintln(table, "FACT\tDECLARED\tTHIS HOST\t")
			var packages, lacking []string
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
				case fact.Name == plan.Bubblewrap && fact.Observed == "":
					packages = append(packages, "bubblewrap")
				case plan.Remedy(fact.Name) != "":
					lacking = append(lacking, fact.Name)
				case host == role.Linux && fact.Observed == "":
					// An installed package of another version is this
					// host's own: apt installs only what is missing.
					packages = append(packages, fact.Name)
				}
			}
			checkout, err := checkoutState(cmd.Context(), workspace)
			if err != nil {
				return err
			}
			checkout.write(table)
			if err := table.Flush(); err != nil {
				return err
			}
			if err := checkout.complete(cmd, workspace, install); err != nil {
				return err
			}
			if host == role.MacOS {
				for _, fact := range facts {
					switch {
					case fact.Matches:
					case fact.Name == "xcode":
						fmt.Fprintf(out, "\nInstall %s under %s to build under the declared keys: this host builds with %s, under keys of its own.\n", fact.Declared, macroot.Applications, fact.Observed)
					case fact.Name == plan.XcodeSelection:
						fmt.Fprintf(out, "\nNo build action reads the Xcode this host selects. The SDK's consumer check builds with it: sudo xcode-select -s %s\n", fact.Declared)
					default:
						fmt.Fprintf(out, "\n%s\n", plan.MacRemedy(fact.Name))
					}
				}
				return nil
			}
			for _, capability := range lacking {
				fmt.Fprintf(out, "\n%s\n", plan.Remedy(capability))
			}
			if _, err := exec.LookPath("apt-get"); len(packages) > 0 && err != nil {
				fmt.Fprintf(out, "\nInstall these with the host's package manager, under the names it gives them: %s\n", strings.Join(packages, " "))
			} else if len(packages) > 0 && !install {
				fmt.Fprintf(out, "\nInstall the missing packages: sudo apt-get install %s\nOr run collider setup --install.\n", strings.Join(packages, " "))
			} else if len(packages) > 0 {
				if err := run(cmd, workspace, "sudo", append([]string{"apt-get", "install", "-y"}, packages...)...); err != nil {
					return err
				}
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
	command.Flags().BoolVar(&install, "install", false, "Initialize missing build submodules, install the collider command, and on Linux the host packages that are missing and the test seat")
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

// developmentPackages compares the host with the packages the frameworks
// compile and link against. A root holds the pinned ones, so no build
// reads the host's. The editor's compiler does, beside the pinned Swift
// toolchain, and so does a program a lane or collider run starts on the
// host itself: any version serves, and none is part of a key.
func developmentPackages(ctx context.Context, workspace string, baseline role.Baseline) ([]plan.Fact, error) {
	declaration, err := environment.ReadDeclaration(workspace)
	if err != nil {
		return nil, err
	}
	var facts []plan.Fact
	for _, name := range declaration.Development() {
		// A package the role declares is compared at its version above.
		if _, declared := baseline.Linux.Packages[name]; declared {
			continue
		}
		version, installed := plan.InstalledPackage(ctx, name)
		facts = append(facts, plan.Fact{Name: name, Declared: "installed", Observed: version, Matches: installed})
	}
	return facts, nil
}

func run(cmd *cobra.Command, directory, name string, args ...string) error {
	command := exec.CommandContext(cmd.Context(), name, args...)
	command.Dir = directory
	command.Stdin, command.Stdout, command.Stderr = os.Stdin, cmd.OutOrStdout(), cmd.ErrOrStderr()
	return command.Run()
}
