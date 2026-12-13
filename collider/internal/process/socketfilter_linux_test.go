package process

import (
	"fmt"
	"os"
	"os/exec"
	"strings"
	"testing"

	"golang.org/x/sys/unix"
)

// The test binary plays both roles: with this variable set to "filter" it
// installs the filter and re-executes itself as the "probe", which reports
// the socket families it may open.
const socketFilterRole = "COLLIDER_SOCKET_FILTER_TEST_ROLE"

func TestMain(m *testing.M) {
	switch os.Getenv(socketFilterRole) {
	case "filter":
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
