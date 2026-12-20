//go:build unix

package supervise

import (
	"fmt"
	"os"
	"os/exec"
	"os/signal"
	"syscall"
	"unsafe"
)

func attachTerminal(cmd *exec.Cmd) (*os.File, error) {
	terminal, err := os.OpenFile("/dev/tty", os.O_RDWR, 0)
	if err != nil {
		return nil, fmt.Errorf("open controlling terminal: %w", err)
	}
	var foreground int32
	if err := terminalGroup(terminal, syscall.TIOCGPGRP, &foreground); err != nil {
		terminal.Close()
		return nil, fmt.Errorf("read foreground terminal group: %w", err)
	}
	if foreground != int32(syscall.Getpgrp()) {
		terminal.Close()
		return nil, fmt.Errorf("interactive action requires Collider in the foreground")
	}
	cmd.Stdin = terminal
	cmd.Stdout = terminal
	cmd.Stderr = terminal
	cmd.SysProcAttr.Foreground = true
	cmd.SysProcAttr.Ctty = int(terminal.Fd())
	return terminal, nil
}

func restoreTerminal(terminal *os.File) error {
	// Collider is in the background until this ioctl returns terminal control.
	// Ignore SIGTTOU for the ioctl so the kernel does not suspend Collider.
	ignored := signal.Ignored(syscall.SIGTTOU)
	if !ignored {
		signal.Ignore(syscall.SIGTTOU)
		defer signal.Reset(syscall.SIGTTOU)
	}
	group := int32(syscall.Getpgrp())
	if err := terminalGroup(terminal, syscall.TIOCSPGRP, &group); err != nil {
		return fmt.Errorf("restore Collider terminal group: %w", err)
	}
	return nil
}

func terminalGroup(terminal *os.File, request uintptr, group *int32) error {
	_, _, errno := syscall.Syscall(syscall.SYS_IOCTL, terminal.Fd(), request, uintptr(unsafe.Pointer(group)))
	if errno != 0 {
		return errno
	}
	return nil
}
