package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"text/tabwriter"

	"github.com/spf13/cobra"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/winroot"
)

// setupWindows reports what differs from the Windows role and, with install,
// runs the pinned Swift installer where the host lacks the role's toolchain.
func setupWindows(cmd *cobra.Command, workspace string, baseline role.Baseline, install bool) error {
	out := cmd.OutOrStdout()
	var prepare func() error
	if install {
		fmt.Fprintln(out, "Checking the Windows SDK, Visual Studio and Swift toolchain")
		host, err := winroot.Locate(baseline)
		if err != nil {
			return err
		}
		if host.Held(winroot.Swift) != nil {
			prepare = func() error { return installWindowsSwift(cmd, workspace, baseline) }
		}
	}
	facts, err := plan.WindowsSurvey(baseline, prepare)
	if err != nil {
		return err
	}
	table := tabwriter.NewWriter(out, 0, 4, 2, ' ', 0)
	fmt.Fprintln(table, "FACT\tDECLARED\tTHIS HOST\t")
	missing := map[string]bool{}
	for _, fact := range facts {
		if fact.Name == winroot.Swift && prepare != nil {
			if !fact.Matches {
				return fmt.Errorf("the installed Swift toolchain is %s, and the role declares %s", fact.Observed, fact.Declared)
			}
			fmt.Fprintf(out, "Installed Swift %s: ok\n", fact.Observed)
		}
		observed, mark := fact.Observed, "differs"
		if observed == "" {
			observed, missing[fact.Name] = "missing", true
		}
		if fact.Matches {
			mark = "ok"
		}
		fmt.Fprintf(table, "%s\t%s\t%s\t%s\n", fact.Name, fact.Declared, observed, mark)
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
	if missing[winroot.Toolset] || missing[winroot.WindowsSDK] {
		fmt.Fprintf(out, "\nAdd the C++ toolset %s and the Windows SDK %s with the Visual Studio installer.\n",
			baseline.Windows.Toolset.Version, baseline.Windows.SDK.Version)
	}
	if missing[winroot.Swift] {
		if install {
			return fmt.Errorf("could not verify the installed Swift toolchain")
		}
		fmt.Fprintln(out, "\nRun collider setup --install to install the Swift toolchain.")
	}
	return nil
}

func installWindowsSwift(cmd *cobra.Command, workspace string, baseline role.Baseline) error {
	data, err := os.ReadFile(filepath.Join(workspace, role.ToolchainInputs))
	if err != nil {
		return err
	}
	var inputs struct {
		Toolchain struct{ URL, SHA256 string } `json:"windowsToolchain"`
	}
	if err := json.Unmarshal(data, &inputs); err != nil {
		return fmt.Errorf("read %s: %w", role.ToolchainInputs, err)
	}
	fetched, err := acquire.Fetch(cmd.Context(), inputs.Toolchain.URL, inputs.Toolchain.SHA256)
	if err != nil {
		return fmt.Errorf("acquire the Swift installer: %w", err)
	}
	defer fetched.Release()
	// The cache names a download by its digest, and the system starts a
	// program by its extension.
	directory, err := os.MkdirTemp("", "swift")
	if err != nil {
		return err
	}
	defer os.RemoveAll(directory)
	installer := filepath.Join(directory, "swift-installer.exe")
	// Hold the verified download's lease through installation. Only a
	// temporary executable name is needed on a volume with hard links.
	if err := os.Link(fetched.Path, installer); err != nil {
		if err := copyFile(fetched.Path, installer); err != nil {
			return err
		}
	}
	fmt.Fprintf(cmd.OutOrStdout(), "\nInstalling Swift %s\n", baseline.Windows.Swift.Version)
	if err := run(cmd, workspace, installer, "/quiet", "/norestart"); err != nil {
		return fmt.Errorf("install Swift: %w", err)
	}
	return nil
}
