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
	"path/filepath"
	"runtime"
	"strings"
)

const (
	Linux = "linux-x86_64"
	MacOS = "macos-arm64"
)

// Baseline holds the declared tool facts of both roles.
type Baseline struct {
	Linux struct {
		System   string            `json:"system"`
		Packages map[string]string `json:"packages"`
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
