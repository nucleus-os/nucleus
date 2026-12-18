package process

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
)

// A Mac has no mount namespace, so a root there is a Seatbelt profile that
// sandbox-exec applies to the command. The profile denies by default and
// allows what the root declares, each at the path the host holds it: the
// signed system volume stands where a Linux root layers its trees, and a
// bind names one path, because nothing can show a file at another.

// Service is a Mach service a macOS command looks up, with the reason it
// needs what no build does.
type Service struct {
	Name, Reason string
}

// sandboxExec applies a profile to one command and everything it starts.
const sandboxExec = "/usr/bin/sandbox-exec"

// sealed are the directories of the signed system volume, which every Mac
// of one system build holds alike.
var sealed = []string{"/System", "/bin", "/sbin", "/usr"}

// hostOwned lies under a sealed directory on the data volume, where the
// host's administrator installs what no other Mac holds.
var hostOwned = []string{"/usr/local"}

// links are the names the system volume gives directories of the data
// volume. A program that names a path through one reads the link.
var links = []string{"/etc", "/tmp", "/var"}

// devices are the character devices every program may read and write: the
// null device, and the one the dynamic loader registers probes with.
var devices = []string{"/dev/null", "/dev/dtracehelper"}

// sources are the files every program may read besides: the kernel's
// generators, the list of its own open files, and the name of the shell
// /bin/sh starts.
var sources = []string{"/dev/zero", "/dev/random", "/dev/urandom", "/dev/fd", "/private/var/select/sh"}

// unanswered are the services every program of the system asks for and
// does without: the account's record and groups, the per-user directories,
// the log, notifications, analytics, and the services Foundation consults
// about a file's volume, type and quarantine. The profile refuses them
// without a report, so a failure's denials name what the action lacked and
// not what every program is refused. Refused the per-user directories,
// Foundation keeps its temporary files in the directory TMPDIR names.
var unanswered = []string{
	"com.apple.CoreServices.coreservicesd",
	"com.apple.DiskArbitration.diskarbitrationd",
	"com.apple.analyticsd",
	"com.apple.bsd.dirhelper",
	"com.apple.coreservices.quarantine-resolver",
	"com.apple.logd",
	"com.apple.lsd.mapdb",
	"com.apple.lsd.modifydb",
	"com.apple.system.notification_center",
	"com.apple.system.opendirectoryd.libinfo",
	"com.apple.system.opendirectoryd.membership",
}

// unread are the host's files every program asks for and does without: the
// account database behind the services above, the time zone database,
// which a fixed TZ of UTC never needs, the machine's preferences, and the
// terminal, which a shell opens and no action has.
var unread = []string{
	"/private/etc/passwd",
	"/private/etc/group",
	"/private/var/db/timezone",
	"/Library/Preferences/.GlobalPreferences.plist",
	"/dev/tty",
}

// Profile returns the Seatbelt profile that realizes the root on macOS.
// The kernel's report of each denial carries report, which names the
// command among everything else the profile's log holds.
//
// The profile allows reading and executing the sealed system volume and
// each bind, writing each writable bind, and looking up each service. It
// allows nothing else: no other file of the host, no network and no other
// service. A rule names the path the kernel resolves a file to, so each
// bind is resolved first.
func (root Root) Profile(report string) (string, error) {
	if len(root.Trees) > 0 {
		return "", errors.New("a macOS root layers no trees: the system volume stands in their place")
	}
	if root.Network {
		return "", errors.New("a macOS root reaches no network")
	}
	var reads, writes, named []string
	for _, bind := range root.Binds {
		if bind.Source != bind.Target {
			return "", fmt.Errorf("a macOS root shows %s only where the host holds it, not at %s", bind.Source, bind.Target)
		}
		if !filepath.IsAbs(bind.Target) {
			return "", fmt.Errorf("a root binds absolute paths, not %s", bind.Target)
		}
		path, err := resolve(bind.Target)
		if err != nil {
			return "", err
		}
		reads = append(reads, path)
		if bind.Writable {
			writes = append(writes, path)
		}
		named = append(named, path)
		named = append(named, spellings(bind.Target)...)
	}
	message := ""
	if report != "" {
		message = " (with message " + quote(report) + ")"
	}
	var text strings.Builder
	rule := func(format string, args ...any) { fmt.Fprintf(&text, format+"\n", args...) }
	rule("(version 1)")
	rule("(deny default%s)", message)
	rule("(allow process-fork)")
	rule("(allow signal (target same-sandbox))")
	rule("(allow sysctl-read)")
	rule("(deny system-info (with no-report))")
	// A later rule decides where two match, so the host's directory under
	// the system volume is refused after the volume is allowed, and a bind
	// inside it is allowed after that.
	rule("(allow file-read* process-exec* (literal \"/\")%s)", filters("subpath", sealed))
	rule("(deny file-read* process-exec*%s%s)", filters("subpath", hostOwned), message)
	rule("(deny file-read*%s (with no-report))", filters("subpath", unread))
	rule("(deny mach-lookup%s (with no-report))", filters("global-name", unanswered))
	if len(reads) > 0 {
		rule("(allow file-read* process-exec*%s)", filters("subpath", reads))
	}
	// A program that resolves a path asks about each directory above it.
	named = append(named, links...)
	named = append(named, devices...)
	named = append(named, sources...)
	rule("(allow file-read-metadata%s)", filters("literal", ancestors(named)))
	rule("(allow file-read* file-write-data file-ioctl%s)", filters("literal", devices))
	rule("(allow file-read*%s)", filters("literal", sources))
	if len(writes) > 0 {
		rule("(allow file-write*%s)", filters("subpath", writes))
	}
	for _, service := range root.Services {
		if service.Name == "" || service.Reason == "" {
			return "", fmt.Errorf("a root names each service with its reason, not %q for %q", service.Name, service.Reason)
		}
		rule("(allow mach-lookup (global-name %s)) ; %s", quote(service.Name), strings.ReplaceAll(service.Reason, "\n", " "))
	}
	return text.String(), nil
}

// confine returns command wrapped in the root's profile. A root no profile
// realizes fails the command when it starts.
func (root Root) confine(command Command) *exec.Cmd {
	profile, err := root.Profile(command.Report)
	if err == nil && len(command.Mounts) > 0 {
		err = errors.New("a macOS root mounts nothing")
	}
	if err != nil {
		cmd := exec.Command(command.Path, command.Args...)
		cmd.Err = fmt.Errorf("confine %s: %w", command.Path, err)
		return cmd
	}
	arguments := []string{"-p", profile}
	// The system purges the loader's variables from the environment of a
	// program it protects, which sandbox-exec is, so a command would start
	// without the library paths it was given. env sets them again inside
	// the profile, where the command inherits them.
	var loader []string
	for _, variable := range command.Env {
		if strings.HasPrefix(variable, "DYLD_") {
			loader = append(loader, variable)
		}
	}
	if len(loader) > 0 {
		arguments = append(append(arguments, "/usr/bin/env"), loader...)
	}
	return exec.Command(sandboxExec, append(append(arguments, command.Path), command.Args...)...)
}

// resolve returns the path the kernel resolves path to. What does not
// exist yet resolves as far as its directories do.
func resolve(path string) (string, error) {
	path = filepath.Clean(path)
	rest := ""
	for {
		resolved, err := filepath.EvalSymlinks(path)
		if err == nil {
			return filepath.Join(resolved, rest), nil
		}
		if !os.IsNotExist(err) || path == string(filepath.Separator) {
			return "", fmt.Errorf("resolve %s: %w", path, err)
		}
		rest = filepath.Join(filepath.Base(path), rest)
		path = filepath.Dir(path)
	}
}

// spellings are the names a program asks the kernel about when it resolves
// path as written: each directory on the way and each link among them, as
// the kernel names it, which is under the resolved directory that holds it.
func spellings(path string) []string {
	var found []string
	for path = filepath.Clean(path); path != string(filepath.Separator); path = filepath.Dir(path) {
		if directory, err := resolve(filepath.Dir(path)); err == nil {
			found = append(found, filepath.Join(directory, filepath.Base(path)))
		}
	}
	return found
}

// ancestors are each of paths and the directories above it, the root left
// out, sorted.
func ancestors(paths []string) []string {
	var found []string
	for _, path := range paths {
		for path = filepath.Clean(path); path != string(filepath.Separator) && path != "."; path = filepath.Dir(path) {
			found = append(found, path)
		}
	}
	slices.Sort(found)
	return slices.Compact(found)
}

// filters names each of values to the profile as one kind of filter.
func filters(kind string, values []string) string {
	var text strings.Builder
	for _, value := range values {
		fmt.Fprintf(&text, " (%s %s)", kind, quote(value))
	}
	return text.String()
}

// quote writes a string as the profile's language reads it.
func quote(value string) string {
	return `"` + strings.NewReplacer(`\`, `\\`, `"`, `\"`).Replace(value) + `"`
}
