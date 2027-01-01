package android

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/androidapp"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/androidjni"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/skia"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

const versions = project + "/gradle/libs.versions.toml"

func requirementsFor(workspace string) (androidapp.Requirements, error) {
	var r androidapp.Requirements
	sdk, err := androidjni.ReadSwiftSDK(workspace)
	if err != nil {
		return r, err
	}
	data, err := os.ReadFile(filepath.Join(workspace, role.ToolchainInputs))
	if err != nil {
		return r, err
	}
	var pins struct{ LinuxToolchain struct{ SHA256 string } }
	if err = json.Unmarshal(data, &pins); err != nil {
		return r, err
	}
	r = androidapp.Requirements{Swift: sdk.Snapshot, CompilerSHA256: pins.LinuxToolchain.SHA256, AndroidSDKSHA256: sdk.Archive.SHA256, ABI: "arm64-v8a", Target: triple}
	data, err = os.ReadFile(filepath.Join(workspace, versions))
	if err != nil {
		return r, err
	}
	fields := map[string]*string{"ndk": &r.NDK, "jvm": &r.JDK, "gradle": &r.Gradle, "agp": &r.AGP, "minSdk": &r.MinSDK, "buildTools": &r.BuildTools}
	for line := range strings.SplitSeq(string(data), "\n") {
		key, value, ok := strings.Cut(line, "=")
		if dest := fields[strings.TrimSpace(key)]; ok && dest != nil {
			*dest = strings.Trim(strings.TrimSpace(value), "\"")
		}
	}
	for key, v := range fields {
		if *v == "" {
			return r, fmt.Errorf("missing Android version %s", key)
		}
	}
	if len(r.CompilerSHA256) != 64 || r.MinSDK != skia.AndroidAPI {
		return r, fmt.Errorf("invalid compiler digest or Android API floor %s", r.MinSDK)
	}
	return r, nil
}

func candidateInputs(ctx context.Context, env *task.Env) (identity.Inputs, error) {
	files, err := identity.GitSources(ctx, env.Workspace, []string{role.ToolchainInputs, versions})
	if err != nil {
		return identity.Inputs{}, err
	}
	sdk, err := env.Digest("android.sdk", "tree")
	if err != nil {
		return identity.Inputs{}, err
	}
	aar, err := env.Digest("android.aar", "aar")
	return identity.Inputs{Sources: files, Consumed: map[string]string{"sdk": sdk, "aar": aar}}, err
}

// Candidate binds the co-produced AAR and native SDK to the pinned build tools.
func Candidate() task.Task {
	return task.Task{Name: "android.candidate", Role: role.Linux, Recipe: recipe, Needs: []string{"android.sdk", "android.aar"}, Outputs: []string{"manifest"}, Inputs: candidateInputs,
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			r, err := requirementsFor(env.Workspace)
			if err != nil {
				return nil, err
			}
			tree, err := env.Tree(ctx, "android.sdk")
			if err != nil {
				return nil, err
			}
			aar, err := env.Fetch(ctx, "android.aar", "aar")
			if err != nil {
				return nil, err
			}
			sums, err := androidapp.Artifacts(tree, aar)
			if err != nil {
				return nil, err
			}
			data, err := json.MarshalIndent(androidapp.Manifest{Requirements: r, SHA256: sums}, "", "  ")
			if err != nil {
				return nil, err
			}
			path := filepath.Join(dir, "android-sdk.json")
			return map[string]string{"manifest": path}, os.WriteFile(path, data, 0644)
		}}
}
