package archive

import (
	"errors"
	"io/fs"
	"time"

	"golang.org/x/sys/windows"
)

// stampEntry gives the entry at path, and never what a link leads to, the
// modification time at.
func stampEntry(path string, at time.Time) error {
	name, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return &fs.PathError{Op: "stamp", Path: path, Err: err}
	}
	handle, err := windows.CreateFile(name, windows.FILE_WRITE_ATTRIBUTES,
		windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE|windows.FILE_SHARE_DELETE, nil, windows.OPEN_EXISTING,
		// The backup flag opens directories.
		windows.FILE_FLAG_BACKUP_SEMANTICS|windows.FILE_FLAG_OPEN_REPARSE_POINT, 0)
	if err != nil {
		return &fs.PathError{Op: "stamp", Path: path, Err: err}
	}
	stamp := windows.NsecToFiletime(at.UnixNano())
	if err := errors.Join(windows.SetFileTime(handle, nil, &stamp, &stamp), windows.CloseHandle(handle)); err != nil {
		return &fs.PathError{Op: "stamp", Path: path, Err: err}
	}
	return nil
}
