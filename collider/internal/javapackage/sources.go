// Package javapackage owns the source checkouts shared by the Linux
// Swift Java tools, the Android runtime and the Gradle wrapper.
package javapackage

import (
	"context"
	"fmt"
	"os/exec"
	"strings"
)

const (
	Source = "third-party/swift-java"
	Core   = "third-party/swift-java-jni-core"
)

var LocalPackages = []string{Source, Core}

// CheckLocalPackages requires each local package's submodule to be checked
// out at the commit the superproject records.
func CheckLocalPackages(ctx context.Context, workspace string) error {
	command := exec.CommandContext(ctx, "git", append([]string{"-C", workspace, "submodule", "status", "--"}, LocalPackages...)...)
	output, err := command.Output()
	if err != nil {
		return fmt.Errorf("read the Android package's submodules: %w", err)
	}
	var stale []string
	for _, line := range strings.Split(strings.TrimRight(string(output), "\n"), "\n") {
		if line == "" {
			continue
		}
		if fields := strings.Fields(line[1:]); line[0] != ' ' && len(fields) >= 2 {
			stale = append(stale, fields[1])
		}
	}
	if len(stale) > 0 {
		return fmt.Errorf("the Android package's local packages are not checked out at their recorded commits: %s\nrun: git submodule update --init -- %s",
			strings.Join(stale, ", "), strings.Join(LocalPackages, " "))
	}
	return nil
}
