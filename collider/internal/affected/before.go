package affected

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
)

// Edit is a path whose content in the checkout differs from the base's.
type Edit struct {
	Path string
	// Before is what the base holds there; its Object is empty when the
	// base holds nothing.
	Before identity.Source
	// Removed says the checkout holds nothing there.
	Removed bool
}

// The modes Git gives a path that holds nothing, and a submodule.
const (
	absent  = "000000"
	gitlink = "160000"
)

// Edits returns the commit the checkout's work began from, its merge base
// with since, and every path that differs from it, committed or not.
func Edits(ctx context.Context, workspace, since string) (string, []Edit, error) {
	output, err := git(ctx, workspace, "merge-base", "HEAD", since)
	if err != nil {
		return "", nil, err
	}
	base := strings.TrimSpace(output)
	raw, err := git(ctx, workspace, "diff", "--raw", "-z", "--no-abbrev", "--no-renames", "--ignore-submodules=dirty", base)
	if err != nil {
		return "", nil, err
	}
	untracked, err := git(ctx, workspace, "ls-files", "--others", "--exclude-standard", "-z")
	if err != nil {
		return "", nil, err
	}
	var edits []Edit
	// Each entry is ":mode mode object object status", then its path.
	for entry := range slices.Chunk(split(raw), 2) {
		if len(entry) != 2 {
			return "", nil, fmt.Errorf("unexpected git diff entry %q", entry)
		}
		header, path := entry[0], entry[1]
		fields := strings.Fields(strings.TrimPrefix(header, ":"))
		if len(fields) != 5 {
			return "", nil, fmt.Errorf("unexpected git diff entry %q", header)
		}
		edit := Edit{Path: path, Removed: fields[1] == absent}
		if fields[0] != absent {
			edit.Before = identity.Source{Path: path, Mode: fields[0], Object: fields[2]}
		}
		edits = append(edits, edit)
	}
	for _, path := range split(untracked) {
		edits = append(edits, Edit{Path: path})
	}
	return base, edits, nil
}

func split(records string) []string {
	if records == "" {
		return nil
	}
	return strings.Split(strings.TrimSuffix(records, "\x00"), "\x00")
}

func git(ctx context.Context, workspace string, args ...string) (string, error) {
	command := exec.CommandContext(ctx, "git", args...)
	command.Dir = workspace
	var stderr bytes.Buffer
	command.Stderr = &stderr
	output, err := command.Output()
	if err != nil {
		return "", fmt.Errorf("git %s: %w: %s", args[0], err, strings.TrimSpace(stderr.String()))
	}
	return string(output), nil
}

func decode(canonical json.RawMessage) (identity.Inputs, error) {
	var inputs identity.Inputs
	err := json.Unmarshal(canonical, &inputs)
	return inputs, err
}

// Produced returns the digests of the outputs some store holds for a key, or
// none.
type Produced func(ctx context.Context, key string) (map[string]string, error)

// Compile is a task that compiles a first-party module.
type Compile struct {
	// Directory is the module's, which places the files a change removed.
	Directory string
	// Arguments are those of the task's key when its sources are sources: a
	// compile's name its sources and what they need.
	Arguments func(sources []identity.Source) ([]string, error)
}

// Contents opens files as they were before edits, by their path in the
// checkout.
func Contents(ctx context.Context, workspace string, edits []Edit) func(string) ([]byte, error) {
	before := map[string]string{}
	for _, edit := range edits {
		before[edit.Path] = edit.Before.Object
	}
	return func(name string) ([]byte, error) {
		object, edited := before[name]
		if !edited {
			return os.ReadFile(filepath.Join(workspace, filepath.FromSlash(name)))
		}
		contents, err := git(ctx, workspace, "cat-file", "blob", object)
		return []byte(contents), err
	}
}

// Before returns what each resolved task wrote before edits, by slot, without
// building it: a key hashes its inputs, so putting back the sources, the
// arguments they give and the consumed digests of the base gives the key of
// the base, and produced finds its outputs. compiles are by task. A task whose
// earlier outputs no store holds is absent from the answer, as is one that a
// change to Collider itself gave other arguments, or whose module the base
// lacked.
func Before(ctx context.Context, results []plan.Result, edits []Edit, compiles map[string]Compile, produced Produced) (map[string]map[string]string, error) {
	edited := map[string]Edit{}
	var submodules []string
	for _, edit := range edits {
		edited[edit.Path] = edit
		if edit.Before.Mode == gitlink {
			submodules = append(submodules, edit.Path)
		}
	}
	before := map[string]map[string]string{}
	for _, result := range results {
		inputs, err := decode(result.Inputs)
		if err != nil {
			return nil, fmt.Errorf("%s: %w", result.Task, err)
		}
		differs, known := false, true
		sources := inputs.Sources
		inputs.Sources = nil
		for _, source := range sources {
			// The checkout's history does not hold a submodule's files.
			for _, submodule := range submodules {
				known = known && !within(source.Path, submodule)
			}
			edit, ok := edited[source.Path]
			if !ok {
				inputs.Sources = append(inputs.Sources, source)
				continue
			}
			differs = true
			if edit.Before.Object != "" {
				inputs.Sources = append(inputs.Sources, edit.Before)
			}
		}
		if compile, ok := compiles[result.Task]; ok {
			for _, edit := range edits {
				if edit.Removed && within(edit.Path, compile.Directory) {
					differs, inputs.Sources = true, append(inputs.Sources, edit.Before)
				}
			}
			// A module the change adds had no compile.
			known = known && slices.ContainsFunc(inputs.Sources, func(source identity.Source) bool {
				return within(source.Path, compile.Directory)
			})
			if differs && known {
				if inputs.Arguments, err = compile.Arguments(inputs.Sources); err != nil {
					return nil, fmt.Errorf("find what %s was: %w", result.Task, err)
				}
			}
		}
		for _, read := range result.Reads {
			outputs, ok := before[read.Producer]
			if !ok {
				known = false
				break
			}
			if outputs[read.Slot] == read.Digest {
				continue
			}
			label := read.Producer + "." + read.Slot
			if _, ok := inputs.Consumed[label]; !ok {
				known = false
				break
			}
			differs, inputs.Consumed[label] = true, outputs[read.Slot]
		}
		if !known {
			continue
		}
		if !differs {
			before[result.Task] = result.Outputs
			continue
		}
		key, _, err := inputs.Key()
		if err != nil {
			return nil, err
		}
		outputs, err := produced(ctx, key)
		if err != nil {
			return nil, fmt.Errorf("look up what %s was: %w", result.Task, err)
		}
		if outputs != nil {
			before[result.Task] = outputs
		}
	}
	return before, nil
}

// Compare says what a change did to the module that the task of result
// compiles. A framework compile on macOS also writes the interface without
// what only names the compiler, as "contract".
func Compare(result plan.Result, before map[string]map[string]string) Effect {
	outputs, ok := before[result.Task]
	if !ok {
		return Effect{Interface: Unknown, Code: Unknown}
	}
	state := func(slot string) State {
		if outputs[slot] == result.Outputs[slot] {
			return Unchanged
		}
		return Changed
	}
	contract := "interface"
	if result.Outputs["contract"] != "" {
		contract = "contract"
	}
	return Effect{Interface: state(contract), Code: state("objects")}
}
