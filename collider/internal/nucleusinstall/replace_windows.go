package nucleusinstall

import (
	"unsafe"

	"golang.org/x/sys/windows"
)

// POSIX rename keeps the running image mapped while new opens see the
// replacement. Fail without moving the original if the filesystem refuses.
func replace(src, dst string) error {
	name, err := windows.UTF16PtrFromString(src)
	if err != nil {
		return err
	}
	h, err := windows.CreateFile(name, windows.DELETE, windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE|windows.FILE_SHARE_DELETE, nil, windows.OPEN_EXISTING, 0, 0)
	if err != nil {
		return err
	}
	defer windows.CloseHandle(h)
	path, err := windows.UTF16FromString(dst)
	if err != nil {
		return err
	}
	// FILE_RENAME_INFO has a variable-length UTF-16 tail. Keep the native
	// handle alignment and count bytes excluding the terminating NUL.
	type header struct {
		flags  uint32
		root   windows.Handle
		length uint32
		first  uint16
	}
	n := 2 * (len(path) - 1)
	buf := make([]byte, int(unsafe.Sizeof(header{}))+n)
	p := (*header)(unsafe.Pointer(&buf[0]))
	p.flags = windows.FILE_RENAME_REPLACE_IF_EXISTS | windows.FILE_RENAME_POSIX_SEMANTICS
	p.length = uint32(n)
	copy(unsafe.Slice(&p.first, len(path)), path)
	return windows.SetFileInformationByHandle(h, windows.FileRenameInfoEx, &buf[0], uint32(len(buf)))
}
