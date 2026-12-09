package swiftpkg

import (
	"context"
	"fmt"
	"os/exec"
	"strings"
)

// LocalPackages are the submodule checkouts the root package depends on by
// path, directly or through one another: swift-java and the JNI core it
// names as ../swift-java-jni-core. Resolving the root package reads them, so
// a task that resolves it keys their commits and needs them checked out.
var LocalPackages = []string{"third-party/swift-java", "third-party/swift-java-jni-core"}

// CheckLocalPackages requires each local package's submodule to be checked
// out at the commit the superproject records.
func CheckLocalPackages(ctx context.Context, workspace string) error {
	command := exec.CommandContext(ctx, "git", append([]string{"-C", workspace, "submodule", "status", "--"}, LocalPackages...)...)
	output, err := command.Output()
	if err != nil {
		return fmt.Errorf("read the root package's submodules: %w", err)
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
		return fmt.Errorf("the root package's local packages are not checked out at their recorded commits: %s\nrun: git submodule update --init -- %s",
			strings.Join(stale, ", "), strings.Join(LocalPackages, " "))
	}
	return nil
}
