package plan

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/macroot"
)

// What the macOS role asks of a host. A build action reads the role's
// Xcode, the system volume and its declared inputs under a profile that
// sandbox-exec applies. The system volume is an input no key names, because
// the system seals it: the authenticated root holds /System, /usr, /bin
// and /sbin to the signed snapshot of the system build, and a host that
// has turned it off proves nothing about what they hold. System Integrity
// Protection is no part of that: it guards the running system and parts of
// the data volume, hosted runners run without it, and their system volume
// is sealed all the same. /bin/sh starts the shell /var/select/sh names,
// which is the one setting of the system a build's scripts read.
const (
	SandboxExec       = "sandbox-exec"
	AuthenticatedRoot = "authenticated root"
	SystemShell       = "/bin/sh"
	// XcodeSelection is the Xcode the host selects, which no build action
	// reads and the consumer check's SwiftPM does.
	XcodeSelection = "selected Xcode"
)

// shell is what /bin/sh starts on a Mac as Apple ships it.
const shell = "/bin/bash"

// mac reads the facts a macOS capability is judged by. Tests substitute it.
type mac struct {
	// confines reports whether sandbox-exec starts a command under a
	// profile.
	confines func(ctx context.Context) bool
	// status returns what csrutil prints for a query, and false when it
	// fails.
	status func(ctx context.Context, query ...string) (string, bool)
	// shell returns the program /var/select/sh names, and false when the
	// host has no such link.
	shell func() (string, bool)
}

var thisMac = mac{
	confines: func(ctx context.Context) bool {
		return exec.CommandContext(ctx, "/usr/bin/sandbox-exec", "-p", "(version 1)(allow default)", "/usr/bin/true").Run() == nil
	},
	status: func(ctx context.Context, query ...string) (string, bool) {
		output, err := exec.CommandContext(ctx, "/usr/bin/csrutil", query...).Output()
		return string(output), err == nil
	},
	shell: func() (string, bool) {
		path, err := os.Readlink("/var/select/sh")
		return path, err == nil
	},
}

// MacCapabilities compares what the macOS role asks of a host with this
// one.
func MacCapabilities(ctx context.Context) []Fact { return thisMac.capabilities(ctx) }

func (host mac) capabilities(ctx context.Context) []Fact {
	confinement := Fact{Name: SandboxExec, Declared: "applies a profile"}
	if host.confines(ctx) {
		confinement.Observed, confinement.Matches = confinement.Declared, true
	}
	root := Fact{Name: AuthenticatedRoot, Declared: "enabled", Observed: "unknown"}
	if output, ok := host.status(ctx, "authenticated-root", "status"); ok {
		// "Authenticated Root status: enabled"
		line, _, _ := strings.Cut(output, "\n")
		if _, state, found := strings.Cut(line, "status:"); found {
			root.Observed = strings.TrimSuffix(strings.TrimSpace(state), ".")
		}
	}
	root.Matches = root.Observed == root.Declared
	started := Fact{Name: SystemShell, Declared: "starts " + shell}
	if path, ok := host.shell(); ok {
		started.Observed, started.Matches = "starts "+path, path == shell
	}
	return []Fact{confinement, root, started}
}

// sealed reports whether the host's system volume is the one its system
// build ships, which the authenticated root holds it to.
func (host mac) sealed(ctx context.Context) bool {
	for _, fact := range host.capabilities(ctx) {
		if fact.Name == AuthenticatedRoot && !fact.Matches {
			return false
		}
	}
	return true
}

// MacRemedy says how a Mac gains a capability it lacks.
func MacRemedy(capability string) string {
	switch capability {
	case SandboxExec:
		return "This system does not apply a profile with /usr/bin/sandbox-exec, which every macOS build action starts under."
	case AuthenticatedRoot:
		return "Enable the authenticated root from the recovery system with csrutil authenticated-root enable: without it the system volume is not the one the system build ships, and this host builds under keys of its own."
	case SystemShell:
		return "Restore the system's shell selection, which a build's scripts start through /bin/sh: sudo ln -sf " + shell + " /var/select/sh."
	}
	return ""
}

// confined reports why this host cannot start a macOS build action, or nil
// when it can. A run that holds the role's declared keys also needs the
// sealed system volume those keys assume.
func (host mac) confined(ctx context.Context, declared bool) error {
	var lacking []string
	for _, fact := range host.capabilities(ctx) {
		if fact.Matches || fact.Name == AuthenticatedRoot && !declared {
			continue
		}
		observed := fact.Observed
		if observed == "" {
			observed = "missing"
		}
		lacking = append(lacking, fmt.Sprintf("%s: %s. %s", fact.Name, observed, MacRemedy(fact.Name)))
	}
	if len(lacking) == 0 {
		return nil
	}
	return fmt.Errorf("this host cannot start the macOS role's build actions:\n  %s\ncollider setup reports every capability", strings.Join(lacking, "\n  "))
}

// macSurvey compares the role's Xcode, the host's own selection and the
// role's capabilities with this host.
func macSurvey(ctx context.Context, declared string) ([]Fact, error) {
	xcode, err := macroot.Role(declared)
	if err != nil {
		return nil, err
	}
	facts := []Fact{{"xcode", declared, xcode.Version, xcode.Version == declared}}
	selection := Fact{Name: XcodeSelection, Declared: xcode.Developer}
	if selected, err := macroot.Selection(); err == nil {
		selection.Observed = selected
		if at, err := macroot.At(selected); err == nil {
			selection.Observed, selection.Matches = at.Developer, at.Developer == xcode.Developer
		}
	}
	return append(append(facts, selection), MacCapabilities(ctx)...), nil
}
