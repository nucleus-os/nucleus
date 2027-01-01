package framework_test

import (
	"fmt"
	"os"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
)

// TestMain is Collider's main for a contained run: a Windows action starts
// through the executable that supervises it.
func TestMain(m *testing.M) {
	if len(os.Args) > 1 && os.Args[1] == process.ContainerArgument {
		status, err := process.RunContained(os.Args[2:])
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(127)
		}
		os.Exit(status)
	}
	os.Exit(m.Run())
}
