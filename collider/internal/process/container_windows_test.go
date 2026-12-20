package process

import (
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"golang.org/x/sys/windows"
)

// TestMain is Collider's main for a contained run, and the command it
// contains.
func TestMain(m *testing.M) {
	if len(os.Args) > 1 && os.Args[1] == ContainerArgument {
		status, err := RunContained(os.Args[2:])
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(127)
		}
		os.Exit(status)
	}
	if len(os.Args) > 2 && os.Args[1] == "contained" {
		if err := attempt(os.Args[2], os.Args[3:]...); err != nil {
			fmt.Println(err)
			os.Exit(3)
		}
		os.Exit(0)
	}
	os.Exit(m.Run())
}

func attempt(what string, arguments ...string) error {
	switch what {
	case "read":
		data, err := os.ReadFile(arguments[0])
		fmt.Print(string(data))
		return err
	case "list":
		_, err := os.ReadDir(arguments[0])
		return err
	case "write":
		return os.WriteFile(arguments[0], []byte("written"), 0644)
	case "replace":
		if err := os.WriteFile(arguments[0]+".new", []byte("replaced"), 0644); err != nil {
			return err
		}
		return os.Rename(arguments[0]+".new", arguments[0])
	case "remove":
		return os.Remove(arguments[0])
	case "scratch":
		file, err := os.CreateTemp("", "")
		if err == nil {
			err = file.Close()
		}
		return err
	case "variable":
		fmt.Print(os.Getenv(arguments[0]))
		return nil
	case "locate":
		file, err := os.Open(arguments[0])
		if err != nil {
			return err
		}
		defer file.Close()
		buffer := make([]uint16, 1024)
		if _, err := windows.GetFinalPathNameByHandle(windows.Handle(file.Fd()), &buffer[0], uint32(len(buffer)), 0); err != nil {
			return fmt.Errorf("final path: %w", err)
		}
		fmt.Print(strings.TrimPrefix(windows.UTF16ToString(buffer), `\\?\`))
		if _, err := windows.GetLongPathName(windows.StringToUTF16Ptr(arguments[0]), &buffer[0], uint32(len(buffer))); err != nil {
			return fmt.Errorf("long path: %w", err)
		}
		return nil
	case "connect":
		connection, err := net.DialTimeout("tcp", arguments[0], 3*time.Second)
		if err == nil {
			connection.Close()
		}
		return err
	case "start":
		// What a contained command starts is contained.
		output, err := exec.Command(os.Args[0], append([]string{"contained"}, arguments...)...).CombinedOutput()
		fmt.Print(string(output))
		return err
	}
	return errors.New("no attempt " + what)
}

// needsContainer skips a test where the system makes no AppContainer.
func needsContainer(t *testing.T) {
	t.Helper()
	if windows.NewLazySystemDLL("ntdll.dll").NewProc("wine_get_version").Find() == nil {
		t.Skip("Wine has no AppContainer")
	}
}

// inContainer runs an attempt inside root, which also shows this program.
func inContainer(t *testing.T, root *Root, arguments ...string) (string, error) {
	t.Helper()
	needsContainer(t)
	program, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	directory := t.TempDir()
	root = root.With(Bind{Source: program, Target: program}, Bind{Source: directory, Target: directory, Writable: true})
	command := Command{Path: program, Args: append([]string{"contained"}, arguments...), Dir: directory, Isolated: true, Root: root,
		Env: []string{"SystemRoot=" + os.Getenv("SystemRoot"), "LOCALAPPDATA=" + directory}}
	output, err := command.Exec().CombinedOutput()
	return strings.TrimSpace(string(output)), err
}

func held(t *testing.T, directory, name string) string {
	t.Helper()
	path := filepath.Join(directory, name)
	if err := os.WriteFile(path, []byte(name), 0644); err != nil {
		t.Fatal(err)
	}
	return path
}

func TestAContainerShowsWhatTheRootDeclares(t *testing.T) {
	declared, own, host := t.TempDir(), t.TempDir(), t.TempDir()
	source, other, output := held(t, declared, "source"), held(t, host, "other"), held(t, own, "output")
	root := (&Root{}).Read(declared).Write(own)
	allowed := func(want string, arguments ...string) {
		t.Helper()
		if got, err := inContainer(t, root, arguments...); err != nil || got != want {
			t.Errorf("%v: %q, %v", arguments, got, err)
		}
	}
	denied := func(arguments ...string) {
		t.Helper()
		got, err := inContainer(t, root, arguments...)
		var exit *exec.ExitError
		if !errors.As(err, &exit) || exit.ExitCode() != 3 || !strings.Contains(got, "denied") {
			t.Errorf("%v: %q, %v", arguments, got, err)
		}
	}
	allowed("source", "read", source)
	allowed("source", "start", "read", source)
	allowed("", "list", filepath.Dir(declared))
	allowed("", "list", filepath.VolumeName(declared)+`\`)
	denied("read", other)
	denied("start", "read", other)
	denied("write", source)
	denied("remove", source)
	denied("write", filepath.Join(host, "new"))

	allowed("", "write", filepath.Join(own, "new"))
	allowed("written", "read", filepath.Join(own, "new"))
	allowed("", "replace", output)
	allowed("replaced", "read", output)
	allowed("", "remove", output)

	// A file that arrives after the access list was written is readable too.
	allowed("later", "read", held(t, declared, "later"))
}

// The system lets whoever starts a program read it, and that is Collider,
// outside the container.
func TestAContainerStartsOnlyADeclaredProgram(t *testing.T) {
	program, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	system := filepath.Join(os.Getenv("SystemRoot"), "System32", "cmd.exe")
	holder := []Bind{{Source: strings.ToUpper(filepath.Dir(program))}}
	for _, c := range []struct {
		binds    []Bind
		program  string
		declared bool
	}{
		{[]Bind{{Source: program}}, program, true},
		{holder, program, true},
		{nil, system, true},
		{nil, program, false},
		{holder, filepath.Dir(program) + "-other.exe", false},
		{holder, filepath.Join(filepath.Dir(program), "..", "other.exe"), false},
		{holder, filepath.Base(program), false},
	} {
		if err := declares(c.binds, c.program); (err == nil) != c.declared {
			t.Errorf("%s with %v: %v", c.program, c.binds, err)
		}
	}
	command := Command{Path: program, Args: []string{"contained", "variable", "TEMP"}, Dir: t.TempDir(), Isolated: true, Root: &Root{}, Env: os.Environ()}
	if output, err := command.Exec().CombinedOutput(); err == nil || !strings.Contains(string(output), "does not declare") {
		t.Errorf("an undeclared program: %q, %v", output, err)
	}
}

func TestAContainerKeepsItsEnvironmentAndNamesItsFiles(t *testing.T) {
	declared := t.TempDir()
	source := held(t, declared, "source")
	root := (&Root{}).Read(declared)
	located, err := inContainer(t, root, "locate", source)
	if err != nil || !strings.EqualFold(filepath.Base(located), "source") || filepath.VolumeName(located) == "" {
		t.Errorf("a file locates itself as %q, %v", located, err)
	}
	for _, name := range []string{"TEMP", "TMP"} {
		directory, err := inContainer(t, root, "variable", name)
		if err != nil || !strings.Contains(directory, t.Name()) {
			t.Errorf("%s is %q, %v", name, directory, err)
		}
		if output, err := inContainer(t, root, "scratch"); err != nil {
			t.Errorf("a temporary file: %q, %v", output, err)
		}
	}
}

func TestAContainerReachesNoNetwork(t *testing.T) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	output, err := inContainer(t, &Root{}, "connect", listener.Addr().String())
	var exit *exec.ExitError
	if !errors.As(err, &exit) || exit.ExitCode() != 3 {
		t.Errorf("connecting to the host's port: %q, %v", output, err)
	}
}

// Windows keeps the names of the files on some drives from every container.
// A command that fails there says so, and one that fails elsewhere does not.
func TestAFailureSaysWhenItsDriveNamesNoFiles(t *testing.T) {
	needsContainer(t)
	directories := []string{t.TempDir()}
	// A checkout can be on another drive than the account's files.
	if workspace, err := os.Getwd(); err != nil {
		t.Fatal(err)
	} else if directory, err := os.MkdirTemp(workspace, "container"); err != nil {
		t.Fatal(err)
	} else {
		t.Cleanup(func() { os.RemoveAll(directory) })
		directories = append(directories, directory)
	}
	for _, directory := range directories {
		source := held(t, directory, "source")
		root := (&Root{}).Read(directory)
		located, err := inContainer(t, root, "locate", source)
		refused := err != nil && strings.Contains(located, "final path") && strings.Contains(located, "denied")
		if err != nil && !refused {
			t.Errorf("a file on %s: %q, %v", filepath.VolumeName(directory), located, err)
		}
		output, err := inContainer(t, root, "fail")
		if err == nil || strings.Contains(output, "names no file on "+strings.ToUpper(filepath.VolumeName(directory))) != refused {
			t.Errorf("a failure on %s, whose names are refused: %t, says %q, %v", filepath.VolumeName(directory), refused, output, err)
		}
	}
}
