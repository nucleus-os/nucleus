package androidstandalone

import (
	"context"
	"fmt"
	"os"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/androidapp"
	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/nucleusbuild"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdkfixture"
	"github.com/nucleus-os/nucleus/collider/internal/sdkformat"
	"github.com/nucleus-os/nucleus/collider/internal/sdkrepo"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Bundle installs the SDK from the finished Android package, which the task
// pkg assembles: the very download and descriptor a version carries. Only
// the isolated Beacon consumer uses a synthetic SwiftPM selection.
func Bundle(pkg string) task.Task {
	return task.Task{Name: "android.bundle", Role: role.Linux, Recipe: identity.Module + "/internal/androidstandalone", Needs: []string{pkg}, Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			digest, err := env.Digest(pkg, "release")
			return identity.Inputs{Consumed: map[string]string{"release": digest}}, err
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			finished, err := env.Fetch(ctx, pkg, "release")
			if err != nil {
				return nil, err
			}
			unpacked := filepath.Join(dir, "release")
			record, err := sdkrepo.Open(finished, unpacked)
			if err != nil {
				return nil, err
			}
			if len(record.Assets) != 1 || record.Assets[0].Descriptor != androidapp.DescriptorName {
				return nil, fmt.Errorf("%s carries %+v, not one Android SDK", pkg, record.Assets)
			}
			desc, err := os.ReadFile(filepath.Join(unpacked, sdkformat.PackageDirectory, androidapp.DescriptorName))
			if err != nil {
				return nil, err
			}
			root := filepath.Join(dir, "installation")
			pin := nucleusbuild.Pin{Version: sdkfixture.Version, Revision: sdkfixture.Revision}
			if _, err := nucleusbuild.Install(root, pin, desc, filepath.Join(unpacked, record.Assets[0].Name)); err != nil {
				return nil, err
			}
			output := filepath.Join(dir, "tree.tar")
			return map[string]string{"tree": output}, archive.Write(root, output)
		}}
}
