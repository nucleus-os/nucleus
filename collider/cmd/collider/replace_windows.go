package main

import (
	"errors"
	"os"
	"os/exec"
	"os/signal"
)

// replace runs the program at path in this one's place and exits with its
// status: Windows replaces no process. The console sends its interrupts to
// both, and the program decides what they mean.
func replace(path string, argv, variables []string) error {
	signal.Ignore(os.Interrupt)
	command := &exec.Cmd{Path: path, Args: argv, Env: variables, Stdin: os.Stdin, Stdout: os.Stdout, Stderr: os.Stderr}
	err := command.Run()
	var exit *exec.ExitError
	if err != nil && !errors.As(err, &exit) {
		return err
	}
	os.Exit(command.ProcessState.ExitCode())
	return nil
}
