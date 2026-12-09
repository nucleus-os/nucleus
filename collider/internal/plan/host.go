package plan

import (
	"context"
	"fmt"
	"os/exec"
	"runtime"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/role"
)

// checkHost compares the declared facts a task reads with this host before a
// miss executes.
func checkHost(ctx context.Context, baseline role.Baseline, packages []string, xcode bool) error {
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
		observed, err := observedXcode(ctx)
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

// observedXcode formats the selected Xcode as the baseline declares it.
func observedXcode(ctx context.Context) (string, error) {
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
