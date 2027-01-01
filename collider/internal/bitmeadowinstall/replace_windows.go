package bitmeadowinstall

import (
	"fmt"
	"unsafe"

	"golang.org/x/sys/windows"
)

var replaceFile = windows.NewLazySystemDLL("kernel32.dll").NewProc("ReplaceFileW")

// Windows refuses to unlink a running image. Give ReplaceFileW a sibling
// backup name so it can rename the mapped image instead. The next update
// reuses that name after the previous process exits.
func replace(src, dst string) error {
	current, err := windows.UTF16PtrFromString(dst)
	if err != nil {
		return err
	}
	staged, err := windows.UTF16PtrFromString(src)
	if err != nil {
		return err
	}
	backup := dst + ".previous"
	previous, err := windows.UTF16PtrFromString(backup)
	if err != nil {
		return err
	}
	// ReplaceFileW consumes the three UTF-16 paths synchronously. Pass
	// no flags and NULL for both reserved parameters.
	ok, _, cause := replaceFile.Call(
		uintptr(unsafe.Pointer(current)), uintptr(unsafe.Pointer(staged)),
		uintptr(unsafe.Pointer(previous)), 0, 0, 0)
	if ok != 0 {
		return nil
	}
	// This error leaves the old executable at the backup name. Restore
	// it without overwriting anything created by a concurrent installer.
	if cause == windows.ERROR_UNABLE_TO_MOVE_REPLACEMENT_2 {
		if err := windows.MoveFile(previous, current); err != nil {
			return fmt.Errorf("replace %s: %w; restore from %s: %w", dst, cause, backup, err)
		}
	}
	return fmt.Errorf("replace %s: %w", dst, cause)
}
