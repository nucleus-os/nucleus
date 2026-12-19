package release

import (
	"bytes"
	"compress/gzip"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/task"
)

var contracts = []string{"api", "abi"}

// Baselines holds the interfaces the checkout last accepted for each role.
// A change that breaks them replaces them, so a break is always deliberate.
// They gain an addition only then, so they are no record of a version: each
// package carries the interfaces its own build measured.
const Baselines = "sdk/abi"

// contractFile names a role's descriptor, among the baselines and in a
// package's abi directory alike.
func contractFile(owner, mode string) string { return owner + "." + mode + ".json.gz" }

func baselines(owner string) []string {
	var paths []string
	for _, mode := range contracts {
		paths = append(paths, Baselines+"/"+contractFile(owner, mode))
	}
	return paths
}

// Compare the checkout's baseline with the interfaces produced by this
// role. A changed descriptor needs a semantic comparison: compiler versions
// can encode the same public contract differently. The role's digester is
// the one of tools.
func compare(ctx context.Context, env *task.Env, tools swiftTools, name, owner, report, directory string) error {
	var actions []task.Action
	for _, mode := range contracts {
		baseline := filepath.Join(env.Workspace, Baselines, contractFile(owner, mode))
		data, err := readContract(baseline)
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
		removed, err := removedModules(data, candidate)
		if err != nil {
			return fmt.Errorf("%s: %w", baseline, err)
		}
		if len(removed) > 0 {
			return fmt.Errorf("%s: removed public modules %s", baseline, strings.Join(removed, ", "))
		}
		old := filepath.Join(directory, mode+".json")
		if err := os.WriteFile(old, data, 0600); err != nil {
			return err
		}
		digester := tools.command("swift-api-digester", directory, diagnosticArgs(mode, old, current)...)
		actions = append(actions, task.Action{Name: name + "." + mode, Command: digester})
	}
	if len(actions) == 0 {
		return nil
	}
	return env.Execute(ctx, actions)
}

// breakage is a digester's line for a change that breaks a client. It
// reports an addition too, as a warning.
var breakage = regexp.MustCompile(`(?m)^.*: error: (?:API|ABI) breakage: (.*) \[#api-digester-breaking-change\]$`)

// Breaks lists what a package breaks of an earlier one, in words a client's
// author reads. Each is an unpacked package whose abi directory holds every
// role's interfaces, and digester is a swift-api-digester, which compares
// the descriptors of any role. A break of one role alone names it.
func Breaks(ctx context.Context, digester, previous, candidate string) ([]string, error) {
	scratch, err := os.MkdirTemp("", "sdk-breaks-")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(scratch)
	descriptors, err := filepath.Glob(filepath.Join(previous, "abi", "*.json.gz"))
	if err != nil {
		return nil, err
	}
	if len(descriptors) == 0 {
		return nil, fmt.Errorf("%s records no interfaces", previous)
	}
	owners, breaks := map[string]bool{}, map[string]map[string]bool{}
	for _, descriptor := range descriptors {
		file := filepath.Base(descriptor)
		owner, mode, ok := strings.Cut(strings.TrimSuffix(file, ".json.gz"), ".")
		if !ok || !slices.Contains(contracts, mode) {
			return nil, fmt.Errorf("%s names no role's API or ABI", descriptor)
		}
		owners[owner] = true
		found, err := contractBreaks(ctx, digester, mode, descriptor, filepath.Join(candidate, "abi", file), scratch)
		if err != nil {
			return nil, fmt.Errorf("compare %s: %w", file, err)
		}
		for _, text := range found {
			if breaks[text] == nil {
				breaks[text] = map[string]bool{}
			}
			breaks[text][owner] = true
		}
	}
	var list []string
	for _, text := range slices.Sorted(maps.Keys(breaks)) {
		if len(breaks[text]) < len(owners) {
			text += " on " + strings.Join(slices.Sorted(maps.Keys(breaks[text])), " and ")
		}
		list = append(list, text)
	}
	return list, nil
}

func contractBreaks(ctx context.Context, digester, mode, previous, candidate, scratch string) ([]string, error) {
	before, err := readContract(previous)
	if err != nil {
		return nil, err
	}
	after, err := readContract(candidate)
	if errors.Is(err, os.ErrNotExist) {
		return []string{"the platform is no longer supported"}, nil
	}
	if err != nil || bytes.Equal(before, after) {
		return nil, err
	}
	removed, err := removedModules(before, after)
	if err != nil {
		return nil, err
	}
	var breaks []string
	for _, module := range removed {
		breaks = append(breaks, "module "+module+" has been removed")
	}
	old, current := filepath.Join(scratch, "previous.json"), filepath.Join(scratch, "candidate.json")
	if err := errors.Join(os.WriteFile(old, before, 0600), os.WriteFile(current, after, 0600)); err != nil {
		return nil, err
	}
	command := exec.CommandContext(ctx, digester, diagnosticArgs(mode, old, current)...)
	command.Dir = scratch
	output, err := command.CombinedOutput()
	diagnosed := breakage.FindAllSubmatch(output, -1)
	for _, line := range diagnosed {
		breaks = append(breaks, string(line[1]))
	}
	// The digester fails when it reports a break. Any other failure leaves
	// the comparison unmade, and so does a report it does not fail for.
	if (err != nil) != (len(diagnosed) > 0) {
		return nil, fmt.Errorf("%s ended with %v after %d breaks: %s", digester, err, len(diagnosed), output)
	}
	return breaks, nil
}

func readContract(path string) ([]byte, error) {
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
func removedModules(old, current []byte) ([]string, error) {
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
		return nil, err
	}
	after, err := importers(current)
	if err != nil {
		return nil, err
	}
	var removed []string
	for _, name := range slices.Sorted(maps.Keys(before)) {
		if !after[name] {
			removed = append(removed, name)
		}
	}
	return removed, nil
}
