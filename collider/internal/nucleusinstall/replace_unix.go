//go:build unix

package nucleusinstall

import "os"

func replace(src, dst string) error { return os.Rename(src, dst) }
