package androidstandalone

import (
	"context"
	"os"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/nucleusbuild"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Bundle qualifies installation from the exact release files. Only the
// isolated Beacon consumer uses a synthetic SwiftPM selection.
func Bundle() task.Task {
	const producer = "android.distribution"
	return task.Task{Name: "android.bundle", Role: role.Linux, Recipe: identity.Module + "/internal/androidstandalone", Needs: []string{producer}, Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			inputs := identity.Inputs{Consumed: map[string]string{}}
			for _, slot := range []string{"zip", "descriptor"} {
				sum, err := env.Digest(producer, slot)
				if err != nil {
					return identity.Inputs{}, err
				}
				inputs.Consumed[slot] = sum
			}
			return inputs, nil
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			asset, err := env.Fetch(ctx, producer, "zip")
			if err != nil {
				return nil, err
			}
			path, err := env.Fetch(ctx, producer, "descriptor")
			if err != nil {
				return nil, err
			}
			desc, err := os.ReadFile(path)
			if err != nil {
				return nil, err
			}
			root := filepath.Join(dir, "installation")
			pin := nucleusbuild.Pin{Version: "0.0.0-candidate", Revision: strings.Repeat("0", 40)}
			if _, err := nucleusbuild.Install(root, pin, desc, asset); err != nil {
				return nil, err
			}
			output := filepath.Join(dir, "tree.tar")
			return map[string]string{"tree": output}, archive.Write(root, output)
		}}
}
