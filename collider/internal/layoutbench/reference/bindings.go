package reference

import (
	"bytes"
	"context"
	"crypto/sha256"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// NitroUI 0.6.1 publishes exactly these host compilers for its Hermes
// gitlink. The final component identifies the upstream compiler build.
const hermes = "0.0.0-g563b73fc868409b3b59ca77278b9fad963e507aa.bd8fa4c217e528a82"
const lock = "2f85b665f0c7f517840e0d29dbf5c1ac1e404c4f82f3753b01e4d27d09f633e3"
const generator = "integration-tests/layout/upstream/bindings.ts"

// Bindings regenerates the ABI without installing the monorepo or
// executing package lifecycle scripts. No generated unit ships in the SDK.
func Bindings(owner string) task.Task {
	name := "layout-reference.bindings." + owner
	host, digest := "darwin-arm64", "4ec23cfe1c99de20ae10b54393e107abb301a7de336fc04406c977f33afae4b9"
	clang := "/usr/bin/clang"
	if owner == role.Linux {
		host, digest = "linux-x64", "e3ea901bacfa551a6efa94cd9ef189385bdea728c034b6655049bc3a0be4edbd"
		clang = "/usr/bin/clang-21"
	}
	return referenceTask(task.Task{
		Name: name, Role: owner, Configuration: "release", Outputs: []string{"tree"},
		Recipe: identity.Module + "/internal/layoutbench/reference",
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{generator})
			if err != nil {
				return identity.Inputs{}, err
			}
			revision, err := exec.CommandContext(ctx, "bun", "--revision").Output()
			if err != nil {
				return identity.Inputs{}, fmt.Errorf("layout generation needs Bun: %w", err)
			}
			return identity.Inputs{Sources: sources, Arguments: []string{nitro, lock, hermes, digest, clang},
				Tools: map[string]string{"bun": strings.TrimSpace(string(revision))}}, nil
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			root := filepath.Join(dir, "nitro")
			if err := acquire.ExportCommit(ctx, "https://github.com/margelo/nitro-ui.git", nitro, root); err != nil {
				return nil, err
			}
			data, err := os.ReadFile(filepath.Join(root, "bun.lock"))
			if err != nil {
				return nil, err
			}
			if fmt.Sprintf("%x", sha256.Sum256(data)) != lock {
				return nil, fmt.Errorf("unexpected NitroUI lockfile")
			}
			pkg := "nitro-hermes-" + host
			tarball := filepath.Join(dir, "compilers.tgz")
			if err := acquire.Download(ctx, "https://registry.npmjs.org/"+pkg+"/-/"+pkg+"-"+hermes+".tgz", digest, tarball); err != nil {
				return nil, err
			}
			bun, err := exec.LookPath("bun")
			if err != nil {
				return nil, err
			}
			sandbox, err := referenceRoot(ctx, env, owner, dir, bun, filepath.Join(env.Workspace, generator))
			if err != nil {
				return nil, err
			}
			packages := filepath.Join(root, "packages")
			var actions []task.Action
			step := func(id, tool string, args ...string) {
				cmd := process.Command{Path: tool, Args: args, Dir: dir, Root: sandbox, Isolated: owner == role.Linux,
					Env: []string{"HOME=" + dir, "PATH=/usr/bin:/bin", "LC_ALL=C", "BUN_INSTALL_AUTO=disable"}}
				if dev := os.Getenv("DEVELOPER_DIR"); dev != "" {
					cmd.Env = append(cmd.Env, "DEVELOPER_DIR="+dev)
				}
				action := task.Action{Name: name + "." + id, Class: task.Generate, Command: cmd}
				if len(actions) > 0 {
					action.After = []string{actions[len(actions)-1].Name}
				}
				actions = append(actions, action)
			}
			step("extract", "/usr/bin/tar", "-xzf", tarball, "package/bin/hermesc", "package/bin/shermes")
			step("generate", bun, "--no-install", filepath.Join(env.Workspace, generator), packages, clang)
			step("bytecode", filepath.Join(dir, "package/bin/hermesc"), "-version")
			step("compile", filepath.Join(dir, "package/bin/shermes"), "-typed", "-parse-flow", "-O", "-g0", "-emit-c", "-exported-unit=nitroLayout", "-o", "Generated/nitroLayout.c", "Generated/native.ts")
			if err := env.Execute(ctx, actions); err != nil {
				return nil, err
			}
			generated := filepath.Join(dir, "Generated")
			for _, file := range []string{"api.d.ts", "native.d.ts", "native.ts", "ffigen_nitroLayout_adapters.h", "nitroLayout.c"} {
				want, err := os.ReadFile(filepath.Join(packages, "nitro-ui-layout/Generated", file))
				if err != nil {
					return nil, err
				}
				got, err := os.ReadFile(filepath.Join(generated, file))
				if err != nil {
					return nil, err
				}
				if !bytes.Equal(got, want) {
					return nil, fmt.Errorf("regenerated %s differs from NitroUI %s: %x, want %x", file, nitro, sha256.Sum256(got), sha256.Sum256(want))
				}
			}
			path := filepath.Join(dir, "bindings.tar")
			return map[string]string{"tree": path}, archive.Write(generated, path)
		},
	})
}
