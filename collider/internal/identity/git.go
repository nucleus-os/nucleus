package identity

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"sync"
)

// snapshotKey carries a snapshot in a context.
type snapshotKey struct{}

// A dry resolution shares the three Git queries across all its selections.
type snapshot struct {
	roots sync.Map // checkout directory -> func() (*inventory, error)
}

type inventory struct {
	names []string
	index map[string]Source
	dirty map[string]func() (Source, error)
}

// WithSnapshot returns a context under which each selection of sources is
// read from the checkout once: every task of a resolution that executes
// nothing sees one state of the checkout, however many of them select the
// same paths. A resolution that executes reads each task's sources when the
// task resolves, just before it runs, so it takes no snapshot. A context
// that already carries a snapshot keeps it.
func WithSnapshot(ctx context.Context) context.Context {
	if _, ok := ctx.Value(snapshotKey{}).(*snapshot); ok {
		return ctx
	}
	return context.WithValue(ctx, snapshotKey{}, new(snapshot))
}

// GitSources returns the effective sources selected by literal repository paths.
// A gitlink is a pinned input. Recipes that read submodule worktree bytes query
// that worktree separately and prefix its returned paths.
func GitSources(ctx context.Context, root string, paths []string) ([]Source, error) {
	if len(paths) == 0 {
		return nil, nil
	}
	for _, path := range paths {
		if !filepath.IsLocal(path) || strings.ContainsRune(path, 0) {
			return nil, fmt.Errorf("source path must be checkout-relative: %q", path)
		}
	}
	if held, ok := ctx.Value(snapshotKey{}).(*snapshot); ok {
		load, _ := held.roots.LoadOrStore(root, sync.OnceValues(func() (*inventory, error) {
			return readInventory(ctx, root, []string{"."})
		}))
		tree, err := load.(func() (*inventory, error))()
		if err != nil {
			return nil, err
		}
		return tree.sources(tree.selectPaths(paths))
	}
	tree, err := readInventory(ctx, root, paths)
	if err != nil {
		return nil, err
	}
	return tree.sources(tree.names)
}

func readInventory(ctx context.Context, root string, paths []string) (*inventory, error) {
	index, err := git(ctx, root, nil, append([]string{"ls-files", "--stage", "-z", "--"}, paths...)...)
	if err != nil {
		return nil, err
	}
	changed, err := git(ctx, root, nil, append([]string{"diff-files", "--name-only", "--no-renames", "-z", "--"}, paths...)...)
	if err != nil {
		return nil, err
	}
	untracked, err := git(ctx, root, nil, append([]string{"ls-files", "--others", "--exclude-standard", "-z", "--"}, paths...)...)
	if err != nil {
		return nil, err
	}

	sources := make(map[string]Source)
	for entry := range records(index) {
		header, path, ok := strings.Cut(entry, "\t")
		fields := strings.Fields(header)
		if !ok || len(fields) != 3 {
			return nil, fmt.Errorf("unmerged or invalid Git entry for %q", path)
		}
		if fields[2] != "0" {
			// A conflict outside the selected paths does not affect this task.
			sources[path] = Source{}
			continue
		}
		sources[path] = Source{Path: path, Mode: fields[0], Object: fields[1]}
	}
	tree := &inventory{index: sources, dirty: make(map[string]func() (Source, error))}
	for path := range records(append(changed, untracked...)) {
		entry, tracked := sources[path]
		if entry.Mode == "160000" || tracked && entry.Path == "" {
			continue
		}
		// Only open working files a task selects. Overlapping selections
		// share the first observation, including a deletion or a read error.
		sources[path] = Source{Path: path}
		tree.dirty[path] = sync.OnceValues(func() (Source, error) {
			return workingSource(ctx, root, path, entry.Mode)
		})
	}
	for path := range sources {
		tree.names = append(tree.names, path)
	}
	slices.Sort(tree.names)
	return tree, nil
}

// A literal path selects itself and its descendants, never a sibling
// sharing the same prefix. Merge overlapping selections in Git path order.
func (tree *inventory) selectPaths(paths []string) []string {
	var names []string
	for _, path := range paths {
		name := filepath.ToSlash(filepath.Clean(path))
		if name == "." {
			return tree.names
		}
		if _, ok := tree.index[name]; ok {
			names = append(names, name)
		}
		prefix := name + "/"
		start, _ := slices.BinarySearch(tree.names, prefix)
		for _, child := range tree.names[start:] {
			if !strings.HasPrefix(child, prefix) {
				break
			}
			names = append(names, child)
		}
	}
	if len(paths) > 1 {
		slices.Sort(names)
		names = slices.Compact(names)
	}
	return names
}

func (tree *inventory) sources(names []string) ([]Source, error) {
	result := make([]Source, 0, len(names))
	for _, path := range names {
		entry := tree.index[path]
		if entry.Path == "" {
			return nil, fmt.Errorf("unmerged or invalid Git entry for %q", path)
		}
		read := tree.dirty[path]
		if read == nil {
			result = append(result, entry)
			continue
		}
		source, err := read()
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return nil, fmt.Errorf("read source %q: %w", path, err)
		}
		result = append(result, source)
	}
	return result, nil
}

// workingSource reads a source the index does not hold as it is. recorded is
// the mode the index gives it, if any.
func workingSource(ctx context.Context, root, path, recorded string) (Source, error) {
	location := filepath.Join(root, path)
	info, err := os.Lstat(location)
	if err != nil {
		return Source{}, err
	}
	source := Source{Path: path, Mode: "100644"}
	var object []byte
	switch {
	case info.Mode()&os.ModeSymlink != 0:
		target, err := os.Readlink(location)
		if err != nil {
			return Source{}, err
		}
		source.Mode = "120000"
		object, err = git(ctx, root, []byte(filepath.ToSlash(target)), "hash-object", "--stdin")
		if err != nil {
			return Source{}, err
		}
	case info.Mode().IsRegular():
		// Windows files have no executable bit, so there the index keeps it.
		if info.Mode()&0100 != 0 || runtime.GOOS == "windows" && recorded == "100755" {
			source.Mode = "100755"
		}
		object, err = git(ctx, root, nil, "hash-object", "--no-filters", "--", path)
		if err != nil {
			return Source{}, err
		}
	case info.IsDir():
		return Source{}, os.ErrNotExist
	default:
		return Source{}, fmt.Errorf("unsupported input mode %s", info.Mode())
	}
	source.Object = strings.TrimSpace(string(object))
	return source, nil
}

func git(ctx context.Context, root string, input []byte, args ...string) ([]byte, error) {
	cmd := exec.CommandContext(ctx, "git", append([]string{"--literal-pathspecs"}, args...)...)
	cmd.Dir = root
	cmd.Stdin = bytes.NewReader(input)
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	data, err := cmd.Output()
	if err != nil {
		return nil, fmt.Errorf("git %s: %w: %s", args[0], err, strings.TrimSpace(stderr.String()))
	}
	return data, nil
}

func records(data []byte) func(func(string) bool) {
	return func(yield func(string) bool) {
		reader := bufio.NewReader(bytes.NewReader(data))
		for {
			entry, err := reader.ReadString(0)
			if err != nil || !yield(entry[:len(entry)-1]) {
				return
			}
		}
	}
}
