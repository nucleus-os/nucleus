//go:build unix

package main

import "syscall"

// replace makes this process the program at path.
func replace(path string, argv, variables []string) error {
	return syscall.Exec(path, argv, variables)
}
