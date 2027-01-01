package android

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/androidapp"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/androiddevice"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/swiftpmstage"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/toolarchive"
)

// Distribution creates version-independent Android release bytes. The
// SDK commit carries the descriptor and its release carries the ZIP.
func Distribution() task.Task {
	paths := []string{"sdk/android", project + "/gradle/verification-metadata.xml", project + "/gradle.properties"}
	for _, path := range licenses("") {
		paths = append(paths, path)
	}
	slices.Sort(paths)
	return task.Task{Name: "android.distribution", Role: role.Linux, Recipe: recipe, Needs: []string{"android.sdk", "android.aar", "android.candidate"}, Outputs: []string{"zip", "descriptor"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			inputs, err := candidateInputs(ctx, env)
			if err != nil {
				return identity.Inputs{}, err
			}
			files, err := identity.GitSources(ctx, env.Workspace, paths)
			if err != nil {
				return identity.Inputs{}, err
			}
			inputs.Sources = append(inputs.Sources, files...)
			inputs.Consumed["manifest"], err = env.Digest("android.candidate", "manifest")
			return inputs, err
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			root := filepath.Join(dir, androidapp.BundleName)
			native := filepath.Join(root, "arm64-v8a")
			tree, err := env.Tree(ctx, "android.sdk")
			if err != nil {
				return nil, err
			}
			aar, err := env.Fetch(ctx, "android.aar", "aar")
			if err != nil {
				return nil, err
			}
			path, err := env.Fetch(ctx, "android.candidate", "manifest")
			if err != nil {
				return nil, err
			}
			data, err := os.ReadFile(path)
			if err != nil {
				return nil, err
			}
			r, err := requirementsFor(env.Workspace)
			if err != nil {
				return nil, err
			}
			if err := androidapp.Verify(data, r, tree, aar); err != nil {
				return nil, err
			}
			if err := swiftpmstage.CopyTree(tree, native); err != nil {
				return nil, err
			}
			if err := swiftpmstage.CopyFile(aar, filepath.Join(root, "bitmeadow.aar"), 0644); err != nil {
				return nil, err
			}
			if err := swiftpmstage.CopyTree(filepath.Join(env.Workspace, "sdk/android"), native); err != nil {
				return nil, err
			}
			for _, file := range []string{"gradle/libs.versions.toml", "gradle/verification-metadata.xml", "gradle.properties"} {
				if err := swiftpmstage.CopyFile(filepath.Join(env.Workspace, project, file), filepath.Join(native, "gradle", file), 0644); err != nil {
					return nil, err
				}
			}
			for name, source := range licenses(env.Workspace) {
				if err := swiftpmstage.CopyFile(source, filepath.Join(native, "notices", name+".txt"), 0644); err != nil {
					return nil, err
				}
			}
			pins, err := os.ReadFile(filepath.Join(env.Workspace, role.ToolchainInputs))
			if err != nil {
				return nil, err
			}
			var tools toolarchive.Android
			if err := json.Unmarshal(pins, &tools); err != nil {
				return nil, err
			}
			adb := androiddevice.PlatformTools()
			tools.PlatformTools = toolarchive.Pin{URL: "https://dl.google.com/android/repository/" + adb.Path, SHA256: adb.SHA256, Path: "platform-tools"}
			pins, err = json.MarshalIndent(tools, "", "  ")
			if err != nil {
				return nil, err
			}
			if err := os.WriteFile(filepath.Join(native, "tools.json"), pins, 0644); err != nil {
				return nil, err
			}
			sums, err := androidapp.Artifacts(native, aar)
			if err != nil {
				return nil, err
			}
			data, err = json.MarshalIndent(androidapp.Manifest{Requirements: r, SHA256: sums}, "", "  ")
			if err != nil {
				return nil, err
			}
			if err := os.WriteFile(filepath.Join(root, "android-sdk.json"), data, 0644); err != nil {
				return nil, err
			}
			output := root + ".zip"
			if err := archive.WriteZip(root, output); err != nil {
				return nil, err
			}
			descriptor, err := androidapp.Describe(output, data)
			if err != nil {
				return nil, err
			}
			path = filepath.Join(dir, androidapp.DescriptorName)
			return map[string]string{"zip": output, "descriptor": path}, os.WriteFile(path, descriptor, 0644)
		}}
}
