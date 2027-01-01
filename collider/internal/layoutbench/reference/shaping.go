package reference

import (
	"context"
	"os"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Use a fixed Skia test font across both native roles and Chromium.
const FontURL = "https://raw.githubusercontent.com/google/skia/8545bf8ac90e133321053bad6cce3f8c33788984/resources/fonts/Roboto-Regular.ttf"
const FontDigest = "466989fd178ca6ed13641893b7003e5d6ec36e42c2a816dee71f87b775ea097f"

// Shaping shares a single HarfBuzz callback implementation across drivers.
// Only the shaped fixture loads this library.
func Shaping(owner string) task.Task {
	const source = "integration-tests/layout/shaping/shape.cpp"
	name, skia := "layout-reference.shaping."+owner, "skia.prebuilt."+owner
	compiler, flag := "/usr/bin/clang++", "-dynamiclib"
	if owner == role.Linux {
		compiler, flag = "/usr/bin/clang++-21", "-shared"
	}
	return referenceTask(task.Task{
		Name: name, Role: owner, Needs: []string{skia}, Configuration: "release", Outputs: []string{"tree"},
		Recipe: identity.Module + "/internal/layoutbench/reference",
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{source})
			if err != nil {
				return identity.Inputs{}, err
			}
			inputs := identity.Inputs{Sources: sources, Arguments: []string{FontURL, FontDigest}, Consumed: map[string]string{}}
			return inputs, framework.Consume(env, inputs.Consumed, "tree", skia)
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			deps, err := env.Tree(ctx, skia)
			if err != nil {
				return nil, err
			}
			stage := filepath.Join(dir, "stage")
			if err := os.Mkdir(stage, 0755); err != nil {
				return nil, err
			}
			if err := acquire.Download(ctx, FontURL, FontDigest, filepath.Join(stage, "Roboto.ttf")); err != nil {
				return nil, err
			}
			root, err := referenceRoot(ctx, env, owner, dir, deps, filepath.Join(env.Workspace, source))
			if err != nil {
				return nil, err
			}
			cmd := process.Command{Path: compiler, Root: root, Dir: dir, Isolated: owner == role.Linux,
				Env: []string{"PATH=/usr/bin:/bin", "HOME=" + dir},
				Args: []string{"-std=c++20", "-O3", "-fPIC", flag, "-I" + filepath.Join(deps, "include/skia/third_party/externals/harfbuzz/src"),
					filepath.Join(env.Workspace, source), filepath.Join(deps, "lib/libharfbuzz.a"), "-o", filepath.Join(stage, "shape")}}
			if dev := os.Getenv("DEVELOPER_DIR"); dev != "" {
				cmd.Env = append(cmd.Env, "DEVELOPER_DIR="+dev)
			}
			if err := env.Execute(ctx, []task.Action{{Name: name + ".compile", Class: task.Compile, Command: cmd}}); err != nil {
				return nil, err
			}
			path := filepath.Join(dir, "shaping.tar")
			return map[string]string{"tree": path}, archive.Write(stage, path)
		},
	})
}
