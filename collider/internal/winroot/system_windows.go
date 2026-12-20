package winroot

import (
	"fmt"

	"golang.org/x/sys/windows"
)

// System is this host's Windows, in the form the baseline declares it: the
// build, whose programs and libraries an action loads beside the trees.
func System() string {
	return fmt.Sprintf("windows-%d", windows.RtlGetVersion().BuildNumber)
}
