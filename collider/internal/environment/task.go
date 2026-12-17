package environment

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"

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

// Swift unpacks the role's pinned Swift toolchain, upstream's build of it,
// as a tree of its own: its usr directory, which every root mounts at one
// path.
func Swift(name string) task.Task {
	read := func(workspace string) (url, sum string, err error) {
		var inputs struct {
			Toolchain struct {
				URL    string `json:"url"`
				SHA256 string `json:"sha256"`
			} `json:"linuxToolchain"`
		}
		data, err := os.ReadFile(filepath.Join(workspace, role.ToolchainInputs))
		if err == nil {
			err = json.Unmarshal(data, &inputs)
		}
		if err == nil && (inputs.Toolchain.URL == "" || len(inputs.Toolchain.SHA256) != 64) {
			err = fmt.Errorf("it must pin the Linux toolchain by URL and SHA-256")
		}
		if err != nil {
			return "", "", fmt.Errorf("read %s: %w", role.ToolchainInputs, err)
		}
		return inputs.Toolchain.URL, inputs.Toolchain.SHA256, nil
	}
	return task.Task{
		Name: name, Role: role.Linux, Recipe: recipe, Outputs: []string{"tree"},
		Inputs: func(_ context.Context, env *task.Env) (identity.Inputs, error) {
			_, sum, err := read(env.Workspace)
			return identity.Inputs{Arguments: []string{sum}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			url, sum, err := read(env.Workspace)
			if err != nil {
				return nil, err
			}
			fetched, err := acquire.Fetch(ctx, url, sum)
			if err != nil {
				return nil, fmt.Errorf("acquire the Swift toolchain: %w", err)
			}
			defer fetched.Release()
			unpacked := filepath.Join(directory, "unpacked")
			if err := archive.Extract(fetched.Path, unpacked); err != nil {
				return nil, fmt.Errorf("unpack the Swift toolchain: %w", err)
			}
			// The archive holds one directory named for the release.
			entries, err := os.ReadDir(unpacked)
			if err != nil {
				return nil, err
			}
			if len(entries) != 1 || !entries[0].IsDir() {
				return nil, fmt.Errorf("the Swift toolchain archive holds %d entries, not its one directory", len(entries))
			}
			root := filepath.Join(unpacked, entries[0].Name())
			if _, err := os.Stat(filepath.Join(root, "usr", "bin", "swiftc")); err != nil {
				return nil, fmt.Errorf("the Swift toolchain archive holds no usr/bin/swiftc: %w", err)
			}
			output := filepath.Join(directory, "tree.tar")
			return map[string]string{"tree": output}, archive.Write(root, output)
		},
	}
}
