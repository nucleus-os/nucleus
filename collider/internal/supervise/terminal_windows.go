package supervise

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
)

// attachTerminal gives cmd the console. Every process of a console hears its
// interrupts, so the command needs no foreground of its own.
func attachTerminal(cmd *exec.Cmd) (*os.File, error) {
	input, err := os.OpenFile("CONIN$", os.O_RDWR, 0)
	if err != nil {
		return nil, fmt.Errorf("open the console: %w", err)
	}
	output, err := os.OpenFile("CONOUT$", os.O_RDWR, 0)
	if err != nil {
		return nil, errors.Join(fmt.Errorf("open the console: %w", err), input.Close())
	}
	cmd.Stdin, cmd.Stdout, cmd.Stderr = input, output, output
	return input, nil
}

func restoreTerminal(*os.File) error { return nil }
