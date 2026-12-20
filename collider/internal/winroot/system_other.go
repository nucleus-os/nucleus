//go:build !windows

package winroot

// System is empty: this host is no Windows.
func System() string { return "" }
