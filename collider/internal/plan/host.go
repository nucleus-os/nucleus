package plan

import (
	"context"
	"errors"
	"fmt"
	"maps"
	"os/exec"
	"runtime"
	"slices"
	"strings"
	"sync"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/macroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/winroot"
)

// observe returns the facts of this host for the tools t reads, in the form
// declared carries them, and the tools whose facts differ. A fact that
// matches its declaration keeps the declared value, so a conforming host
// derives the declared key. A macOS task reads the role's Xcode where this
// host holds it, and the system volume, which sealed reports as the one
// the system build ships. A Windows task reads the role's trees where this
// host holds them, by what they hold. A Linux task that builds reads its environment's
// trees and names no tool: the ones a Linux task names are the host
// packages a program it starts on the host itself loads, and installed
// reads such a package's version.
func observe(ctx context.Context, baseline role.Baseline, t task.Task, declared map[string]string, installed func(ctx context.Context, name string) (string, bool), sealed func(ctx context.Context) bool) (map[string]string, []string, error) {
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
	if t.Role == role.MacOS && !sealed(ctx) {
		// Nothing holds an unsealed system volume to its system build, so
		// what an action reads of it here is this host's own.
		differ("system", declared["system"]+" (system volume not sealed)")
	}
	if t.Role == role.Windows {
		differ("system", windowsHost.system())
	}
	for _, name := range t.Tools {
		switch {
		case t.Role == role.Windows:
			held, err := windowsHost.tree(baseline, name)
			if errors.Is(err, winroot.ErrMissing) {
				// A host without a tree builds nothing under any key, and
				// what CI built under the declared one serves it. Executing
				// says what to install.
				continue
			}
			if err != nil {
				return nil, nil, err
			}
			differ(name, held)
		case t.Role == role.MacOS:
			xcode, err := macroot.Role(baseline.MacOS.Xcode)
			if err != nil {
				return nil, nil, err
			}
			differ(name, xcode.Version)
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
	read.once.Do(func() { read.version, read.installed = InstalledPackage(ctx, name) })
	return read.version, read.installed
}

// InstalledPackage returns the installed version of a Debian package, and
// false for one that is not installed or on a host without dpkg. A
// package installed for several architectures, as 32-bit graphics drivers
// are, reports each architecture's version; one version they share is the
// package's, and versions that disagree are all reported, so they match no
// declaration.
func InstalledPackage(ctx context.Context, name string) (string, bool) {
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
// revision of that upstream version matches, so a security update to a host
// library leaves the results of the programs that load it in place. A
// declaration with a revision must match exactly.
func matches(declared, observed string) bool {
	if strings.Contains(declared, "-") {
		return declared == observed
	}
	if revision := strings.LastIndex(observed, "-"); revision >= 0 {
		observed = observed[:revision]
	}
	return observed == declared
}

// Fact compares one thing a role asks of its host with what the host has.
// Observed is empty for a program or package the host lacks.
type Fact struct {
	Name, Declared, Observed string
	Matches                  bool
}

// Survey compares every declared fact of the host's role with this host:
// on macOS the role's Xcode, the Xcode the host selects and the role's
// capabilities, on Windows the system and the role's trees, and on Linux the role's capabilities and then the packages
// its host-run tasks name.
func Survey(ctx context.Context, baseline role.Baseline, host string) ([]Fact, error) {
	if host == role.MacOS {
		return macSurvey(ctx, baseline.MacOS.Xcode)
	}
	if host == role.Windows {
		return WindowsSurvey(baseline, nil)
	}
	facts := Capabilities(ctx)
	for _, name := range slices.Sorted(maps.Keys(baseline.Linux.Packages)) {
		declared := baseline.Linux.Packages[name]
		installed, ok := InstalledPackage(ctx, name)
		facts = append(facts, Fact{name, declared, installed, ok && matches(declared, installed)})
	}
	return facts, nil
}
