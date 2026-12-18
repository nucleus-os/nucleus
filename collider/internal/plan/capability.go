package plan

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
)

// What the Linux role asks of a host. Every program and file a build
// action reads is a pinned input, which the action finds in a root that
// bubblewrap makes of the environment's trees; the root itself needs the
// host's bubblewrap, the kernel's unprivileged user namespaces and, where
// AppArmor restricts those, a profile that grants them to bubblewrap. A
// test that starts sessions runs in a unit of the user's service manager.
const (
	Bubblewrap     = "bubblewrap"
	UserNamespaces = "user namespaces"
	SandboxProfile = "bubblewrap's AppArmor profile"
	ServiceManager = "user service manager"
)

// layering is the first bubblewrap that overlays directories, which is how
// a root joins its trees.
var layering = [3]int{0, 11, 0}

// host reads the facts a capability is judged by. Tests substitute it.
type host struct {
	// bubblewrap returns what bwrap --version prints, and false when the
	// host has none.
	bubblewrap func(ctx context.Context) (string, bool)
	// setting returns a kernel setting under /proc/sys, and false when
	// the kernel has none of that name.
	setting func(name string) (string, bool)
	// enters reports whether bubblewrap can start a command in new
	// namespaces.
	enters func(ctx context.Context) bool
	// manager reports whether the user's service manager answers.
	manager func() bool
}

var thisHost = host{
	bubblewrap: func(ctx context.Context) (string, bool) {
		output, err := exec.CommandContext(ctx, "bwrap", "--version").Output()
		return strings.TrimSpace(string(output)), err == nil
	},
	setting: func(name string) (string, bool) {
		data, err := os.ReadFile(filepath.Join("/proc/sys", name))
		return strings.TrimSpace(string(data)), err == nil
	},
	enters: func(ctx context.Context) bool {
		return exec.CommandContext(ctx, "bwrap", "--unshare-all", "--die-with-parent", "--ro-bind", "/", "/", "--", "true").Run() == nil
	},
	manager: func() bool {
		// The manager's private socket, which systemd-run --user reaches.
		info, err := os.Stat(filepath.Join(os.Getenv("XDG_RUNTIME_DIR"), "systemd", "private"))
		return os.Getenv("XDG_RUNTIME_DIR") != "" && err == nil && info.Mode()&os.ModeSocket != 0
	},
}

// Capabilities compares what the Linux role asks of a host with this one.
func Capabilities(ctx context.Context) []Fact { return thisHost.capabilities(ctx) }

func (host host) capabilities(ctx context.Context) []Fact {
	version, installed := host.bubblewrap(ctx)
	version = strings.TrimPrefix(version, "bubblewrap ")
	bubblewrap := Fact{Name: Bubblewrap, Declared: fmt.Sprintf("%d.%d.%d or later", layering[0], layering[1], layering[2])}
	if installed {
		bubblewrap.Observed, bubblewrap.Matches = version, layers(version)
	}

	namespaces := Fact{Name: UserNamespaces, Declared: "enabled", Observed: "enabled", Matches: true}
	if limit, ok := host.setting("user/max_user_namespaces"); ok && limit == "0" {
		namespaces.Observed, namespaces.Matches = "disabled by user.max_user_namespaces", false
	} else if allowed, ok := host.setting("kernel/unprivileged_userns_clone"); ok && allowed == "0" {
		namespaces.Observed, namespaces.Matches = "disabled by kernel.unprivileged_userns_clone", false
	}

	profile := Fact{Name: SandboxProfile, Declared: "grants user namespaces"}
	restricted, _ := host.setting("kernel/apparmor_restrict_unprivileged_userns")
	switch {
	case restricted != "1":
		profile.Observed, profile.Matches = "not required", true
	case !installed:
		profile.Observed = "unchecked without " + Bubblewrap
	case !namespaces.Matches:
		profile.Observed = "unchecked without " + UserNamespaces
	case host.enters(ctx):
		profile.Observed, profile.Matches = profile.Declared, true
	default:
		profile.Observed = "denies user namespaces"
	}

	manager := Fact{Name: ServiceManager, Declared: "running", Observed: "not running"}
	if host.manager() {
		manager.Observed, manager.Matches = "running", true
	}
	return []Fact{bubblewrap, namespaces, profile, manager}
}

// layers reports whether a bubblewrap of this version overlays directories.
func layers(version string) bool {
	parts := strings.SplitN(version, ".", 3)
	for index, least := range layering {
		// A component the version leaves out is zero.
		number := 0
		if index < len(parts) {
			digits := parts[index]
			if end := strings.IndexFunc(digits, func(r rune) bool { return r < '0' || r > '9' }); end >= 0 {
				digits = digits[:end]
			}
			var err error
			if number, err = strconv.Atoi(digits); err != nil {
				return false
			}
		}
		if number != least {
			return number > least
		}
	}
	return true
}

// Remedy says how a host gains a capability it lacks.
func Remedy(capability string) string {
	switch capability {
	case Bubblewrap:
		return fmt.Sprintf("Install bubblewrap %d.%d.%d or later as /usr/bin/bwrap, from the host's packages.", layering[0], layering[1], layering[2])
	case UserNamespaces:
		return "Enable unprivileged user namespaces: set user.max_user_namespaces above 0 and, where the kernel has it, kernel.unprivileged_userns_clone to 1."
	case SandboxProfile:
		return "AppArmor restricts unprivileged user namespaces and grants bwrap none: load a profile that does, as Ubuntu's apparmor package does with bwrap-userns-restrict."
	case ServiceManager:
		return "Start the user's service manager, which tests that start sessions run in: sudo loginctl enable-linger \"$USER\"."
	}
	return ""
}

// sandboxed reports why this host cannot start a build action's root, or
// nil when it can. A test's unit asks for the service manager where it
// starts, so a host without one still builds.
func sandboxed(ctx context.Context) error {
	var lacking []string
	for _, fact := range Capabilities(ctx) {
		if !fact.Matches && fact.Name != ServiceManager {
			observed := fact.Observed
			if observed == "" {
				observed = "missing"
			}
			lacking = append(lacking, fmt.Sprintf("%s: %s. %s", fact.Name, observed, Remedy(fact.Name)))
		}
	}
	if len(lacking) == 0 {
		return nil
	}
	return fmt.Errorf("this host cannot start the Linux role's build actions:\n  %s\ncollider setup reports every capability", strings.Join(lacking, "\n  "))
}
