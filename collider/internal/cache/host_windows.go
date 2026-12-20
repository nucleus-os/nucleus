package cache

import (
	"errors"
	"io/fs"
	"os"
	"unsafe"

	"golang.org/x/sys/windows"
)

// bequeath has nothing to do: Windows replaces no process, so the command
// that holds the lease waits for the program it starts.
func bequeath(*os.File) error { return nil }

var getCompressedFileSize = windows.NewLazySystemDLL("kernel32.dll").NewProc("GetCompressedFileSizeW")

// allocatedSize is the storage the file at path occupies.
func allocatedSize(path string, _ fs.FileInfo) (int64, error) {
	name, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return 0, err
	}
	var high uint32
	low, _, err := getCompressedFileSize.Call(uintptr(unsafe.Pointer(name)), uintptr(unsafe.Pointer(&high)))
	// This low half is also a size's own, and then the error is zero.
	if uint32(low) == ^uint32(0) && err != windows.ERROR_SUCCESS {
		// Windows denies access to a file someone is removing.
		if _, missing := os.Lstat(path); err == windows.ERROR_ACCESS_DENIED && missing != nil {
			err = fs.ErrNotExist
		}
		return 0, &fs.PathError{Op: "GetCompressedFileSize", Path: path, Err: err}
	}
	return int64(high)<<32 | int64(uint32(low)), nil
}

// busy reports whether err says that a file was open elsewhere. Windows
// renames or removes no file that a program opened without sharing that, and
// no directory that holds one.
func busy(err error) bool {
	return errors.Is(err, windows.ERROR_SHARING_VIOLATION) || errors.Is(err, windows.ERROR_ACCESS_DENIED) ||
		errors.Is(err, windows.ERROR_DIR_NOT_EMPTY)
}
