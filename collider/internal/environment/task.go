package environment

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/environment"

// Task assembles one declared tree from its pinned packages. Its key is the
// tree's declaration and the digests of those packages, so the archive's
// address and the trees beneath it, which only chose the packages, enter no
// key.
func Task(name, tree string) task.Task {
	read := func(workspace string) (Declaration, Tree, []Pin, error) {
		declaration, lock, err := Load(workspace)
		if err != nil {
			return Declaration{}, Tree{}, nil, err
		}
		declared, ok := declaration.Trees[tree]
		if !ok {
			return Declaration{}, Tree{}, nil, fmt.Errorf("%s declares no tree %q", DeclarationFile, tree)
		}
		return declaration, declared, lock.Trees[tree], nil
	}
	return task.Task{
		Name: name, Role: role.Linux, Recipe: recipe, Outputs: []string{"tree"},
		Inputs: func(_ context.Context, env *task.Env) (identity.Inputs, error) {
			_, declared, pins, err := read(env.Workspace)
			if err != nil {
				return identity.Inputs{}, err
			}
			generated, err := json.Marshal(struct {
				Links map[string]string `json:"links"`
				Files map[string]string `json:"files"`
			}{declared.Links, declared.Files})
			if err != nil {
				return identity.Inputs{}, err
			}
			arguments := []string{string(generated)}
			for _, pin := range pins {
				arguments = append(arguments, pin.Name+" "+pin.Version+" "+pin.SHA256)
			}
			return identity.Inputs{Arguments: arguments}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			declaration, declared, pins, err := read(env.Workspace)
			if err != nil {
				return nil, err
			}
			archives, release, err := declaration.Fetch(ctx, Network{}, pins)
			if err != nil {
				return nil, err
			}
			defer release()
			root := filepath.Join(directory, "root")
			if err := declared.Assemble(pins, archives, root); err != nil {
				return nil, fmt.Errorf("assemble the %s tree: %w", tree, err)
			}
			output := filepath.Join(directory, "tree.tar")
			return map[string]string{"tree": output}, archive.Write(root, output)
		},
	}
}

// upstream is one archive the toolchain inputs pin: upstream's own build,
// named by address and digest, and where its one directory's contents go
// in the tree they make. Files are written beside those contents: what
// upstream's installer generates when it unpacks the archive, such as the
// description an Android SDK component is found by.
type upstream struct {
	URL    string            `json:"url"`
	SHA256 string            `json:"sha256"`
	Path   string            `json:"path"`
	Files  map[string]string `json:"files"`
}

// Archives unpacks pinned upstream archives as a tree of their own, which
// a root mounts at one path: the Swift toolchain, the Android NDK, an
// Android SDK of the pinned platform and build tools, Gradle. Each pin
// names an entry of the toolchain inputs. The tree is each archive's one
// directory at the path its entry gives with the entry's files beside its
// contents, and holds must name a file in it. Its key is the archives'
// digests, their places and those files, never the archives' addresses.
func Archives(name, holds string, pins ...string) task.Task {
	read := func(workspace string) ([]upstream, error) {
		data, err := os.ReadFile(filepath.Join(workspace, role.ToolchainInputs))
		if err != nil {
			return nil, err
		}
		var entries map[string]json.RawMessage
		if err := json.Unmarshal(data, &entries); err != nil {
			return nil, fmt.Errorf("read %s: %w", role.ToolchainInputs, err)
		}
		var archives []upstream
		for _, pin := range pins {
			var entry upstream
			if raw, ok := entries[pin]; ok {
				if err := json.Unmarshal(raw, &entry); err != nil {
					return nil, fmt.Errorf("read %s: %s: %w", role.ToolchainInputs, pin, err)
				}
			}
			if entry.URL == "" || len(entry.SHA256) != 64 || (entry.Path != "" && !filepath.IsLocal(entry.Path)) {
				return nil, fmt.Errorf("%s must pin %s by URL and SHA-256, at a path inside its tree", role.ToolchainInputs, pin)
			}
			for file := range entry.Files {
				if !filepath.IsLocal(file) {
					return nil, fmt.Errorf("%s gives %s a file outside its archive's directory: %s", role.ToolchainInputs, pin, file)
				}
			}
			archives = append(archives, entry)
		}
		return archives, nil
	}
	return task.Task{
		Name: name, Role: role.Linux, Recipe: recipe, Outputs: []string{"tree"},
		Inputs: func(_ context.Context, env *task.Env) (identity.Inputs, error) {
			archives, err := read(env.Workspace)
			arguments := []string{holds}
			for _, entry := range archives {
				arguments = append(arguments, entry.SHA256+" "+entry.Path)
				for _, file := range slices.Sorted(maps.Keys(entry.Files)) {
					arguments = append(arguments, filepath.Join(entry.Path, file)+"\n"+entry.Files[file])
				}
			}
			return identity.Inputs{Arguments: arguments}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			archives, err := read(env.Workspace)
			if err != nil {
				return nil, err
			}
			root := filepath.Join(directory, "root")
			for index, entry := range archives {
				fetched, err := acquire.Fetch(ctx, entry.URL, entry.SHA256)
				if err != nil {
					return nil, fmt.Errorf("acquire %s: %w", pins[index], err)
				}
				unpacked := filepath.Join(directory, fmt.Sprintf("unpacked-%d", index))
				if strings.HasSuffix(entry.URL, ".zip") {
					err = unzip(fetched.Path, unpacked)
				} else {
					err = archive.Extract(fetched.Path, unpacked)
				}
				fetched.Release()
				if err != nil {
					return nil, fmt.Errorf("unpack %s: %w", pins[index], err)
				}
				// An upstream archive holds one directory named for its release.
				entries, err := os.ReadDir(unpacked)
				if err != nil {
					return nil, err
				}
				if len(entries) != 1 || !entries[0].IsDir() {
					return nil, fmt.Errorf("the %s archive holds %d entries, not its one directory", pins[index], len(entries))
				}
				destination := filepath.Join(root, entry.Path)
				if err := os.MkdirAll(filepath.Dir(destination), 0755); err != nil {
					return nil, err
				}
				if err := os.Rename(filepath.Join(unpacked, entries[0].Name()), destination); err != nil {
					return nil, fmt.Errorf("place %s: %w", pins[index], err)
				}
				for _, file := range slices.Sorted(maps.Keys(entry.Files)) {
					path := filepath.Join(destination, file)
					if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
						return nil, err
					}
					// A file the archive holds is upstream's, and a
					// declaration never replaces it.
					generated, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0644)
					if err != nil {
						return nil, fmt.Errorf("write %s into %s: %w", file, pins[index], err)
					}
					_, err = generated.WriteString(entry.Files[file])
					if err := errors.Join(err, generated.Close()); err != nil {
						return nil, fmt.Errorf("write %s into %s: %w", file, pins[index], err)
					}
				}
			}
			if _, err := os.Stat(filepath.Join(root, holds)); err != nil {
				return nil, fmt.Errorf("the %s tree holds no %s: %w", name, holds, err)
			}
			output := filepath.Join(directory, "tree.tar")
			return map[string]string{"tree": output}, archive.Write(root, output)
		},
	}
}
