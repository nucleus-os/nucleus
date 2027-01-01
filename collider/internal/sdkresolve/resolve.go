// Package sdkresolve checks that a release of the SDK resolves as an
// application's dependency does.
package sdkresolve

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/androidapp"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowbuild"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkfixture"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkrepo"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/swiftpmroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webapp"
)

const manifest = `// swift-tools-version: 6.4
import PackageDescription
let package = Package(name: "Joined", dependencies: [
    .package(url: "` + sdkfixture.URL + `", exact: "` + sdkfixture.Version + `")
])
`

// Joined resolves the release the task named release joins, before any of it
// is public. The archive becomes a repository the public URL mirrors to, so
// an empty package resolves its version requirement against exactly that
// tree, with the archive's own binaries and no network. The lockfile must
// hold it, and what the Bitmeadow CLI installs must match its descriptors at
// that commit. Nothing is built: applications belong to the samples and
// other external projects. The output is the record of the release that
// resolved.
func Joined(name, release string) task.Task {
	return swiftpmroot.Environment.Reads(task.Task{
		Name: name, Role: role.Linux, Needs: []string{release},
		Recipe: identity.Module + "/internal/sdkresolve", Outputs: []string{"record"},
		Inputs: func(_ context.Context, env *task.Env) (identity.Inputs, error) {
			digest, err := env.Digest(release, "release")
			return identity.Inputs{Consumed: map[string]string{release: digest}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			archive, err := env.Fetch(ctx, release, "release")
			if err != nil {
				return nil, err
			}
			state, project := filepath.Join(directory, "state"), filepath.Join(directory, "project")
			staged, err := sdkrepo.Stage(ctx, archive, filepath.Join(directory, "sdk"), filepath.Join(state, "cache"))
			if err != nil {
				return nil, err
			}
			if err := os.Mkdir(project, 0755); err != nil {
				return nil, err
			}
			if err := os.WriteFile(filepath.Join(project, "Package.swift"), []byte(manifest), 0644); err != nil {
				return nil, err
			}
			if err := sdkfixture.Select(project, staged.Version); err != nil {
				return nil, err
			}
			root, err := swiftpmroot.Environment.Root(ctx, env)
			if err != nil {
				return nil, err
			}
			root.Write(directory)
			swift := func(step string, after []string, args ...string) task.Action {
				return task.Action{Name: name + "." + step, After: after, Command: process.Command{
					Path: linuxroot.SwiftBin + "/swift", Args: append(append([]string{"package"}, sdkrepo.SwiftPMPaths(state)...), args...),
					Dir: project, Env: linuxroot.SwiftVariables(), Isolated: true, Root: root,
				}}
			}
			mirror := swift("mirror", nil, "config", "set-mirror", "--original", sdkfixture.URL, "--mirror", staged.Mirror)
			if err := env.Execute(ctx, []task.Action{mirror, swift("resolve", []string{mirror.Name}, "resolve")}); err != nil {
				return nil, err
			}
			pin, err := Pinned(project)
			if err != nil {
				return nil, err
			}
			if pin.Version != staged.Version {
				return nil, fmt.Errorf("Package.resolved pins bitmeadow-sdk as %+v, not as the joined release %s", pin, staged.Version)
			}
			for _, asset := range staged.Installed {
				if err := Installs(ctx, Checkout(state), asset.Descriptor, filepath.Join(staged.Directory, asset.Name), filepath.Join(directory, "installed"), pin); err != nil {
					return nil, err
				}
			}
			return map[string]string{"record": filepath.Join(staged.Directory, sdkformat.RecordFile)}, nil
		},
	})
}

// Checkout is where SwiftPM checks the SDK out when sdkrepo.SwiftPMPaths
// keeps its state in the directory state.
func Checkout(state string) string {
	return filepath.Join(state, "scratch", "checkouts", "bitmeadow-sdk")
}

// Pinned reads how the lockfile of the package in project holds the SDK,
// whether a mirror or the public repository answered. An application's own
// selection must name the public one: that is bitmeadowbuild.Selection.
func Pinned(project string) (bitmeadowbuild.Pin, error) {
	data, err := os.ReadFile(filepath.Join(project, "Package.resolved"))
	if err != nil {
		return bitmeadowbuild.Pin{}, err
	}
	var lock struct {
		Pins []struct {
			Identity string
			State    bitmeadowbuild.Pin
		}
	}
	if err := json.Unmarshal(data, &lock); err != nil {
		return bitmeadowbuild.Pin{}, fmt.Errorf("read %s's lockfile: %w", project, err)
	}
	for _, pin := range lock.Pins {
		if pin.Identity == "bitmeadow-sdk" {
			return pin.State, nil
		}
	}
	return bitmeadowbuild.Pin{}, fmt.Errorf("Package.resolved pins no bitmeadow-sdk")
}

// Installs checks that the Bitmeadow CLI takes the download at asset, which
// the named descriptor of the SDK's checkout describes at the pinned commit.
// It installs what the CLI does below installed.
func Installs(ctx context.Context, checkout, descriptor, asset, installed string, pin bitmeadowbuild.Pin) error {
	switch descriptor {
	case androidapp.DescriptorName:
		data, err := bitmeadowbuild.DescriptorAt(ctx, checkout, pin.Revision)
		if err != nil {
			return err
		}
		_, err = bitmeadowbuild.Install(filepath.Join(installed, "android"), pin, data, asset)
		return err
	case "BitmeadowWeb.json":
		_, err := webapp.Verify(asset, filepath.Join(checkout, descriptor))
		return err
	}
	return fmt.Errorf("nothing verifies the download %s describes", descriptor)
}
