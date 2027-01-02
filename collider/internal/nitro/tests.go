// Package nitro bundles the JavaScript of upstream Nitro's standalone test
// suite from the pinned fork, for the lane that runs it in Bitmeadow's
// runtime.
package nitro

import (
	"context"
	"fmt"
	"os"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/macroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/npm"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

const recipe = identity.Module + "/internal/nitro"

// The Bun release the fork's package.json names as its package manager. It
// runs the fork's TypeScript build and its test bundler.
var (
	linuxBun = acquire.Tool{
		URL:    "https://github.com/oven-sh/bun/releases/download/bun-v1.3.14/bun-linux-x64.zip",
		SHA256: "951ee2aee855f08595aeec6225226a298d3fea83a3dcd6465c09cbccdf7e848f",
		Member: "bun-linux-x64/bun",
	}
	macOSBun = acquire.Tool{
		URL:    "https://github.com/oven-sh/bun/releases/download/bun-v1.3.14/bun-darwin-aarch64.zip",
		SHA256: "d8b96221828ad6f97ac7ac0ab7e95872341af763001e8803e8267652c2652620",
		Member: "bun-darwin-aarch64/bun",
	}
)

// registryPackages are what the bundle reads from the registry: the
// compiler that builds nitro-core's JavaScript and lists each suite's
// cases, and the assertion library the cases call. The fork's lockfile pins
// them and what they require.
var registryPackages = []string{"typescript", "chai"}

// workspacePackages are the fork's own packages the tests import, each
// linked into node_modules under its name as a Bun workspace links it.
var workspacePackages = map[string]string{
	"nitro-core":          "packages/nitro-core",
	"nitro-test":          "tests/standalone/nitro-test",
	"nitro-test-external": "tests/standalone/nitro-test-external",
}

// runner is the fork's test runner, whose script bundles the suites.
const runner = "tests/standalone/test-runner"

// TestFiles are the tree's files: the bundle a runtime evaluates, each
// suite's cases by name, and the cases upstream excludes on a platform or
// in a release build.
var TestFiles = []string{"runtime-tests.js", "runtime-tests.json", "runtime-test-skips.json"}

// Platform is one role's run of the bundler.
type Platform struct {
	Role string
	// Environment is the root a Linux run has: Bun is one program on the C
	// library. A Mac's runs under the role's Xcode.
	Environment *linuxroot.Environment
	bun         acquire.Tool
}

var (
	Linux = Platform{Role: role.Linux, Environment: &linuxroot.Base, bun: linuxBun}
	MacOS = Platform{Role: role.MacOS, bun: macOSBun}
)

// Tests names the task that bundles upstream's suite on a role.
func Tests(platform Platform) string { return "nitro.tests." + platform.Role }

// Bundle bundles upstream's standalone suite as upstream's CI does: it
// builds nitro-core's JavaScript, then runs the runner's own bundler over
// its test sources. The tree holds TestFiles.
func Bundle(platform Platform) task.Task {
	source := framework.PackageTask("nitro")
	bundled := task.Task{
		Name: Tests(platform), Role: platform.Role, Recipe: recipe, Outputs: []string{"tree"}, Needs: []string{source},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			digest, err := env.Digest(source, "tree")
			return identity.Inputs{
				Arguments: registryPackages,
				Tools:     map[string]string{"bun": platform.bun.SHA256},
				Consumed:  map[string]string{"source": digest},
			}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			archived, err := env.Fetch(ctx, source, "tree")
			if err != nil {
				return nil, err
			}
			fork := filepath.Join(directory, "nitro")
			if err := archive.Extract(archived, fork); err != nil {
				return nil, err
			}
			if err := install(ctx, fork); err != nil {
				return nil, err
			}
			program := filepath.Join(directory, "bin", "bun")
			if err := platform.bun.Install(ctx, program); err != nil {
				return nil, err
			}
			root, variables, err := open(ctx, env, platform, directory)
			if err != nil {
				return nil, err
			}
			// Bun keeps no cache of what it transpiles, and reports nothing.
			variables = append(variables, "BUN_RUNTIME_TRANSPILER_CACHE_PATH=0", "DO_NOT_TRACK=1")
			command := func(at string, script string) process.Command {
				return process.Command{
					Path: program, Args: []string{script}, Dir: filepath.Join(fork, filepath.FromSlash(at)),
					Env: variables, Isolated: true, Root: root,
				}
			}
			name := Tests(platform)
			actions := []task.Action{
				{Name: name + ".core", Class: task.Generate, Command: command(workspacePackages["nitro-core"], "js/build.mjs")},
				{Name: name + ".bundle", Class: task.Generate, After: []string{name + ".core"}, Command: command(runner, "scripts/bundle.ts")},
			}
			if err := env.Execute(ctx, actions); err != nil {
				return nil, err
			}
			tree := filepath.Join(directory, "tree")
			if err := os.MkdirAll(tree, 0755); err != nil {
				return nil, err
			}
			for _, file := range TestFiles {
				if err := os.Rename(filepath.Join(fork, filepath.FromSlash(runner), "build", file), filepath.Join(tree, file)); err != nil {
					return nil, fmt.Errorf("the bundler wrote no %s: %w", file, err)
				}
			}
			output := filepath.Join(directory, "tree.tar")
			return map[string]string{"tree": output}, archive.Write(tree, output)
		},
	}
	if platform.Environment != nil {
		return platform.Environment.Reads(bundled)
	}
	bundled.Tools = []string{"xcode"}
	return bundled
}

// install gives the fork the node_modules its bundler resolves: the
// registry packages the lockfile pins, and links to its own packages.
func install(ctx context.Context, fork string) error {
	lock, err := npm.ReadLock(filepath.Join(fork, "bun.lock"))
	if err != nil {
		return err
	}
	packages, err := lock.Closure(registryPackages...)
	if err != nil {
		return err
	}
	modules := filepath.Join(fork, "node_modules")
	if err := npm.Install(ctx, packages, modules); err != nil {
		return err
	}
	for name, directory := range workspacePackages {
		if err := os.Symlink(filepath.Join("..", filepath.FromSlash(directory)), filepath.Join(modules, name)); err != nil {
			return err
		}
	}
	return nil
}

// open returns the role's root for actions that own directory, and their
// environment.
func open(ctx context.Context, env *task.Env, platform Platform, directory string) (*process.Root, []string, error) {
	if platform.Environment != nil {
		root, err := platform.Environment.Root(ctx, env)
		if err != nil {
			return nil, nil, err
		}
		root.Write(directory)
		return root, []string{"PATH=/usr/bin", "HOME=" + process.Home}, nil
	}
	xcode, err := macroot.Role(env.Baseline.MacOS.Xcode)
	if err != nil {
		return nil, nil, err
	}
	return xcode.Action(directory)
}
