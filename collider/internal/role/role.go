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
	"sync"
)

const (
	Linux = "linux-x86_64"
	MacOS = "macos-arm64"
)

// AndroidNDKTool names the Linux role's declared Android NDK in a task's
// tools.
const AndroidNDKTool = "android-ndk"

// The checkout's toolchain definitions. ToolchainInputs pins the Swift
// release and the Swift SDKs published with it. PkgConfig holds the
// pkg-config definitions of the first-party native libraries the Linux
// role links.
const (
	ToolchainInputs = "collider/toolchain/toolchain-inputs.json"
	PkgConfig       = "collider/toolchain/pkgconfig"
)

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
	// SwiftLinux is the Swift release the Linux role builds with, as swift
	// --version names it, such as swift-6.4.3-RELEASE.
	SwiftLinux string `json:"-"`
	// Go is the exact Go toolchain that builds Collider.
	Go string `json:"-"`
}

// Load reads collider/roles.json, the Swift release the toolchain inputs
// pin, and the Go toolchain recorded in the Collider module.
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
		Snapshot string `json:"snapshot"`
	}
	data, err = os.ReadFile(filepath.Join(workspace, ToolchainInputs))
	if err != nil {
		return baseline, fmt.Errorf("read the Swift toolchain inputs: %w", err)
	}
	if err := json.Unmarshal(data, &toolchain); err != nil || toolchain.Snapshot == "" {
		return baseline, fmt.Errorf("the Swift toolchain inputs must name the Swift release")
	}
	baseline.SwiftLinux = toolchain.Snapshot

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

// LinuxToolchain is the Swift toolchain a Linux host builds with: the one
// the swift on PATH runs, whoever installed it. A version manager such as
// swiftly puts proxies on PATH; the toolchain is where they lead.
type LinuxToolchain struct {
	// Bin is the toolchain's own bin directory, which holds swift, swiftc,
	// clang, and sourcekit-lsp.
	Bin string
	// Release identifies the toolchain as Swift(Linux) declares it: the
	// release its compiler names, such as swift-6.4.3-RELEASE. Every build of
	// one release shares its compiler and runtime. A compiler that names no
	// release is identified by its whole version.
	Release string
}

// Swift is the toolchain's swift driver.
func (toolchain LinuxToolchain) Swift() string { return filepath.Join(toolchain.Bin, "swift") }

// Usr is the toolchain's usr directory, which holds its include and lib.
func (toolchain LinuxToolchain) Usr() string { return filepath.Dir(toolchain.Bin) }

var linuxToolchains struct {
	sync.Mutex
	found map[string]LinuxToolchain
}

// FindLinuxToolchain asks the swift on PATH where its toolchain is and which
// release it is. The answer is kept for each PATH.
func FindLinuxToolchain(ctx context.Context) (LinuxToolchain, error) {
	path := os.Getenv("PATH")
	linuxToolchains.Lock()
	defer linuxToolchains.Unlock()
	if toolchain, ok := linuxToolchains.found[path]; ok {
		return toolchain, nil
	}
	swift, err := exec.LookPath("swift")
	if err != nil {
		return LinuxToolchain{}, fmt.Errorf("no swift on PATH: install Swift, for example with swiftly")
	}
	output, err := exec.CommandContext(ctx, swift, "-print-target-info").Output()
	if err != nil {
		return LinuxToolchain{}, fmt.Errorf("ask %s for its toolchain: %w", swift, err)
	}
	var info struct {
		CompilerVersion string `json:"compilerVersion"`
		Tag             string `json:"swiftCompilerTag"`
		Paths           struct {
			RuntimeResources string `json:"runtimeResourcePath"`
		} `json:"paths"`
	}
	if err := json.Unmarshal(output, &info); err != nil {
		return LinuxToolchain{}, fmt.Errorf("read %s's target information: %w", swift, err)
	}
	// The runtime resources are usr/lib/swift.
	resources := info.Paths.RuntimeResources
	if filepath.Base(resources) != "swift" || filepath.Base(filepath.Dir(resources)) != "lib" {
		return LinuxToolchain{}, fmt.Errorf("%s reports runtime resources at %q, outside a toolchain's usr/lib/swift", swift, resources)
	}
	toolchain := LinuxToolchain{Bin: filepath.Join(filepath.Dir(filepath.Dir(resources)), "bin"), Release: info.Tag}
	if toolchain.Release == "" {
		toolchain.Release = info.CompilerVersion
	}
	if toolchain.Release == "" {
		return LinuxToolchain{}, fmt.Errorf("%s reports no compiler version", swift)
	}
	if linuxToolchains.found == nil {
		linuxToolchains.found = make(map[string]LinuxToolchain)
	}
	linuxToolchains.found[path] = toolchain
	return toolchain, nil
}

// Swift returns the declared Swift toolchain identity of a role.
func (baseline Baseline) Swift(role string) (string, error) {
	switch role {
	case Linux:
		return baseline.SwiftLinux, nil
	case MacOS:
		return baseline.MacOS.Xcode, nil
	}
	return "", fmt.Errorf("unsupported role %q", role)
}
