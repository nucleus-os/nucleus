package android

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/androidapp"
	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/swiftpmstage"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Bundle stages an offline candidate installation for standalone qualification.
// The synthetic pin is reserved for local builds and identifies no Git release.
func Bundle() task.Task {
	paths := []string{"sdk/android", project + "/gradle/verification-metadata.xml", project + "/gradle.properties"}
	for _, path := range licenses("") {
		paths = append(paths, path)
	}
	slices.Sort(paths)
	return task.Task{Name: "android.bundle", Role: role.Linux, Recipe: recipe, Needs: []string{"android.sdk", "android.aar", "android.candidate"}, Outputs: []string{"tree"},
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
			const version = "0.0.0-candidate"
			installation := filepath.Join(dir, "bundle")
			root := filepath.Join(installation, version)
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
			if err := swiftpmstage.CopyFile(aar, filepath.Join(root, "nucleus.aar"), 0644); err != nil {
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
			index, err := json.MarshalIndent(map[string]androidapp.Installation{version: {Revision: strings.Repeat("0", 40), ManifestSHA256: fmt.Sprintf("%x", sha256.Sum256(data))}}, "", "  ")
			if err != nil {
				return nil, err
			}
			if err := os.WriteFile(filepath.Join(installation, "index.json"), index, 0644); err != nil {
				return nil, err
			}
			output := filepath.Join(dir, "tree.tar")
			return map[string]string{"tree": output}, archive.Write(installation, output)
		}}
}
