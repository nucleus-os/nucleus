package compile

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Exposure has a plan check what a public framework's interface exposes before
// its commands run, and write the modules the interface imports as the output
// "record". It judges an interface that a compile already wrote.
type Exposure struct {
	Module string `json:"module"`
	// Interfaces are the public frameworks the check may load, Module's own
	// among them. The public interface of each, and nothing else its slot
	// holds, is staged in the task's directory To.
	Interfaces []Import `json:"interfaces"`
	To         string   `json:"to"`
	// Implementation are the modules on the framework's search paths that are
	// not public, which its interface must not import.
	Implementation []string `json:"implementation,omitempty"`
}

// expose stages the interfaces of the plan's exposure and returns the file that
// records what its framework's imports.
func (in *Inputs) expose(ctx context.Context, env *task.Env) (string, error) {
	exposure := in.plan.Exposure
	interfaces := filepath.Join(in.directory, filepath.FromSlash(exposure.To))
	if err := os.Mkdir(interfaces, 0755); err != nil {
		return "", err
	}
	for _, held := range exposure.Interfaces {
		found, err := env.Fetch(ctx, held.Producer, held.Slot)
		if err != nil {
			return "", err
		}
		// A client outside the checkout has no binary, private or package
		// module beside the interface.
		whole := filepath.Join(in.directory, "interface-"+held.Module)
		if err := archive.Extract(found, whole); err != nil {
			return "", err
		}
		file := held.Module + ".swiftinterface"
		if err := os.Rename(filepath.Join(whole, file), filepath.Join(interfaces, file)); err != nil {
			return "", err
		}
	}
	imported, err := exposure.check(filepath.Join(interfaces, exposure.Module+".swiftinterface"))
	if err != nil {
		return "", err
	}
	record, err := json.Marshal(struct {
		Imports []string `json:"imports"`
	}{imported})
	if err != nil {
		return "", err
	}
	output := filepath.Join(in.directory, "record.json")
	return output, os.WriteFile(output, record, 0644)
}

// check fails a public framework whose public interface, at path, imports an
// implementation module, naming both: that module would become part of
// Bitmeadow's ABI by accident. It returns the modules the interface imports.
func (exposure Exposure) check(path string) ([]string, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var imported, leaked []string
	for line := range strings.Lines(string(data)) {
		fields := strings.Fields(line)
		index := slices.Index(fields, "import")
		if index < 0 || index+1 >= len(fields) || strings.HasPrefix(fields[0], "//") {
			continue
		}
		name, _, _ := strings.Cut(fields[index+1], ".")
		if !slices.Contains(imported, name) {
			imported = append(imported, name)
		}
		if slices.Contains(exposure.Implementation, name) && !slices.Contains(leaked, name) {
			leaked = append(leaked, name)
		}
	}
	if len(leaked) > 0 {
		return nil, fmt.Errorf("public framework %s's interface imports implementation modules %s; import them with internal import, or make what exposes them non-public",
			exposure.Module, strings.Join(leaked, ", "))
	}
	slices.Sort(imported)
	return imported, nil
}
