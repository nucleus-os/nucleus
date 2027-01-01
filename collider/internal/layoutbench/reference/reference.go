// Package reference builds standalone layout controls for local measurements.
package reference

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// The two gitlinks belong to the same NitroUI checkout as the provider code.
const (
	nitro = "069a53a5bb62a13b3ad681419e7ad5a87550131a"
	lynx  = "b7eb5a809c0526bcfdca8c629848e01475f70ad9"
	yoga  = "0fd2a96ea46dd2898eeeb37583ccb5bc6cf819ae"
)

// Product builds one standalone engine without linking any SDK product.
func Product(owner, engine string) task.Task {
	return product(owner, engine, false)
}

// Adapter exports a synchronous callback API only for Linux view trials.
func Adapter(owner, engine string) task.Task {
	return product(owner, engine, true)
}

func product(owner, engine string, adapter bool) task.Task {
	name := "layout-reference." + engine + "." + owner
	if adapter {
		name = "layout-reference.adapter." + engine + "." + owner
	}
	source := "integration-tests/layout/providers"
	extra := []string{"cmake", "ninja"}
	if engine == "taffy" {
		source = "integration-tests/layout/taffy"
		extra = []string{"rustc", "cargo"}
	} else if owner == role.Linux {
		extra = nil // CMake and Ninja come from the keyed system tree.
	}
	return referenceTask(task.Task{
		Name: name, Role: owner, Configuration: "release", Outputs: []string{"tree"},
		Recipe: identity.Module + "/internal/layoutbench/reference",
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{source})
			if err != nil {
				return identity.Inputs{}, err
			}
			versions := map[string]string{}
			for _, tool := range extra {
				version, err := exec.CommandContext(ctx, tool, "--version").Output()
				if err != nil {
					return identity.Inputs{}, fmt.Errorf("%s needs %s: %w", name, tool, err)
				}
				versions[tool] = strings.TrimSpace(string(version))
			}
			return identity.Inputs{Sources: sources, Tools: versions, Arguments: []string{name}}, nil
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			src := filepath.Join(env.Workspace, source)
			var actions []task.Action
			variables := []string{"PATH=" + os.Getenv("PATH"), "HOME=" + os.Getenv("HOME"), "LC_ALL=C"}
			if dev := os.Getenv("DEVELOPER_DIR"); dev != "" {
				variables = append(variables, "DEVELOPER_DIR="+dev)
			}
			cc, cxx := "/usr/bin/clang", "/usr/bin/clang++"
			if owner == role.Linux {
				cc, cxx = "/usr/bin/clang-21", "/usr/bin/clang++-21"
			}
			root, err := referenceRoot(ctx, env, owner, dir, src)
			if err != nil {
				return nil, err
			}
			bin := "/usr/bin"
			if root != nil && engine == "taffy" {
				// Rustup proxies need the host profile. Mount just the
				// selected toolchain for the offline build.
				out, err := exec.CommandContext(ctx, "rustc", "--print", "sysroot").Output()
				if err != nil {
					return nil, err
				}
				sysroot := strings.TrimSpace(string(out))
				root.Read(sysroot)
				bin = filepath.Join(sysroot, "bin") + ":" + bin
			}
			step := func(label, class, tool string, args ...string) {
				action := task.Action{Name: name + "." + label, Class: class, Command: process.Command{
					Path: tool, Args: args, Env: variables, Dir: dir, Isolated: owner == role.Linux && class != task.Acquire,
				}}
				if root != nil && class != task.Acquire {
					action.Command.Root = root
					action.Command.Env = append([]string{"PATH=" + bin, "HOME=" + dir}, variables[2:]...)
				}
				if len(actions) > 0 {
					action.After = []string{actions[len(actions)-1].Name}
				}
				actions = append(actions, action)
			}
			var executable string
			if engine == "taffy" {
				manifest := filepath.Join(src, "Cargo.toml")
				variables = append(variables, "CARGO_HOME="+filepath.Join(dir, "cargo"), "RUSTFLAGS=-C linker="+cc)
				step("fetch", task.Acquire, "cargo", "fetch", "--locked", "--manifest-path", manifest)
				executable = filepath.Join(dir, "build/release/layout-taffy")
				target := []string{"--bin", "layout-taffy"}
				if adapter {
					target = []string{"--lib"}
					executable = filepath.Join(dir, "build/release/liblayout_taffy.so")
				}
				step("build", task.Compile, "cargo", append([]string{"build", "--frozen", "--release", "--manifest-path", manifest, "--target-dir", "build"}, target...)...)
			} else {
				repo := filepath.Join(dir, "nitro")
				if err := acquire.ExportCommit(ctx, "https://github.com/margelo/nitro-ui.git", nitro, repo); err != nil {
					return nil, err
				}
				packages := filepath.Join(repo, "packages")
				path := filepath.Join(packages, "nitro-ui-layout-"+engine)
				remote, revision, subdir := "react/yoga", yoga, "yoga"
				if engine == "starlight" {
					remote, revision, subdir = "lynx-family/lynx", lynx, "lynx"
				}
				if err := acquire.ExportCommit(ctx, "https://github.com/"+remote+".git", revision, filepath.Join(path, subdir)); err != nil {
					return nil, err
				}
				mode := "OFF"
				if adapter {
					mode = "ON"
				}
				step("configure", task.Generate, "cmake", "-S", src, "-B", "build", "-G", "Ninja", "-DLAYOUT_ADAPTER="+mode,
					"-DCMAKE_BUILD_TYPE=Release", "-DCMAKE_C_COMPILER="+cc, "-DCMAKE_CXX_COMPILER="+cxx,
					"-DPACKAGES="+packages, "-DENGINE="+engine)
				step("build", task.Compile, "cmake", "--build", "build", "--parallel", "4")
				executable = filepath.Join(dir, "build/layout-provider")
				if adapter {
					executable = filepath.Join(dir, "build/liblayout-provider.so")
				}
			}
			if err := env.Execute(ctx, actions); err != nil {
				return nil, err
			}
			stage := filepath.Join(dir, "stage")
			if err := os.Mkdir(stage, 0755); err != nil {
				return nil, err
			}
			filename := engine
			if adapter {
				filename = "adapter.so"
			}
			if err := os.Rename(executable, filepath.Join(stage, filename)); err != nil {
				return nil, err
			}
			output := filepath.Join(dir, "tree.tar")
			return map[string]string{"tree": output}, archive.Write(stage, output)
		},
	})
}

func referenceTask(t task.Task) task.Task {
	if t.Role == role.Linux {
		return linuxroot.System.Reads(t)
	}
	t.Tools = []string{"xcode"}
	return t
}

func referenceRoot(ctx context.Context, env *task.Env, owner, dir string, inputs ...string) (*process.Root, error) {
	if owner != role.Linux {
		return nil, nil
	}
	root, err := linuxroot.System.Root(ctx, env)
	if err != nil {
		return nil, err
	}
	return root.Read(inputs...).Write(dir), nil
}
