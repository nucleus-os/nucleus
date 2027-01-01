//go:build unix

package bitmeadowinstall

import "os"

func replace(src, dst string) error { return os.Rename(src, dst) }
