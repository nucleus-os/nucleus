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
	Linux   = "linux-x86_64"
	MacOS   = "macos-arm64"
	Windows = "windows-x86_64"
)

// The checkout's toolchain definitions. ToolchainInputs pins the Swift
// release and the Swift SDKs published with it. PkgConfig holds the
// pkg-config definitions of the first-party native libraries the Linux
// role links.
const (
	ToolchainInputs = "collider/toolchain/toolchain-inputs.json"
	PkgConfig       = "collider/toolchain/pkgconfig"
)

// Baseline holds the declared tool facts of the roles.
type Baseline struct {
	// The Linux role builds in roots of its environment's trees, whose
	// digests the environment's lock declares. Packages are the host's
	// own, by the version each is declared at: the ones a task names
	// because a program it starts on the host itself loads them.
	Linux struct {
		Packages map[string]string `json:"packages"`
	} `json:"linux-x86_64"`
	MacOS struct {
		System string `json:"system"`
		Xcode  string `json:"xcode"`
	} `json:"macos-arm64"`
	// The Windows role builds with the three trees where the host holds
	// them, beside the system's own libraries. Each is declared by what it
	// holds: Microsoft services a toolset under the version it has.
	Windows struct {
		System  string `json:"system"`
		Swift   Pinned `json:"swift"`
		Toolset Pinned `json:"msvc"`
		SDK     Pinned `json:"windows-sdk"`
	} `json:"windows-x86_64"`
	// Go is the exact Go toolchain that builds Collider.
	Go string `json:"-"`
}

// Pinned is a tree of the host's that a role declares by its version and the
// digest of what it holds.
type Pinned struct {
	Version string `json:"version"`
	Digest  string `json:"digest"`
}

// Fact is the tree as a key names it.
func (pinned Pinned) Fact() string { return pinned.Version + " " + pinned.Digest }

// Tool returns the declared fact of a tree a Windows task reads.
func (baseline Baseline) Tool(name string) (string, error) {
	switch name {
	case "swift":
		return baseline.Windows.Swift.Fact(), nil
	case "msvc":
		return baseline.Windows.Toolset.Fact(), nil
	case "windows-sdk":
		return baseline.Windows.SDK.Fact(), nil
	}
	return "", fmt.Errorf("the windows-x86_64 baseline does not declare tool %s", name)
}

// Load reads collider/roles.json and the Go toolchain recorded in the
// Collider module.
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
	if baseline.MacOS.System == "" || baseline.MacOS.Xcode == "" {
		return baseline, fmt.Errorf("the role baseline must declare the macOS system and Xcode")
	}
	windows := baseline.Windows
	for _, pinned := range []Pinned{windows.Swift, windows.Toolset, windows.SDK} {
		if windows.System == "" || pinned.Version == "" || !strings.HasPrefix(pinned.Digest, "sha256:") {
			return baseline, fmt.Errorf("the role baseline must declare the Windows system and the version and digest of its Swift toolchain, C++ toolset and SDK")
		}
	}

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
	case "windows/amd64":
		return Windows, nil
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
