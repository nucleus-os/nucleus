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
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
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

// install returns the directory SwiftPM searches for the Android Swift SDK,
// installing it once per archive and NDK: the bundle's own setup script links
// the NDK's sysroot into it, so an installation belongs to one host.
func (sdk swiftSDK) install(ctx context.Context, env *task.Env, ndk, revision string) (string, error) {
	cache, err := acquire.CacheRoot()
	if err != nil {
		return "", err
	}
	installs := filepath.Join(cache, "swift-android-sdk")
	root := filepath.Join(installs, sdk.Archive.SHA256[:24]+"-ndk-"+revision)
	if _, err := os.Stat(root); err == nil {
		return root, nil
	}
	download := filepath.Join(cache, "downloads", sdk.Archive.SHA256+".tar.gz")
	if err := acquire.Download(ctx, sdk.Archive.URL, sdk.Archive.SHA256, download); err != nil {
		return "", fmt.Errorf("acquire the Android Swift SDK: %w", err)
	}
	candidate := root + ".partial"
	if err := os.RemoveAll(candidate); err != nil {
		return "", err
	}
	if err := os.MkdirAll(installs, 0755); err != nil {
		return "", err
	}
	// The bundle links swift/clang to the NDK of the machine that built it;
	// its setup script below repoints the link at this host's NDK, so the
	// archive, pinned by digest, extracts as it is rather than through
	// archive.Extract, which rejects a link that leaves the tree.
	if err := os.Mkdir(candidate, 0755); err != nil {
		return "", err
	}
	unpack := exec.CommandContext(ctx, "tar", "-xzf", download, "-C", candidate)
	if output, err := unpack.CombinedOutput(); err != nil {
		return "", fmt.Errorf("extract the Android Swift SDK: %w: %s", err, output)
	}
	setup := filepath.Join(candidate, sdk.bundle(), "swift-android", "scripts", "setup-android-sdk.sh")
	if err := env.Execute(ctx, []task.Action{{
		Name: "android.swift-sdk.setup",
		Command: process.Command{
			Path: setup, Dir: candidate, Isolated: true,
			Env: []string{"PATH=/usr/bin:/bin", "HOME=" + candidate, "ANDROID_NDK_HOME=" + ndk},
		},
	}}); err != nil {
		return "", err
	}
	return root, os.Rename(candidate, root)
}
