//go:build !windows

package process

import "errors"

// RunContained is Windows's: no other system has an AppContainer.
func RunContained([]string) (int, error) {
	return 0, errors.New("an AppContainer needs Windows")
}
