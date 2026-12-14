package process

import (
	"fmt"
	"os"
	"os/exec"
	"runtime"
	"strings"
	"testing"
	"unsafe"

	"golang.org/x/sys/unix"
)

// A successful filter replaces the child with the probe. A synchronization
// failure must leave it in the original process.
const socketFilterRole = "COLLIDER_SOCKET_FILTER_TEST_ROLE"

func TestMain(m *testing.M) {
	switch os.Getenv(socketFilterRole) {
	case "filter", "conflict":
		if os.Getenv(socketFilterRole) == "conflict" {
			holdConflictingThread()
		}
		os.Setenv(socketFilterRole, "probe")
		err := RunSocketFiltered([]string{os.Args[0]})
		fmt.Fprintln(os.Stderr, err)
		os.Exit(127)
	case "probe":
		for _, family := range []struct {
			name   string
			domain int
			kind   int
		}{
			{"unix", unix.AF_UNIX, unix.SOCK_STREAM},
			{"netlink", unix.AF_NETLINK, unix.SOCK_RAW},
			{"inet", unix.AF_INET, unix.SOCK_STREAM},
			{"inet6", unix.AF_INET6, unix.SOCK_DGRAM},
			{"packet", unix.AF_PACKET, unix.SOCK_RAW},
		} {
			fd, err := unix.Socket(family.domain, family.kind, 0)
			if err == nil {
				unix.Close(fd)
			}
			fmt.Printf("%s=%v\n", family.name, err)
		}
		os.Exit(0)
	}
	os.Exit(m.Run())
}

// Give one thread a separate filter tree so the kernel rejects TSYNC
// with that thread's ID and a zero errno. Keep it alive until child exit.
func holdConflictingThread() {
	ready := make(chan struct{})
	go func() {
		runtime.LockOSThread()
		if err := unix.Prctl(unix.PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0); err != nil {
			panic(err)
		}
		filter := socketFilter()
		program := unix.SockFprog{Len: uint16(len(filter)), Filter: &filter[0]}
		// The kernel copies the program during this thread-local install.
		_, _, errno := unix.Syscall(unix.SYS_SECCOMP, unix.SECCOMP_SET_MODE_FILTER,
			0, uintptr(unsafe.Pointer(&program)))
		runtime.KeepAlive(filter)
		if errno != 0 {
			panic(errno)
		}
		fmt.Println(unix.Gettid())
		close(ready)
		select {}
	}()
	<-ready
}

func TestSocketFilterStopsBeforeExecOnSyncFailure(t *testing.T) {
	child := exec.CommandContext(t.Context(), os.Args[0])
	child.Env = append(os.Environ(), socketFilterRole+"=conflict")
	output, err := child.CombinedOutput()
	var held, refused int
	_, scanErr := fmt.Sscanf(string(output), "%d\ninstall the socket filter: thread %d did not synchronize\n", &held, &refused)
	if child.ProcessState == nil || child.ProcessState.ExitCode() != 127 || scanErr != nil || held != refused {
		t.Fatalf("expected the filter to stop at the conflicting thread, got %v\n%s", err, output)
	}
}

func TestSocketFilterRefusesTheNetworkAndKeepsLocalSockets(t *testing.T) {
	for range 8 {
		t.Run("concurrent start", func(t *testing.T) {
			t.Parallel()
			probeSocketFilter(t)
		})
	}
}

func probeSocketFilter(t *testing.T) {
	probe := exec.CommandContext(t.Context(), os.Args[0])
	probe.Env = append(os.Environ(), socketFilterRole+"=filter")
	output, err := probe.CombinedOutput()
	if err != nil {
		t.Fatalf("probe: %v\n%s", err, output)
	}
	refused := unix.EAFNOSUPPORT.Error()
	for _, want := range []string{
		"unix=<nil>", "netlink=<nil>",
		"inet=" + refused, "inet6=" + refused, "packet=" + refused,
	} {
		if !strings.Contains(string(output), want+"\n") {
			t.Errorf("probe reported\n%s\nwithout %q", output, want)
		}
	}
}
