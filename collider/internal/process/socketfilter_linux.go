package process

import (
	"fmt"
	"os"
	"os/exec"
	"runtime"
	"syscall"
	"unsafe"

	"golang.org/x/sys/unix"
)

// socketFilter is a seccomp program that refuses every socket(2) family but
// AF_UNIX and AF_NETLINK with EAFNOSUPPORT, and every x32 system call. It
// keeps a command off the network while leaving it in the host's network
// namespace, where it hears the kernel's and udev's device events. Sockets
// an io_uring makes itself escape it; it guards against a test reaching the
// network, not against one evading the guard.
func socketFilter() []unix.SockFilter {
	const (
		arch      = 4  // offsetof(struct seccomp_data, arch)
		number    = 0  // offsetof(struct seccomp_data, nr)
		argument0 = 16 // offsetof(struct seccomp_data, args[0]), its low half
		x32       = 0x4000_0000
	)
	load := func(offset uint32) unix.SockFilter {
		return unix.SockFilter{Code: unix.BPF_LD | unix.BPF_W | unix.BPF_ABS, K: offset}
	}
	jump := func(code uint16, value uint32, whenTrue, whenFalse uint8) unix.SockFilter {
		return unix.SockFilter{Code: unix.BPF_JMP | code | unix.BPF_K, K: value, Jt: whenTrue, Jf: whenFalse}
	}
	ret := func(value uint32) unix.SockFilter {
		return unix.SockFilter{Code: unix.BPF_RET | unix.BPF_K, K: value}
	}
	refuse := ret(unix.SECCOMP_RET_ERRNO | uint32(unix.EAFNOSUPPORT))
	allow := ret(unix.SECCOMP_RET_ALLOW)
	return []unix.SockFilter{
		load(arch),
		jump(unix.BPF_JEQ, unix.AUDIT_ARCH_X86_64, 1, 0),
		refuse, // another architecture's system calls
		load(number),
		jump(unix.BPF_JGE, x32, 0, 1),
		refuse,
		jump(unix.BPF_JEQ, unix.SYS_SOCKET, 1, 0),
		allow,
		load(argument0),
		jump(unix.BPF_JEQ, unix.AF_UNIX, 2, 0),
		jump(unix.BPF_JEQ, unix.AF_NETLINK, 1, 0),
		refuse,
		allow,
	}
}

// RunSocketFiltered installs the socket filter on this process, then
// replaces it with the command args name. It returns only on failure.
func RunSocketFiltered(args []string) error {
	if runtime.GOARCH != "amd64" {
		return fmt.Errorf("the socket filter is written for x86_64, not %s", runtime.GOARCH)
	}
	if len(args) == 0 {
		return fmt.Errorf("no command to run")
	}
	path, err := exec.LookPath(args[0])
	if err != nil {
		return err
	}
	// no_new_privs applies to the calling thread. Keep the goroutine on
	// that thread through seccomp and exec, including across Go syscalls.
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	if err := unix.Prctl(unix.PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0); err != nil {
		return fmt.Errorf("set no_new_privs: %w", err)
	}
	filter := socketFilter()
	program := unix.SockFprog{Len: uint16(len(filter)), Filter: &filter[0]}
	// TSYNC applies the filter to every thread of the Go runtime, not only
	// the one making the call.
	result, _, errno := unix.Syscall(unix.SYS_SECCOMP, unix.SECCOMP_SET_MODE_FILTER,
		unix.SECCOMP_FILTER_FLAG_TSYNC, uintptr(unsafe.Pointer(&program)))
	runtime.KeepAlive(filter)
	if errno != 0 {
		return fmt.Errorf("install the socket filter: %w", errno)
	}
	// TSYNC can report a thread that could not synchronize as a
	// positive result with no errno. Only zero installed the filter.
	if result != 0 {
		return fmt.Errorf("install the socket filter: thread %d did not synchronize", result)
	}
	return syscall.Exec(path, args, os.Environ())
}
