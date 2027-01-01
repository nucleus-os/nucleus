// Package sessionprefix installs a complete session with the chosen native shell.
package sessionprefix

import (
	"os"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
)

// Install keeps each executable's libraries and helpers under its own prefix.
// The launcher's default shell is a relative link so a staged install can move.
func Install(prefix, session, shell string) error {
	if err := archive.Extract(session, prefix); err != nil {
		return err
	}
	if err := archive.Extract(shell, filepath.Join(prefix, "shell")); err != nil {
		return err
	}
	return os.Symlink("../shell/bin/BitmeadowShell", filepath.Join(prefix, "bin/BitmeadowShell"))
}
