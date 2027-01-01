// Package explain says why a task's key changed: it compares two canonical
// descriptions of the task's inputs and follows each changed producer output
// to the producer's own changed inputs, down to the sources, arguments,
// tools, and recipe files that changed first.
//
// A checkout remembers each task's last accepted identity under
// .bitmeadow/identity, so a plan can explain a miss against it. The memory is
// evidence about earlier runs, never an input to one: deleting it only loses
// explanations.
package explain

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/trace"
)

// Record is one task's identity in one resolution: its key, the canonical
// inputs the key hashes, the producer outputs those inputs consumed, and
// how the resolution satisfied it. A plan's result is a Record.
type Record struct {
	Task   string          `json:"task"`
	Key    string          `json:"key"`
	Inputs json.RawMessage `json:"inputs,omitempty"`
	Reads  []trace.Read    `json:"reads,omitempty"`
	State  string          `json:"state,omitempty"`
	Miss   string          `json:"miss,omitempty"`
	Cause  string          `json:"cause,omitempty"`
}

// The kinds of change.
const (
	KindRecipe   = "recipe"
	KindSource   = "source"
	KindArgument = "argument"
	KindTool     = "tool"
	KindOutput   = "output"
	KindRole     = "role"
	KindConsumed = "consumed"
)

// Change is one input that differs between two descriptions of a task.
type Change struct {
	Kind string `json:"kind"`
	// Name is the source's path, the tool, the argument's position and
	// field, or the consumed output's label.
	Name   string `json:"name"`
	Before string `json:"before,omitempty"`
	After  string `json:"after,omitempty"`
	// Producer is the task whose output a consumed change read, and Causes
	// what changed in that producer. Repeated marks a producer explained
	// earlier in the same explanation.
	Producer string   `json:"producer,omitempty"`
	Causes   []Change `json:"causes,omitempty"`
	Repeated bool     `json:"repeated,omitempty"`
}

// Explanation is why one task's key differs between two resolutions.
type Explanation struct {
	Task   string `json:"task"`
	Before string `json:"before,omitempty"`
	After  string `json:"after,omitempty"`
	// Verdict is unchanged, changed, added (no earlier description), or
	// removed (no later one).
	Verdict string   `json:"verdict"`
	Changes []Change `json:"changes,omitempty"`
	// Outcome says how two resolutions of one key differed in what they
	// retrieved, when they did.
	Outcome string `json:"outcome,omitempty"`
}

// Set is the records of one resolution by task.
type Set map[string]Record

// Compare explains task between two resolutions, following changed
// producer outputs through both.
func Compare(task string, before, after Set) Explanation {
	old, hadOld := before[task]
	current, hasNew := after[task]
	explanation := Explanation{Task: task, Before: old.Key, After: current.Key}
	switch {
	case !hadOld && !hasNew:
		explanation.Verdict = "unknown"
	case !hadOld:
		explanation.Verdict = "added"
	case !hasNew:
		explanation.Verdict = "removed"
	case old.Key == current.Key:
		explanation.Verdict = "unchanged"
		explanation.Outcome = outcome(old, current)
	default:
		explanation.Verdict = "changed"
		explanation.Changes = diff(old, current, before, after, map[string]bool{task: true})
	}
	return explanation
}

// outcome explains two resolutions of one key that retrieved differently.
func outcome(before, after Record) string {
	if before.State == after.State || before.State == "" || after.State == "" {
		return ""
	}
	describe := func(record Record) string {
		text := record.State
		if record.Cause != "" {
			text += " (" + record.Cause + ")"
		} else if record.Miss != "" {
			text += " (" + record.Miss + " on the store)"
		}
		return text
	}
	return fmt.Sprintf("the key is the same; it was %s and is now %s", describe(before), describe(after))
}

// First explains task's key against the one description before it, without
// following producers: what a plan shows beside a miss.
func First(before, after Record) []Change {
	return diff(before, after, nil, nil, map[string]bool{})
}

func diff(before, after Record, old, current Set, visited map[string]bool) []Change {
	var a, b identity.Inputs
	if json.Unmarshal(before.Inputs, &a) != nil || json.Unmarshal(after.Inputs, &b) != nil {
		return nil
	}
	var changes []Change
	if a.Role != b.Role {
		changes = append(changes, Change{Kind: KindRole, Name: "role", Before: a.Role, After: b.Role})
	}
	// Recipe files and sources, each by path.
	sources := map[string][2]identity.Source{}
	for _, source := range a.Sources {
		sources[source.Path] = [2]identity.Source{source, {}}
	}
	for _, source := range b.Sources {
		pair := sources[source.Path]
		pair[1] = source
		sources[source.Path] = pair
	}
	for _, path := range sortedKeys(sources) {
		pair := sources[path]
		if pair[0] == pair[1] {
			continue
		}
		// A recipe is Collider's Go code and the sums that pin its modules.
		// What else Collider holds, such as the toolchain's pkg-config
		// definitions, is a source of the tasks that read it.
		kind := KindSource
		if strings.HasPrefix(path, "collider/") && (strings.HasSuffix(path, ".go") || path == "collider/go.sum") {
			kind = KindRecipe
		}
		change := Change{Kind: kind, Name: path, Before: pair[0].Object, After: pair[1].Object}
		if pair[0].Object == pair[1].Object {
			change.Before, change.After = "mode "+pair[0].Mode, "mode "+pair[1].Mode
		}
		changes = append(changes, change)
	}
	for i := range max(len(a.Arguments), len(b.Arguments)) {
		var left, right string
		if i < len(a.Arguments) {
			left = a.Arguments[i]
		}
		if i < len(b.Arguments) {
			right = b.Arguments[i]
		}
		if left != right {
			changes = append(changes, arguments(i, left, right)...)
		}
	}
	if !slices.Equal(a.Outputs, b.Outputs) {
		changes = append(changes, Change{Kind: KindOutput, Name: "outputs", Before: strings.Join(a.Outputs, " "), After: strings.Join(b.Outputs, " ")})
	}
	for _, name := range union(a.Tools, b.Tools) {
		if a.Tools[name] != b.Tools[name] {
			changes = append(changes, Change{Kind: KindTool, Name: name, Before: a.Tools[name], After: b.Tools[name]})
		}
	}
	for _, label := range union(a.Consumed, b.Consumed) {
		if a.Consumed[label] == b.Consumed[label] {
			continue
		}
		change := Change{Kind: KindConsumed, Name: label, Before: a.Consumed[label], After: b.Consumed[label]}
		// The read that supplied the digest names its producer.
		for _, reads := range [][]trace.Read{after.Reads, before.Reads} {
			for _, read := range reads {
				if change.Producer == "" && (read.Digest == b.Consumed[label] || read.Digest == a.Consumed[label]) && read.Digest != "" {
					change.Producer = read.Producer
				}
			}
		}
		if producer := change.Producer; producer != "" && old != nil && current != nil {
			was, hadOld := old[producer]
			is, hasNew := current[producer]
			switch {
			case visited[producer]:
				change.Repeated = true
			case hadOld && hasNew && was.Key != is.Key:
				visited[producer] = true
				change.Causes = diff(was, is, old, current, visited)
			}
		}
		changes = append(changes, change)
	}
	return changes
}

// arguments compares one argument. What JSON it holds differs by the innermost
// values that do, so a compile's plan names the command and the flags that
// changed.
func arguments(position int, before, after string) []Change {
	name := fmt.Sprintf("arguments[%d]", position)
	if !structured(before) || !structured(after) {
		return []Change{{Kind: KindArgument, Name: name, Before: shorten(before), After: shorten(after)}}
	}
	return values(name, json.RawMessage(before), json.RawMessage(after))
}

func structured(value string) bool {
	return (strings.HasPrefix(value, "{") || strings.HasPrefix(value, "[")) && json.Valid([]byte(value))
}

func values(name string, before, after json.RawMessage) []Change {
	if bytes.Equal(before, after) {
		return nil
	}
	var was, is map[string]json.RawMessage
	if json.Unmarshal(before, &was) == nil && json.Unmarshal(after, &is) == nil && was != nil && is != nil {
		var changes []Change
		for _, field := range union(was, is) {
			changes = append(changes, values(name+"."+field, was[field], is[field])...)
		}
		return changes
	}
	whole := []Change{{Kind: KindArgument, Name: name, Before: shorten(string(before)), After: shorten(string(after))}}
	var left, right []json.RawMessage
	if json.Unmarshal(before, &left) != nil || json.Unmarshal(after, &right) != nil {
		return whole
	}
	// What the lists share at each end is not the difference.
	for len(left) > 0 && len(right) > 0 && bytes.Equal(left[0], right[0]) {
		left, right = left[1:], right[1:]
	}
	for len(left) > 0 && len(right) > 0 && bytes.Equal(left[len(left)-1], right[len(right)-1]) {
		left, right = left[:len(left)-1], right[:len(right)-1]
	}
	if len(left) == 1 && len(right) == 1 {
		if label := named(left[0]); label != "" && label == named(right[0]) {
			return values(name+"."+label, left[0], right[0])
		}
	}
	joined := func(items []json.RawMessage) string {
		var parts []string
		for _, item := range items {
			parts = append(parts, string(item))
		}
		return shorten(strings.Join(parts, " "))
	}
	return []Change{{Kind: KindArgument, Name: name, Before: joined(left), After: joined(right)}}
}

// named is the name an entry of a list gives itself.
func named(entry json.RawMessage) string {
	var labeled struct {
		Name string `json:"name"`
	}
	if json.Unmarshal(entry, &labeled) != nil {
		return ""
	}
	return labeled.Name
}

func shorten(value string) string {
	const limit = 160
	if len(value) > limit {
		return value[:limit] + "…"
	}
	return value
}

func union[V any](a, b map[string]V) []string {
	names := map[string]bool{}
	for name := range a {
		names[name] = true
	}
	for name := range b {
		names[name] = true
	}
	return sortedKeys(names)
}

func sortedKeys[V any](values map[string]V) []string {
	keys := make([]string, 0, len(values))
	for key := range values {
		keys = append(keys, key)
	}
	slices.Sort(keys)
	return keys
}

// Leaves are the first changed inputs on every causal path: the changes
// that are not themselves explained by a producer's changes.
func Leaves(changes []Change) []Change {
	var leaves []Change
	for _, change := range changes {
		if len(change.Causes) > 0 {
			leaves = append(leaves, Leaves(change.Causes)...)
		} else if !change.Repeated {
			leaves = append(leaves, change)
		}
	}
	return leaves
}

// Describe is a change on one line.
func (change Change) Describe() string {
	short := func(value string) string {
		if value == "" {
			return "nothing"
		}
		if digest, ok := strings.CutPrefix(value, "sha256:"); ok && len(digest) > 12 {
			return digest[:12]
		}
		if len(value) == 40 && !strings.ContainsAny(value, " {[\"") {
			return value[:12]
		}
		return value
	}
	switch change.Kind {
	case KindSource, KindRecipe:
		switch {
		case change.Before == "":
			return fmt.Sprintf("%s %s added", change.Kind, change.Name)
		case change.After == "":
			return fmt.Sprintf("%s %s removed", change.Kind, change.Name)
		}
		return fmt.Sprintf("%s %s changed", change.Kind, change.Name)
	case KindConsumed:
		text := fmt.Sprintf("consumed %s: %s → %s", change.Name, short(change.Before), short(change.After))
		if change.Producer != "" && change.Producer != change.Name {
			text += " (" + change.Producer + ")"
		}
		if change.Repeated {
			text += ", explained above"
		}
		return text
	}
	return fmt.Sprintf("%s %s: %s → %s", change.Kind, change.Name, short(change.Before), short(change.After))
}

// Write prints the explanation for a person: every changed input, each
// consumed output followed by what changed in its producer.
func (explanation Explanation) Write(output io.Writer) error {
	key := func(value string) string {
		if len(value) > 12 {
			return value[:12]
		}
		return value
	}
	var text strings.Builder
	switch explanation.Verdict {
	case "unchanged":
		fmt.Fprintf(&text, "%s: key %s is unchanged\n", explanation.Task, key(explanation.After))
		if explanation.Outcome != "" {
			fmt.Fprintf(&text, "  %s\n", explanation.Outcome)
		}
	case "added":
		fmt.Fprintf(&text, "%s: key %s has no earlier description to compare\n", explanation.Task, key(explanation.After))
	case "removed":
		fmt.Fprintf(&text, "%s: key %s has no later description to compare\n", explanation.Task, key(explanation.Before))
	case "unknown":
		fmt.Fprintf(&text, "%s: neither resolution describes it\n", explanation.Task)
	default:
		fmt.Fprintf(&text, "%s: key %s → %s\n", explanation.Task, key(explanation.Before), key(explanation.After))
		var write func(changes []Change, indent string)
		write = func(changes []Change, indent string) {
			for _, change := range changes {
				fmt.Fprintf(&text, "%s%s\n", indent, change.Describe())
				write(change.Causes, indent+"  ")
			}
		}
		write(explanation.Changes, "  ")
	}
	_, err := io.WriteString(output, text.String())
	return err
}

// directory is where a checkout remembers its tasks' identities.
func directory(workspace string) string { return filepath.Join(workspace, ".bitmeadow", "identity") }

// Remember keeps record as its task's last accepted identity in the
// checkout at workspace.
func Remember(workspace string, record Record) error {
	if record.Task == "" || !filepath.IsLocal(record.Task) || filepath.Base(record.Task) != record.Task {
		return fmt.Errorf("invalid task name %q", record.Task)
	}
	data, err := json.Marshal(record)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(directory(workspace), 0700); err != nil {
		return err
	}
	staging, err := os.CreateTemp(directory(workspace), ".identity-*")
	if err != nil {
		return err
	}
	defer os.Remove(staging.Name())
	_, err = staging.Write(data)
	if err := errors.Join(err, staging.Close()); err != nil {
		return err
	}
	return os.Rename(staging.Name(), filepath.Join(directory(workspace), record.Task+".json"))
}

// Recall returns the identity the checkout last accepted for task.
func Recall(workspace, task string) (Record, bool) {
	if !filepath.IsLocal(task) || filepath.Base(task) != task {
		return Record{}, false
	}
	data, err := os.ReadFile(filepath.Join(directory(workspace), task+".json"))
	if err != nil {
		return Record{}, false
	}
	var record Record
	if json.Unmarshal(data, &record) != nil || record.Task != task {
		return Record{}, false
	}
	return record, true
}

// Remembered is every identity the checkout remembers.
func Remembered(workspace string) (Set, error) {
	entries, err := os.ReadDir(directory(workspace))
	if errors.Is(err, os.ErrNotExist) {
		return Set{}, nil
	}
	if err != nil {
		return nil, err
	}
	set := Set{}
	for _, entry := range entries {
		if name, ok := strings.CutSuffix(entry.Name(), ".json"); ok && !strings.HasPrefix(name, ".") {
			if record, found := Recall(workspace, name); found {
				set[name] = record
			}
		}
	}
	return set, nil
}

// Forget drops the remembered identity of every task stale names, which
// bounds the memory by the tasks the checkout declares.
func Forget(workspace string, stale func(task string) bool) error {
	entries, err := os.ReadDir(directory(workspace))
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	for _, entry := range entries {
		if name, ok := strings.CutSuffix(entry.Name(), ".json"); ok && stale(name) {
			if err := os.Remove(filepath.Join(directory(workspace), entry.Name())); err != nil && !errors.Is(err, os.ErrNotExist) {
				return err
			}
		}
	}
	return nil
}

// NewSet indexes records by task.
func NewSet(records []Record) Set {
	set := make(Set, len(records))
	for _, record := range records {
		set[record.Task] = record
	}
	return set
}
