package plan

import (
	"context"
	"fmt"
	"maps"
	"os/exec"
	"runtime"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// observe returns the facts of this host for the tools t reads, in the form
// declared carries them, and the tools whose facts differ. A fact that
// matches its declaration keeps the declared value, so a conforming host
// derives the declared key.
func observe(ctx context.Context, baseline role.Baseline, t task.Task, declared map[string]string) (map[string]string, []string, error) {
	if runtime.Version() != baseline.Go {
		return nil, nil, fmt.Errorf("Collider runs on %s, the checkout declares %s", runtime.Version(), baseline.Go)
	}
	observed := make(map[string]string, len(declared))
	for name, value := range declared {
		observed[name] = value
	}
	var differences []string
	differ := func(name, fact string) {
		if fact != declared[name] {
			observed[name] = fact
			differences = append(differences, fmt.Sprintf("%s: declared %s, this host has %s", name, declared[name], fact))
		}
	}
	for _, name := range t.Tools {
		switch {
		case name == "xcode", name == "swift" && t.Role == role.MacOS:
			xcode, err := observedXcode(ctx)
			if err != nil {
				return nil, nil, err
			}
			differ(name, xcode)
		case name == "swift":
			_, swift, err := role.LinuxSwift(ctx)
			if err != nil {
				return nil, nil, err
			}
			differ(name, swift)
		case name == role.AndroidNDKTool:
			_, revision, err := baseline.AndroidNDK()
			if err != nil {
				return nil, nil, err
			}
			differ(name, revision)
		default:
			// A missing package is a difference like any other: the plan
			// before installation reports what this host would execute.
			output, err := exec.CommandContext(ctx, "dpkg-query", "-W", "-f=${Version}", name).Output()
			if err != nil {
				differ(name, name+" (not installed)")
				continue
			}
			installed := strings.TrimSpace(string(output))
			if version := strings.TrimPrefix(declared[name], name+"="); !matches(version, installed) {
				differ(name, name+"="+installed)
			}
		}
	}
	return observed, differences, nil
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

// Fact compares one declared fact of this host's role with what the host
// has. Observed is empty for a package that is not installed.
type Fact struct {
	Name, Declared, Observed string
	Matches                  bool
}

// Survey compares every declared fact of the host's role with this host.
func Survey(ctx context.Context, baseline role.Baseline, host string) ([]Fact, error) {
	if host == role.MacOS {
		xcode, err := observedXcode(ctx)
		if err != nil {
			return nil, err
		}
		return []Fact{{"xcode", baseline.MacOS.Xcode, xcode, xcode == baseline.MacOS.Xcode}}, nil
	}
	var facts []Fact
	declaredSwift, err := baseline.Swift(role.Linux)
	if err != nil {
		return nil, err
	}
	_, swift, err := role.LinuxSwift(ctx)
	if err != nil {
		swift = ""
	}
	facts = append(facts, Fact{"swift", declaredSwift, swift, swift == declaredSwift})
	_, ndk, err := baseline.AndroidNDK()
	if err != nil {
		ndk = ""
	}
	facts = append(facts, Fact{role.AndroidNDKTool, baseline.Linux.AndroidNDK, ndk, ndk == baseline.Linux.AndroidNDK})
	for _, name := range slices.Sorted(maps.Keys(baseline.Linux.Packages)) {
		declared := baseline.Linux.Packages[name]
		output, err := exec.CommandContext(ctx, "dpkg-query", "-W", "-f=${Version}", name).Output()
		installed := strings.TrimSpace(string(output))
		if err != nil {
			installed = ""
		}
		facts = append(facts, Fact{name, declared, installed, installed != "" && matches(declared, installed)})
	}
	return facts, nil
}
