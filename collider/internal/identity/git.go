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

// snapshot holds each selection of sources read through one context.
type snapshot struct {
	mu      sync.Mutex
	entries map[string]*selection
}

type selection struct {
	once    sync.Once
	sources []Source
	err     error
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
	return context.WithValue(ctx, snapshotKey{}, &snapshot{entries: map[string]*selection{}})
}

// GitSources returns the effective sources selected by literal repository paths.
// A gitlink is a pinned input. Recipes that read submodule worktree bytes query
// that worktree separately and prefix its returned paths.
func GitSources(ctx context.Context, root string, paths []string) ([]Source, error) {
	held, ok := ctx.Value(snapshotKey{}).(*snapshot)
	if !ok {
		return gitSources(ctx, root, paths)
	}
	name := root + "\x00" + strings.Join(paths, "\x00")
	held.mu.Lock()
	selected := held.entries[name]
	if selected == nil {
		selected = new(selection)
		held.entries[name] = selected
	}
	held.mu.Unlock()
	selected.once.Do(func() { selected.sources, selected.err = gitSources(ctx, root, paths) })
	return slices.Clone(selected.sources), selected.err
}

func gitSources(ctx context.Context, root string, paths []string) ([]Source, error) {
	if len(paths) == 0 {
		return nil, nil
	}
	for _, path := range paths {
		if !filepath.IsLocal(path) {
			return nil, fmt.Errorf("source path must be checkout-relative: %q", path)
		}
	}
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
		if !ok || len(fields) != 3 || fields[2] != "0" {
			return nil, fmt.Errorf("unmerged or invalid Git entry for %q", path)
		}
		sources[path] = Source{Path: path, Mode: fields[0], Object: fields[1]}
	}
	for path := range records(append(changed, untracked...)) {
		if sources[path].Mode == "160000" {
			continue
		}
		source, err := workingSource(ctx, root, path, sources[path].Mode)
		if errors.Is(err, os.ErrNotExist) {
			delete(sources, path)
			continue
		}
		if err != nil {
			return nil, fmt.Errorf("read source %q: %w", path, err)
		}
		sources[path] = source
	}
	result := make([]Source, 0, len(sources))
	for _, source := range sources {
		result = append(result, source)
	}
	slices.SortFunc(result, func(left, right Source) int {
		return strings.Compare(left.Path, right.Path)
	})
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
