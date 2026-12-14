// Package android builds the Android host: the Swift library the Linux role
// cross-compiles with swift.org's Android Swift SDK and the declared NDK, and
// the Gradle project that packages it.
package android

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/cache"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/android"

// toolchainInputs pins the swift.org release the Linux role's toolchain is,
// and the Android Swift SDK published with it.
const toolchainInputs = "swift-sdk/toolchain-inputs.json"

type swiftSDK struct {
	Snapshot string `json:"snapshot"`
	Archive  struct {
		URL    string `json:"url"`
		SHA256 string `json:"sha256"`
	} `json:"androidSDK"`
}

func readSwiftSDK(workspace string) (swiftSDK, error) {
	var sdk swiftSDK
	data, err := os.ReadFile(filepath.Join(workspace, toolchainInputs))
	if err == nil {
		err = json.Unmarshal(data, &sdk)
	}
	if err == nil && (sdk.Snapshot == "" || sdk.Archive.URL == "" || len(sdk.Archive.SHA256) != 64) {
		err = fmt.Errorf("it must pin the snapshot and the Android SDK by URL and SHA-256")
	}
	if err != nil {
		return sdk, fmt.Errorf("read %s: %w", toolchainInputs, err)
	}
	return sdk, nil
}

func (sdk swiftSDK) bundle() string { return sdk.Snapshot + "_android.artifactbundle" }

// install leases the directory SwiftPM searches for the Android Swift SDK,
// installing it once per archive and NDK in the account cache: the
// bundle's own setup script links the NDK's sysroot into it, so an
// installation belongs to one host. The build holds the lease while it
// compiles against the SDK.
func (sdk swiftSDK) install(ctx context.Context, env *task.Env, ndk, revision string) (cache.Lease, error) {
	store, err := cache.Open("swift-android-sdk")
	if err != nil {
		return cache.Lease{}, err
	}
	return store.Use(ctx, sdk.Archive.SHA256[:24]+"-ndk-"+revision,
		func(root string) bool {
			_, err := os.Stat(filepath.Join(root, sdk.bundle()))
			return err == nil
		},
		func(staging string) error {
			archive, err := acquire.Fetch(ctx, sdk.Archive.URL, sdk.Archive.SHA256)
			if err != nil {
				return fmt.Errorf("acquire the Android Swift SDK: %w", err)
			}
			defer archive.Release()
			// The bundle links swift/clang to the NDK of the machine that
			// built it; its setup script below repoints the link at this
			// host's NDK, so the archive, pinned by digest, extracts as it
			// is rather than through archive.Extract, which rejects a link
			// that leaves the tree.
			if err := os.Mkdir(staging, 0755); err != nil {
				return err
			}
			unpack := exec.CommandContext(ctx, "tar", "-xzf", archive.Path, "-C", staging)
			if output, err := unpack.CombinedOutput(); err != nil {
				return fmt.Errorf("extract the Android Swift SDK: %w: %s", err, output)
			}
			setup := filepath.Join(staging, sdk.bundle(), "swift-android", "scripts", "setup-android-sdk.sh")
			return env.Execute(ctx, []task.Action{{
				Name: "android.swift-sdk.setup",
				Command: process.Command{
					Path: setup, Dir: staging, Isolated: true,
					Env: []string{"PATH=/usr/bin:/bin", "HOME=" + staging, "ANDROID_NDK_HOME=" + ndk},
				},
			}})
		})
}

type toolchain struct {
	swift, usr, ndk, sdkRoot string
	installed                cache.Lease
	variables, flags         []string
}

func openToolchain(ctx context.Context, env *task.Env) (toolchain, error) {
	ndk, revision, err := env.Baseline.AndroidNDK()
	if err != nil {
		return toolchain{}, err
	}
	sdk, err := readSwiftSDK(env.Workspace)
	if err != nil {
		return toolchain{}, err
	}
	linux, err := role.FindLinuxToolchain(ctx)
	if err != nil {
		return toolchain{}, err
	}
	installed, err := sdk.install(ctx, env, ndk, revision)
	if err != nil {
		return toolchain{}, err
	}

	swift, usr := linux.Swift(), linux.Usr()
	// Swift can split inlined C++ paths at the common parent of the
	// compilation directory and the NDK before remapping.
	flags := []string{"-Xswiftc", "-disable-cmo",
		"-Xswiftc", "-file-compilation-dir", "-Xswiftc", "/nucleus",
		"-Xswiftc", "-Xfrontend", "-Xswiftc", "-disable-incremental-llvm-codegen",
		"-Xswiftc", "-Xfrontend", "-Xswiftc", "-no-clang-module-breadcrumbs",
		"-Xswiftc", "-Xfrontend", "-Xswiftc", "-no-serialize-debugging-options"}
	chain := toolchain{swift: swift, usr: usr, ndk: ndk, installed: installed}
	for _, mapping := range chain.debugMaps(env.Workspace) {
		flags = append(flags, "-Xswiftc", "-debug-prefix-map", "-Xswiftc", mapping,
			"-Xcc", "-ffile-prefix-map="+mapping, "-Xcxx", "-ffile-prefix-map="+mapping)
	}
	chain.sdkRoot = filepath.Join(installed.Path, sdk.bundle(), "swift-android")
	chain.flags = flags
	chain.variables = []string{"HOME=" + os.Getenv("HOME"), "PATH=" + filepath.Dir(swift) + ":/usr/bin:/bin", "ANDROID_NDK_ROOT=" + ndk}
	return chain, nil
}

func (c toolchain) debugMaps(workspace string) []string {
	return []string{workspace + "=.", c.installed.Path + "=/swift-sdks", c.ndk + "=/android-ndk", c.usr + "=/swift/usr"}
}
