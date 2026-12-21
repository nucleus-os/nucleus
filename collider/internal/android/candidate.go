package android

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/androidjni"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/skia"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const versions = project + "/gradle/libs.versions.toml"

type requirements struct {
	Swift, CompilerSHA256, AndroidSDKSHA256, ABI, Target, MinSDK, NDK, JDK, Gradle, AGP string
}

type candidate struct {
	Requirements requirements
	SHA256       map[string]string
}

func requirementsFor(workspace string) (requirements, error) {
	var r requirements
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
	r = requirements{Swift: sdk.Snapshot, CompilerSHA256: pins.LinuxToolchain.SHA256, AndroidSDKSHA256: sdk.Archive.SHA256, ABI: "arm64-v8a", Target: triple}
	data, err = os.ReadFile(filepath.Join(workspace, versions))
	if err != nil {
		return r, err
	}
	fields := map[string]*string{"ndk": &r.NDK, "jvm": &r.JDK, "gradle": &r.Gradle, "agp": &r.AGP, "minSdk": &r.MinSDK}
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

func artifacts(tree, aar string) (map[string]string, error) {
	sums := map[string]string{}
	hash := func(name, path string) error {
		file, err := os.Open(path)
		if err != nil {
			return err
		}
		defer file.Close()
		h := sha256.New()
		if _, err = io.Copy(h, file); err != nil {
			return err
		}
		sums[name] = fmt.Sprintf("%x", h.Sum(nil))
		return nil
	}
	if err := hash("nucleus.aar", aar); err != nil {
		return nil, err
	}
	err := filepath.WalkDir(tree, func(path string, d os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() {
			return nil
		}
		if !d.Type().IsRegular() {
			return fmt.Errorf("unexpected SDK entry %s", path)
		}
		rel, err := filepath.Rel(tree, path)
		if err != nil {
			return err
		}
		return hash("arm64-v8a/"+filepath.ToSlash(rel), path)
	})
	if err != nil {
		return nil, err
	}
	for _, file := range []string{"libNucleus.a", "Modules/Nucleus.swiftinterface", "JNI.ld", "JNI.exports", bridgeSO} {
		if sums["arm64-v8a/"+file] == "" {
			return nil, fmt.Errorf("missing ABI arm64-v8a file %s", file)
		}
	}
	return sums, nil
}

func verifyCandidate(manifest []byte, want requirements, tree, aar string) error {
	var c candidate
	if err := json.Unmarshal(manifest, &c); err != nil {
		return err
	}
	r := c.Requirements
	switch {
	case r.ABI != want.ABI:
		return fmt.Errorf("missing ABI %s", want.ABI)
	case r.Swift != want.Swift || r.CompilerSHA256 != want.CompilerSHA256:
		return fmt.Errorf("Swift compiler mismatch: expected %s (%s), got %s (%s)", want.Swift, want.CompilerSHA256, r.Swift, r.CompilerSHA256)
	case r != want:
		return fmt.Errorf("Android toolchain mismatch: expected %+v, got %+v", want, r)
	}
	sums, err := artifacts(tree, aar)
	if err != nil {
		return err
	}
	for file, digest := range c.SHA256 {
		if sums[file] == "" {
			return fmt.Errorf("missing SDK artifact %s", file)
		}
		if sums[file] != digest {
			return fmt.Errorf("checksum mismatch for %s", file)
		}
	}
	if len(sums) != len(c.SHA256) {
		return fmt.Errorf("unlisted Android SDK artifact")
	}
	return nil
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
			sums, err := artifacts(tree, aar)
			if err != nil {
				return nil, err
			}
			data, err := json.MarshalIndent(candidate{r, sums}, "", "  ")
			if err != nil {
				return nil, err
			}
			path := filepath.Join(dir, "android-sdk.json")
			return map[string]string{"manifest": path}, os.WriteFile(path, data, 0644)
		}}
}
