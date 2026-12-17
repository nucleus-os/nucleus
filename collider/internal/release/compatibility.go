package release

import (
	"bytes"
	"compress/gzip"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

var contracts = []string{"api", "abi"}

// Compare the actual staged baseline with the interfaces produced by this
// role. A changed descriptor needs a semantic comparison: compiler versions
// can encode the same public contract differently. The Linux role's
// digester runs in tools.
func compare(ctx context.Context, env *task.Env, tools *process.Root, name, owner, report, pkg, directory string) error {
	entries, err := os.ReadDir(filepath.Join(pkg, "abi"))
	if err != nil {
		return err
	}
	if len(entries) != len(contracts) {
		return fmt.Errorf("expected only the %s API and ABI baselines in abi/", owner)
	}
	var actions []task.Action
	for _, mode := range contracts {
		baseline := filepath.Join(pkg, "abi", owner+"."+mode+".json.gz")
		data, err := readBaseline(baseline)
		if err != nil {
			return fmt.Errorf("read %s: %w", baseline, err)
		}
		current, err := env.Fetch(ctx, report, mode)
		if err != nil {
			return err
		}
		candidate, err := os.ReadFile(current)
		if err != nil {
			return err
		}
		if bytes.Equal(data, candidate) {
			continue
		}
		if err := checkModules(data, candidate); err != nil {
			return fmt.Errorf("%s: %w", baseline, err)
		}
		old := filepath.Join(directory, mode+".json")
		if err := os.WriteFile(old, data, 0600); err != nil {
			return err
		}
		digester := process.Command{
			Path: linuxroot.SwiftBin + "/swift-api-digester", Args: diagnosticArgs(mode, old, current),
			Dir: directory, Env: linuxroot.SwiftVariables(), Isolated: true, Root: tools,
		}
		if owner == role.MacOS {
			digester = process.Command{
				Path: "/usr/bin/xcrun", Args: append([]string{"--sdk", "macosx", "swift-api-digester"}, digester.Args...),
				Dir: directory, Env: framework.Xcode(),
			}
		}
		actions = append(actions, task.Action{Name: name + "." + mode, Command: digester})
	}
	if len(actions) == 0 {
		return nil
	}
	return env.Execute(ctx, actions)
}

func readBaseline(path string) ([]byte, error) {
	file, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	reader, err := gzip.NewReader(file)
	if err != nil {
		return nil, err
	}
	defer reader.Close()
	return io.ReadAll(reader)
}

func diagnosticArgs(mode, baseline, current string) []string {
	args := []string{"-diagnose-sdk", "-compiler-style-diags", "-error-on-abi-breakage", "-input-paths", baseline, "-input-paths", current}
	if mode == "abi" {
		args = append(args, "-abi")
	}
	return args
}

// The digester compares declarations. A removed facade may contain only
// imports, so also check which modules contributed import records.
func checkModules(old, current []byte) error {
	importers := func(data []byte) (map[string]bool, error) {
		var report struct {
			ABIRoot struct {
				Children []struct{ Kind, ModuleName string }
			}
		}
		if err := json.Unmarshal(data, &report); err != nil {
			return nil, err
		}
		names := map[string]bool{}
		for _, node := range report.ABIRoot.Children {
			if node.Kind == "Import" && node.ModuleName != "" {
				names[node.ModuleName] = true
			}
		}
		if len(names) == 0 {
			return nil, fmt.Errorf("no module imports in SDK descriptor")
		}
		return names, nil
	}
	before, err := importers(old)
	if err != nil {
		return err
	}
	after, err := importers(current)
	if err != nil {
		return err
	}
	for name := range before {
		if !after[name] {
			return fmt.Errorf("removed public module %s", name)
		}
	}
	return nil
}
