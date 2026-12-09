// Package role reads the checkout's declared build roles. Task keys use these
// declarations, so a foreign reader derives the producer's key without the
// producer's tools. The planner checks them against the host before it
// executes a miss.
package role

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
)

const (
	Linux = "linux-x86_64"
	MacOS = "macos-arm64"
)

// AndroidNDKTool names the Linux role's declared Android NDK in a task's
// tools.
const AndroidNDKTool = "android-ndk"

// Baseline holds the declared tool facts of both roles.
type Baseline struct {
	Linux struct {
		System   string            `json:"system"`
		Packages map[string]string `json:"packages"`
		// AndroidNDK is the NDK revision Android tasks compile with. Hosts
		// provide it at ANDROID_NDK_LATEST_HOME, as hosted runners do.
		AndroidNDK string `json:"androidNDK"`
	} `json:"linux-x86_64"`
	MacOS struct {
		System string `json:"system"`
		Xcode  string `json:"xcode"`
	} `json:"macos-arm64"`
	// SwiftLinux is the SHA-256 of the pinned Linux Swift toolchain archive.
	SwiftLinux string `json:"-"`
	// Go is the exact Go toolchain that builds Collider.
	Go string `json:"-"`
}

// Load reads collider/roles.json, the pinned Linux Swift toolchain, and the Go
// toolchain recorded in the Collider module.
func Load(workspace string) (Baseline, error) {
	var baseline Baseline
	data, err := os.ReadFile(filepath.Join(workspace, "collider", "roles.json"))
	if err != nil {
		return baseline, fmt.Errorf("read the role baseline: %w", err)
	}
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(&baseline); err != nil {
		return baseline, fmt.Errorf("decode the role baseline: %w", err)
	}
	if baseline.Linux.System == "" || baseline.MacOS.System == "" || baseline.MacOS.Xcode == "" {
		return baseline, fmt.Errorf("the role baseline must declare each system and Xcode")
	}

	var toolchain struct {
		Linux struct {
			SHA256 string `json:"sha256"`
		} `json:"linuxToolchain"`
	}
	data, err = os.ReadFile(filepath.Join(workspace, "swift-sdk", "toolchain-inputs.json"))
	if err != nil {
		return baseline, fmt.Errorf("read the Swift toolchain inputs: %w", err)
	}
	if err := json.Unmarshal(data, &toolchain); err != nil || len(toolchain.Linux.SHA256) != 64 {
		return baseline, fmt.Errorf("the Swift toolchain inputs must pin the Linux toolchain by SHA-256")
	}
	baseline.SwiftLinux = toolchain.Linux.SHA256

	module, err := os.Open(filepath.Join(workspace, "collider", "go.mod"))
	if err != nil {
		return baseline, err
	}
	defer module.Close()
	lines := bufio.NewScanner(module)
	for lines.Scan() {
		if fields := strings.Fields(lines.Text()); len(fields) == 2 && fields[0] == "toolchain" {
			baseline.Go = fields[1]
		}
	}
	if baseline.Go == "" {
		return baseline, fmt.Errorf("collider/go.mod must record an exact Go toolchain")
	}
	return baseline, lines.Err()
}

// Host returns the role this process can execute, or an error on other hosts.
func Host() (string, error) {
	switch runtime.GOOS + "/" + runtime.GOARCH {
	case "linux/amd64":
		return Linux, nil
	case "darwin/arm64":
		return MacOS, nil
	}
	return "", fmt.Errorf("no build role for %s/%s", runtime.GOOS, runtime.GOARCH)
}

// Package returns the declared version of a Linux package a task reads.
func (baseline Baseline) Package(name string) (string, error) {
	version, ok := baseline.Linux.Packages[name]
	if !ok {
		return "", fmt.Errorf("the linux-x86_64 baseline does not declare package %s", name)
	}
	return name + "=" + version, nil
}

// AndroidNDK returns the root and revision of this host's Android NDK,
// preferring the declared revision: ANDROID_NDK_LATEST_HOME's, as hosted
// runners provide it, then the SDK manager's under ANDROID_HOME or
// ANDROID_SDK_ROOT. Without the declared revision it returns the first NDK
// it finds, whose revision then keys the host's own results.
func (baseline Baseline) AndroidNDK() (root, revision string, err error) {
	declared := baseline.Linux.AndroidNDK
	var candidates []string
	if root := os.Getenv("ANDROID_NDK_LATEST_HOME"); root != "" {
		candidates = append(candidates, root)
	}
	for _, sdk := range []string{"ANDROID_HOME", "ANDROID_SDK_ROOT"} {
		if root := os.Getenv(sdk); root != "" {
			candidates = append(candidates, filepath.Join(root, "ndk", declared))
			// Lexical order puts the newest of one major last.
			installed, _ := filepath.Glob(filepath.Join(root, "ndk", "*"))
			slices.Reverse(installed)
			candidates = append(candidates, installed...)
		}
	}
	var found [][2]string
	for _, candidate := range candidates {
		if revision, err := ndkRevision(candidate); err == nil {
			if revision == declared {
				return candidate, revision, nil
			}
			found = append(found, [2]string{candidate, revision})
		}
	}
	if len(found) == 0 {
		return "", "", fmt.Errorf("no Android NDK: set ANDROID_NDK_LATEST_HOME to NDK %s, or ANDROID_HOME to an SDK that installs it", declared)
	}
	return found[0][0], found[0][1], nil
}

func ndkRevision(root string) (string, error) {
	data, err := os.ReadFile(filepath.Join(root, "source.properties"))
	if err != nil {
		return "", err
	}
	for line := range strings.Lines(string(data)) {
		if key, value, ok := strings.Cut(line, "="); ok && strings.TrimSpace(key) == "Pkg.Revision" {
			return strings.TrimSpace(value), nil
		}
	}
	return "", fmt.Errorf("source.properties records no Pkg.Revision")
}

// SwiftToolchainReceipt is the file in which the Linux toolchain installer
// records the SHA-256 of the archive it verified and installed.
const SwiftToolchainReceipt = "swift-toolchain.sha256"

// LinuxSwift returns the swift executable on PATH and its identity in the
// form Swift(Linux) declares: the installed archive's SHA-256 from the
// installer's receipt, or, for a toolchain installed otherwise, its version.
func LinuxSwift(ctx context.Context) (path, identity string, err error) {
	swift, err := exec.LookPath("swift")
	if err != nil {
		return "", "", fmt.Errorf("no swift on PATH: install the pinned toolchain with tools/install-swift-toolchain-linux.sh")
	}
	resolved := swift
	if target, err := filepath.EvalSymlinks(swift); err == nil {
		resolved = target
	}
	// The installer's prefix holds usr/bin/swift.
	prefix := filepath.Dir(filepath.Dir(filepath.Dir(resolved)))
	if data, err := os.ReadFile(filepath.Join(prefix, SwiftToolchainReceipt)); err == nil {
		return swift, "swift.org " + strings.TrimSpace(string(data)), nil
	}
	version, err := exec.CommandContext(ctx, swift, "--version").Output()
	if err != nil {
		return "", "", fmt.Errorf("read %s's version: %w", swift, err)
	}
	line, _, _ := strings.Cut(strings.TrimSpace(string(version)), "\n")
	return swift, "unpinned " + line, nil
}

// Swift returns the declared Swift toolchain identity of a role.
func (baseline Baseline) Swift(role string) (string, error) {
	switch role {
	case Linux:
		return "swift.org " + baseline.SwiftLinux, nil
	case MacOS:
		return baseline.MacOS.Xcode, nil
	}
	return "", fmt.Errorf("unsupported role %q", role)
}
