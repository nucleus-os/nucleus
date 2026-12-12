package plan

import (
	"context"
	"fmt"
	"maps"
	"os/exec"
	"runtime"
	"slices"
	"strings"
	"sync"

	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// observe returns the facts of this host for the tools t reads, in the form
// declared carries them, and the tools whose facts differ. A fact that
// matches its declaration keeps the declared value, so a conforming host
// derives the declared key. installed reads a Debian package's version.
func observe(ctx context.Context, baseline role.Baseline, t task.Task, declared map[string]string, installed func(ctx context.Context, name string) (string, bool)) (map[string]string, []string, error) {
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
			swift, err := role.FindLinuxToolchain(ctx)
			if err != nil {
				return nil, nil, err
			}
			differ(name, swift.Release)
		case name == role.AndroidNDKTool:
			_, revision, err := baseline.AndroidNDK()
			if err != nil {
				return nil, nil, err
			}
			differ(name, revision)
		default:
			// A missing package is a difference like any other: the plan
			// before installation reports what this host would execute.
			found, ok := installed(ctx, name)
			if !ok {
				differ(name, name+" (not installed)")
				continue
			}
			if version := strings.TrimPrefix(declared[name], name+"="); !matches(version, found) {
				differ(name, name+"="+found)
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

// MetalToolchain names the selected Xcode's Metal Toolchain component, which
// Xcode installs on request rather than with itself.
const MetalToolchain = "metal toolchain"

// observedMetalToolchain reports the Metal compiler's version, empty when the
// selected Xcode lacks the component.
func observedMetalToolchain(ctx context.Context) string {
	output, err := exec.CommandContext(ctx, "xcrun", "-sdk", "macosx", "metal", "--version").Output()
	if err != nil {
		return ""
	}
	first, _, _ := strings.Cut(strings.TrimSpace(string(output)), "\n")
	return first
}

// packages reads each Debian package's installed version once for a
// resolution: every task that names a package compares the same fact, and
// asking the package database once per task is most of what a resolution
// that reuses everything would otherwise do.
type packages struct {
	mu   sync.Mutex
	read map[string]*packageRead
}

type packageRead struct {
	once      sync.Once
	version   string
	installed bool
}

func (packages *packages) installed(ctx context.Context, name string) (string, bool) {
	packages.mu.Lock()
	if packages.read == nil {
		packages.read = map[string]*packageRead{}
	}
	read := packages.read[name]
	if read == nil {
		read = new(packageRead)
		packages.read[name] = read
	}
	packages.mu.Unlock()
	read.once.Do(func() { read.version, read.installed = installedPackage(ctx, name) })
	return read.version, read.installed
}

// installedPackage returns the installed version of a Debian package. A
// package installed for several architectures, as 32-bit graphics drivers
// are, reports each architecture's version; one version they share is the
// package's, and versions that disagree are all reported, so they match no
// declaration.
func installedPackage(ctx context.Context, name string) (string, bool) {
	output, err := exec.CommandContext(ctx, "dpkg-query", "-W", "-f=${db:Status-Abbrev}${Version}\n", name).Output()
	if err != nil {
		return "", false
	}
	var versions []string
	for line := range strings.Lines(string(output)) {
		// Abbreviated status "ii " marks an installed package; dpkg also
		// lists removed packages whose configuration remains.
		if version, ok := strings.CutPrefix(strings.TrimRight(line, "\n"), "ii "); ok && !slices.Contains(versions, version) {
			versions = append(versions, version)
		}
	}
	if len(versions) == 0 {
		return "", false
	}
	return strings.Join(versions, ", "), true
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
		metal := observedMetalToolchain(ctx)
		return []Fact{
			{"xcode", baseline.MacOS.Xcode, xcode, xcode == baseline.MacOS.Xcode},
			{MetalToolchain, "installed", metal, metal != ""},
		}, nil
	}
	var facts []Fact
	declaredSwift, err := baseline.Swift(role.Linux)
	if err != nil {
		return nil, err
	}
	var swift string
	if toolchain, err := role.FindLinuxToolchain(ctx); err == nil {
		swift = toolchain.Release
	}
	facts = append(facts, Fact{"swift", declaredSwift, swift, swift == declaredSwift})
	_, ndk, err := baseline.AndroidNDK()
	if err != nil {
		ndk = ""
	}
	facts = append(facts, Fact{role.AndroidNDKTool, baseline.Linux.AndroidNDK, ndk, ndk == baseline.Linux.AndroidNDK})
	for _, name := range slices.Sorted(maps.Keys(baseline.Linux.Packages)) {
		declared := baseline.Linux.Packages[name]
		installed, ok := installedPackage(ctx, name)
		facts = append(facts, Fact{name, declared, installed, ok && matches(declared, installed)})
	}
	return facts, nil
}
