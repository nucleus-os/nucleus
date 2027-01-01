// Package androidjni builds the Android JNI bindings and provides the
// Android Swift SDK used to compile both the runtime and host.
package androidjni

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

const recipe = identity.Module + "/internal/androidjni"

// swiftSDK is the swift.org release the Linux role's toolchain is, and the
// Android Swift SDK published with it, as the toolchain inputs pin them.
type swiftSDK struct {
	Snapshot string `json:"snapshot"`
	Archive  struct {
		URL    string `json:"url"`
		SHA256 string `json:"sha256"`
	} `json:"androidSDK"`
}

func ReadSwiftSDK(workspace string) (swiftSDK, error) {
	var sdk swiftSDK
	data, err := os.ReadFile(filepath.Join(workspace, role.ToolchainInputs))
	if err == nil {
		err = json.Unmarshal(data, &sdk)
	}
	if err == nil && (sdk.Snapshot == "" || sdk.Archive.URL == "" || len(sdk.Archive.SHA256) != 64) {
		err = fmt.Errorf("it must pin the snapshot and the Android SDK by URL and SHA-256")
	}
	if err != nil {
		return sdk, fmt.Errorf("read %s: %w", role.ToolchainInputs, err)
	}
	return sdk, nil
}

func (sdk swiftSDK) bundle() string { return sdk.Snapshot + "_android.artifactbundle" }

// SwiftUSR returns the host path to the pinned Android Swift resources.
func (c toolchain) SwiftUSR() string {
	return filepath.Join(c.Installed.Path, filepath.Base(filepath.Dir(c.SDKRoot)), "swift-android", "swift-resources", "usr")
}

// SDKs is where a root mounts the directory SwiftPM searches for the
// Android Swift SDK.
const SDKs = "/opt/swift-sdks"

// Environment is what the Android Swift tasks' commands see of the system.
var Environment = linuxroot.AndroidSwift

// install leases the directory SwiftPM searches for the Android Swift SDK,
// installing it once per archive and NDK tree in the account cache. The
// bundle's own setup script links the NDK's sysroot into it, and runs in
// the root, where the NDK is at one path: an installation is the same on
// every host. The build holds the lease while it compiles against the SDK.
func (sdk swiftSDK) install(ctx context.Context, env *task.Env, root *process.Root) (cache.Lease, error) {
	ndk, err := env.Declared(linuxroot.NDK)
	if err != nil {
		return cache.Lease{}, err
	}
	store, err := cache.Open("swift-android-sdk")
	if err != nil {
		return cache.Lease{}, err
	}
	return store.Use(ctx, sdk.Archive.SHA256[:24]+"-ndk-"+strings.TrimPrefix(ndk, "sha256:")[:24],
		func(root string) bool {
			_, err := os.Stat(filepath.Join(root, sdk.bundle()))
			return err == nil
		},
		func(staging string) error {
			fetched, err := acquire.Fetch(ctx, sdk.Archive.URL, sdk.Archive.SHA256)
			if err != nil {
				return fmt.Errorf("acquire the Android Swift SDK: %w", err)
			}
			defer fetched.Release()
			if err := os.Mkdir(staging, 0755); err != nil {
				return err
			}
			// The bundle links swift/clang to the NDK of the machine that
			// built it; its setup script repoints the link at the root's
			// NDK, so the archive, pinned by digest, extracts as it is
			// rather than through archive.Extract, which rejects a link
			// that leaves the tree.
			const packed = "/opt/android-swift-sdk.tar.gz"
			installing := root.With(
				process.Bind{Source: fetched.Path, Target: packed},
				process.Bind{Source: staging, Target: SDKs, Writable: true})
			command := func(path string, args ...string) process.Command {
				return process.Command{
					Path: path, Args: args, Dir: SDKs, Isolated: true, Root: installing,
					Env: []string{"PATH=/usr/bin", "HOME=" + process.Home, "ANDROID_NDK_HOME=" + linuxroot.NDKRoot},
				}
			}
			return env.Execute(ctx, []task.Action{
				{Name: "android.swift-sdk.unpack", Command: command("/usr/bin/tar", "-xzf", packed, "-C", SDKs)},
				{
					Name: "android.swift-sdk.setup", After: []string{"android.swift-sdk.unpack"},
					Command: command(filepath.Join(SDKs, sdk.bundle(), "swift-android", "scripts", "setup-android-sdk.sh")),
				},
			})
		})
}

// toolchain is the root the Android Swift tasks compile in and where it
// holds each tool. Every path but NDKTree names a path of the root.
type toolchain struct {
	Root                     *process.Root
	Swift, Usr, NDK, SDKRoot string
	// NDKTree is the NDK tree's extraction on the host, where the recipe
	// itself reads it.
	NDKTree          string
	Installed        cache.Lease
	Variables, Flags []string
}

// OpenToolchain leases the Android Swift tasks' root, with the checkout
// read-only at its own path and each writable directory at its own.
func OpenToolchain(ctx context.Context, env *task.Env, writable ...string) (toolchain, error) {
	sdk, err := ReadSwiftSDK(env.Workspace)
	if err != nil {
		return toolchain{}, err
	}
	root, err := Environment.Root(ctx, env)
	if err != nil {
		return toolchain{}, err
	}
	tree, err := env.Environment(ctx, linuxroot.NDK)
	if err != nil {
		return toolchain{}, err
	}
	installed, err := sdk.install(ctx, env, root)
	if err != nil {
		return toolchain{}, err
	}
	root.Binds = append(root.Binds, process.Bind{Source: installed.Path, Target: SDKs})
	root.Read(env.Workspace).Write(writable...)

	// The tools and the SDK are at one path on every host. The checkout is
	// not, so its path alone is mapped out of what the compiler writes.
	mapping := env.Workspace + "=."
	chain := toolchain{
		Root: root, Swift: linuxroot.SwiftBin + "/swift", Usr: linuxroot.SwiftRoot + "/usr",
		NDK: linuxroot.NDKRoot, NDKTree: tree, Installed: installed,
		SDKRoot: filepath.Join(SDKs, sdk.bundle(), "swift-android"),
		Flags: []string{"-Xswiftc", "-disable-cmo",
			"-Xswiftc", "-file-compilation-dir", "-Xswiftc", "/bitmeadow",
			"-Xswiftc", "-Xfrontend", "-Xswiftc", "-disable-incremental-llvm-codegen",
			"-Xswiftc", "-Xfrontend", "-Xswiftc", "-no-clang-module-breadcrumbs",
			"-Xswiftc", "-Xfrontend", "-Xswiftc", "-no-serialize-debugging-options",
			"-Xswiftc", "-debug-prefix-map", "-Xswiftc", mapping,
			"-Xcc", "-ffile-prefix-map=" + mapping, "-Xcxx", "-ffile-prefix-map=" + mapping},
		Variables: []string{"HOME=" + process.Home, "PATH=" + linuxroot.SwiftBin + ":/usr/bin", "ANDROID_NDK_ROOT=" + linuxroot.NDKRoot},
	}
	return chain, nil
}

// Command returns a command that runs in the toolchain's root.
func (c toolchain) Command(path, directory string, args ...string) process.Command {
	return process.Command{Path: path, Dir: directory, Env: c.Variables, Args: args, Isolated: true, Root: c.Root}
}
