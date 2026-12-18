package process

import (
	"fmt"
	"net"
	"os"
	"os/user"
	"path/filepath"
	"strings"
	"testing"
)

// confined runs a command inside root and returns what it wrote.
func confined(root *Root, path string, args ...string) (string, error) {
	// The package's directory, where the test runs, is none of the root's.
	output, err := Command{Path: path, Args: args, Dir: "/", Env: []string{"PATH=/usr/bin:/bin"}, Isolated: true, Root: root}.Exec().CombinedOutput()
	return strings.TrimSpace(string(output)), err
}

// held writes a file of the host and returns its path.
func held(t *testing.T, directory, name string) string {
	t.Helper()
	path := filepath.Join(directory, name)
	if err := os.WriteFile(path, []byte(name), 0755); err != nil {
		t.Fatal(err)
	}
	return path
}

func TestAProfileShowsWhatTheRootDeclaresAndTheSystem(t *testing.T) {
	declared, own, host := t.TempDir(), t.TempDir(), t.TempDir()
	source, other := held(t, declared, "source"), held(t, host, "other")
	root := (&Root{}).Read(declared).Write(own)

	if output, err := confined(root, "/bin/cat", source); err != nil || output != "source" {
		t.Fatalf("a declared file read %q: %v", output, err)
	}
	if output, err := confined(root, "/bin/cat", other); err == nil {
		t.Fatalf("a file the root does not declare was read: %q", output)
	}
	for _, path := range []string{"/etc/hosts", filepath.Join(os.Getenv("HOME"), ".CFUserTextEncoding"), "/Library/Preferences"} {
		if _, err := os.Stat(path); err != nil {
			continue
		}
		if output, err := confined(root, "/bin/cat", path); err == nil {
			t.Errorf("the host's %s was read: %q", path, output)
		}
		if output, err := confined(root, "/bin/ls", path); err == nil {
			t.Errorf("the host's %s was listed: %q", path, output)
		}
	}
	if output, err := confined(root, "/bin/ls", "/usr/local"); err == nil {
		t.Errorf("the host's directory under the system volume was listed: %q", output)
	}
	if output, err := confined(root, "/bin/ls", "/usr/bin/true", "/System/Library/CoreServices/SystemVersion.plist"); err != nil {
		t.Errorf("the system volume was not read: %v: %s", err, output)
	}
}

func TestAProfileLetsACommandWriteOnlyItsOwnDirectories(t *testing.T) {
	declared, own := t.TempDir(), t.TempDir()
	root := (&Root{}).Read(declared).Write(own)
	if output, err := confined(root, "/bin/sh", "-c", "echo written > "+filepath.Join(own, "out")); err != nil {
		t.Fatalf("a command did not write its own directory: %v: %s", err, output)
	}
	if data, err := os.ReadFile(filepath.Join(own, "out")); err != nil || string(data) != "written\n" {
		t.Fatalf("the written file holds %q: %v", data, err)
	}
	for _, directory := range []string{declared, t.TempDir()} {
		target := filepath.Join(directory, "out")
		if output, err := confined(root, "/usr/bin/touch", target); err == nil {
			t.Errorf("a command wrote %s, which is not its own: %s", target, output)
		}
		if _, err := os.Stat(target); err == nil {
			t.Errorf("%s exists", target)
		}
	}
}

func TestAProfileStartsOnlyProgramsTheRootHolds(t *testing.T) {
	declared, host := t.TempDir(), t.TempDir()
	for _, directory := range []string{declared, host} {
		if err := os.WriteFile(filepath.Join(directory, "tool"), []byte("#!/bin/sh\necho \"$1\"\n"), 0755); err != nil {
			t.Fatal(err)
		}
	}
	root := (&Root{}).Read(declared)
	if output, err := confined(root, filepath.Join(declared, "tool"), "ran"); err != nil || output != "ran" {
		t.Fatalf("a declared program wrote %q: %v", output, err)
	}
	if output, err := confined(root, filepath.Join(host, "tool"), "ran"); err == nil {
		t.Fatalf("a program only the host holds ran: %q", output)
	}
	// A shell inside the root finds it no more than the root's own start.
	if output, err := confined(root, "/bin/sh", "-c", filepath.Join(host, "tool")+" ran"); err == nil {
		t.Fatalf("a program only the host holds ran from a shell: %q", output)
	}
}

func TestAProfileReachesNoNetwork(t *testing.T) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	go func() {
		for {
			connection, err := listener.Accept()
			if err != nil {
				return
			}
			connection.Close()
		}
	}()
	port := fmt.Sprint(listener.Addr().(*net.TCPAddr).Port)
	arguments := []string{"-z", "-w", "2", "127.0.0.1", port}
	if output, err := (Command{Path: "/usr/bin/nc", Args: arguments}).Exec().CombinedOutput(); err != nil {
		t.Fatalf("the listener is not reachable from the host: %v: %s", err, output)
	}
	if output, err := confined(&Root{}, "/usr/bin/nc", arguments...); err == nil {
		t.Fatalf("a confined command connected: %s", output)
	}
}

func TestAProfileReachesOnlyTheServicesItNames(t *testing.T) {
	account, err := user.Current()
	if err != nil {
		t.Fatal(err)
	}
	// The account's name comes from the directory service: without it a
	// program has the number alone.
	if output, err := confined(&Root{}, "/usr/bin/id", "-un"); err == nil && output == account.Username {
		t.Fatalf("a confined command read the account's name with no service: %q", output)
	}
	named := &Root{Services: []Service{{Name: "com.apple.system.opendirectoryd.libinfo", Reason: "the test reads the account's name"}}}
	if output, err := confined(named, "/usr/bin/id", "-un"); err != nil || output != account.Username {
		t.Fatalf("a command that names the directory service read %q: %v", output, err)
	}
}

func TestAProfileNamesTheDirectoryAPathResolvesTo(t *testing.T) {
	directory := t.TempDir()
	actual := filepath.Join(directory, "actual")
	if err := os.Mkdir(actual, 0755); err != nil {
		t.Fatal(err)
	}
	source := held(t, actual, "source")
	link := filepath.Join(directory, "link")
	if err := os.Symlink(actual, link); err != nil {
		t.Fatal(err)
	}
	root := (&Root{}).Read(link)
	for _, path := range []string{source, filepath.Join(link, "source")} {
		if output, err := confined(root, "/bin/cat", path); err != nil || output != "source" {
			t.Errorf("%s under a root that names its directory through a link read %q: %v", path, output, err)
		}
	}
}

func TestACommandInARootNoProfileRealizesFailsToStart(t *testing.T) {
	for name, root := range map[string]*Root{
		"trees":        {Trees: []string{t.TempDir()}},
		"network":      {Network: true},
		"another path": {Binds: []Bind{{Source: t.TempDir(), Target: "/opt/elsewhere"}}},
	} {
		if output, err := confined(root, "/usr/bin/true"); err == nil {
			t.Errorf("a command ran in a root with %s: %s", name, output)
		}
	}
	command := Command{Path: "/usr/bin/true", Isolated: true, Root: &Root{}, Mounts: []Mount{{Target: "/tmp"}}}
	if err := command.Exec().Run(); err == nil {
		t.Error("a command ran with a mount no Mac makes")
	}
}
