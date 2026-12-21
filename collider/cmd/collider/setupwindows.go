package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"text/tabwriter"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/cache"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/winroot"
)

// setupWindows reports what differs from the Windows role and, with install,
// runs the pinned Swift installer where the host lacks the role's toolchain.
func setupWindows(cmd *cobra.Command, workspace string, facts []plan.Fact, install bool) error {
	out := cmd.OutOrStdout()
	table := tabwriter.NewWriter(out, 0, 4, 2, ' ', 0)
	fmt.Fprintln(table, "FACT\tDECLARED\tTHIS HOST\t")
	missing := map[string]bool{}
	for _, fact := range facts {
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
	baseline, err := role.Load(workspace)
	if err != nil {
		return err
	}
	if missing[winroot.Toolset] || missing[winroot.WindowsSDK] {
		fmt.Fprintf(out, "\nAdd the C++ toolset %s and the Windows SDK %s with the Visual Studio installer.\n",
			baseline.Windows.Toolset.Version, baseline.Windows.SDK.Version)
	}
	if !missing[winroot.Swift] {
		return nil
	}
	if !install {
		fmt.Fprintln(out, "\nRun collider setup --install to install the Swift toolchain.")
		return nil
	}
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
	fmt.Fprintf(out, "\nInstalling Swift %s\n", baseline.Windows.Swift.Version)
	if err := run(cmd, workspace, installer, "/quiet", "/norestart"); err != nil {
		return fmt.Errorf("install Swift: %w", err)
	}
	// The survey above read the host before the installer ran.
	installation, err := winroot.Locate(baseline)
	if err != nil {
		return err
	}
	account, err := cache.Root()
	if err != nil {
		return err
	}
	held, err := installation.Observe(winroot.Swift, filepath.Join(account, winroot.Records))
	if err != nil {
		return fmt.Errorf("the installer ended without the toolchain: %w", err)
	}
	if declared := baseline.Windows.Swift.Fact(); held != declared {
		return fmt.Errorf("the installed Swift toolchain is %s, and the role declares %s", held, declared)
	}
	fmt.Fprintf(out, "Installed Swift %s: ok\n", held)
	return nil
}
