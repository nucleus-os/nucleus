// Package role reads the checkout's declared build roles. Task keys use these
// declarations, so a foreign reader derives the producer's key without the
// producer's tools. The planner checks them against the host before it
// executes a miss.
package role

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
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

// AndroidNDK returns the root of this host's Android NDK of the declared
// revision: ANDROID_NDK_LATEST_HOME's, as hosted runners provide it, or the
// SDK manager's installation under ANDROID_HOME or ANDROID_SDK_ROOT.
func (baseline Baseline) AndroidNDK() (string, error) {
	declared := baseline.Linux.AndroidNDK
	var candidates, rejected []string
	if root := os.Getenv("ANDROID_NDK_LATEST_HOME"); root != "" {
		candidates = append(candidates, root)
	}
	for _, sdk := range []string{"ANDROID_HOME", "ANDROID_SDK_ROOT"} {
		if root := os.Getenv(sdk); root != "" {
			candidates = append(candidates, filepath.Join(root, "ndk", declared))
		}
	}
	for _, root := range candidates {
		revision, err := ndkRevision(root)
		if err == nil && revision == declared {
			return root, nil
		}
		if err == nil {
			err = fmt.Errorf("revision %s", revision)
		}
		rejected = append(rejected, fmt.Sprintf("%s: %v", root, err))
	}
	if len(rejected) == 0 {
		return "", fmt.Errorf("no Android NDK %s: set ANDROID_NDK_LATEST_HOME to it, or ANDROID_HOME to an SDK that installs it", declared)
	}
	return "", fmt.Errorf("no Android NDK %s:\n  %s", declared, strings.Join(rejected, "\n  "))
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

// LinuxSwift returns the swift executable on PATH after requiring its
// installation to be the declared toolchain archive.
func (baseline Baseline) LinuxSwift() (string, error) {
	swift, err := exec.LookPath("swift")
	if err != nil {
		return "", fmt.Errorf("no swift on PATH: install the pinned toolchain with tools/install-swift-toolchain-linux.sh")
	}
	if resolved, err := filepath.EvalSymlinks(swift); err == nil {
		swift = resolved
	}
	// The installer's prefix holds usr/bin/swift.
	prefix := filepath.Dir(filepath.Dir(filepath.Dir(swift)))
	data, err := os.ReadFile(filepath.Join(prefix, SwiftToolchainReceipt))
	if err != nil {
		return "", fmt.Errorf("%s was not installed by tools/install-swift-toolchain-linux.sh, so it cannot be the declared toolchain: %w", swift, err)
	}
	if installed := strings.TrimSpace(string(data)); installed != baseline.SwiftLinux {
		return "", fmt.Errorf("%s is toolchain archive %s, swift-sdk/toolchain-inputs.json pins %s", swift, installed, baseline.SwiftLinux)
	}
	return swift, nil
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
