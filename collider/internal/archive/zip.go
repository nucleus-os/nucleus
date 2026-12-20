package archive

import (
	"archive/zip"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"strings"
)

// dosEpoch is 1980-01-01, the earliest date a zip entry records.
const dosEpoch = 1<<5 | 1

// WriteZip archives the directory root under its own name, recording the
// same facts as Write: sorted paths, contents, executable bits, and symlink
// targets. SwiftPM downloads binary targets as such archives.
func WriteZip(root, output string) error {
	file, err := os.Create(output)
	if err != nil {
		return err
	}
	writer := zip.NewWriter(file)
	base := filepath.Base(root)
	walkErr := filepath.WalkDir(root, func(file string, entry fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		relative, err := filepath.Rel(root, file)
		if err != nil {
			return err
		}
		info, err := entry.Info()
		if err != nil {
			return err
		}
		header := &zip.FileHeader{Name: path.Join(base, filepath.ToSlash(relative)), Method: zip.Deflate, ModifiedDate: dosEpoch}
		var body io.Reader
		switch {
		case info.Mode()&fs.ModeSymlink != 0:
			target, err := os.Readlink(file)
			if err != nil {
				return err
			}
			header.SetMode(fs.ModeSymlink | 0777)
			body = strings.NewReader(filepath.ToSlash(target))
		case info.IsDir():
			header.Name += "/"
			header.Method = zip.Store
			header.SetMode(fs.ModeDir | 0755)
		case info.Mode().IsRegular():
			mode := fs.FileMode(0644)
			if info.Mode()&0100 != 0 {
				mode = 0755
			}
			header.SetMode(mode)
			input, err := os.Open(file)
			if err != nil {
				return err
			}
			defer input.Close()
			body = input
		default:
			return fmt.Errorf("unsupported tree entry %s (%s)", relative, info.Mode())
		}
		output, err := writer.CreateHeader(header)
		if err != nil || body == nil {
			return err
		}
		_, err = io.Copy(output, body)
		return err
	})
	return errors.Join(walkErr, writer.Close(), file.Close())
}
