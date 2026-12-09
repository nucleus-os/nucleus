// Package role reads the checkout's declared build roles. Task keys use these
// declarations, so a foreign reader derives the producer's key without the
// producer's tools. Hosts check the declarations before they execute a miss or
// publish a result.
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

// Check compares the declared facts a task reads with this host. It runs before
// a miss executes and before its result is published.
func (baseline Baseline) Check(ctx context.Context, packages []string, xcode bool) error {
	if runtime.Version() != baseline.Go {
		return fmt.Errorf("Collider runs on %s, the checkout declares %s", runtime.Version(), baseline.Go)
	}
	var mismatches []string
	for _, name := range slices.Sorted(slices.Values(packages)) {
		declared, ok := baseline.Linux.Packages[name]
		if !ok {
			return fmt.Errorf("the linux-x86_64 baseline does not declare package %s", name)
		}
		output, err := exec.CommandContext(ctx, "dpkg-query", "-W", "-f=${Version}", name).Output()
		observed := strings.TrimSpace(string(output))
		if err != nil {
			observed = "not installed"
		}
		if !matches(declared, observed) {
			mismatches = append(mismatches, fmt.Sprintf("%s: declared %s, installed %s", name, declared, observed))
		}
	}
	if xcode {
		observed, err := ObservedXcode(ctx)
		if err != nil {
			return err
		}
		if observed != baseline.MacOS.Xcode {
			mismatches = append(mismatches, fmt.Sprintf("Xcode: declared %s, selected %s", baseline.MacOS.Xcode, observed))
		}
	}
	if len(mismatches) > 0 {
		return fmt.Errorf("this host differs from collider/roles.json:\n  %s", strings.Join(mismatches, "\n  "))
	}
	return nil
}

// ObservedXcode formats the selected Xcode as the baseline declares it.
func ObservedXcode(ctx context.Context) (string, error) {
	output, err := exec.CommandContext(ctx, "xcodebuild", "-version").Output()
	if err != nil {
		return "", fmt.Errorf("read the selected Xcode: %w", err)
	}
	lines := strings.Split(strings.TrimSpace(string(output)), "\n")
	if len(lines) != 2 || !strings.HasPrefix(lines[1], "Build version ") {
		return "", fmt.Errorf("unexpected xcodebuild -version output %q", output)
	}
	return fmt.Sprintf("%s (%s)", lines[0], strings.TrimPrefix(lines[1], "Build version ")), nil
}

// matches compares a declared Debian package version with the installed one.
// A declaration without a Debian revision names a compatibility baseline: any
// revision of that upstream version matches, so security updates to system
// headers do not invalidate products. A declaration with a revision, as
// compilers use, must match exactly.
func matches(declared, observed string) bool {
	if strings.Contains(declared, "-") {
		return declared == observed
	}
	if revision := strings.LastIndex(observed, "-"); revision >= 0 {
		observed = observed[:revision]
	}
	return observed == declared
}
