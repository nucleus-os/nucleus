//go:build !linux

package process

import "fmt"

// RunSocketFiltered is Linux's: seccomp is a Linux facility.
func RunSocketFiltered(args []string) error {
	return fmt.Errorf("the socket filter needs Linux")
}
