// Package archive writes and restores directory trees as tar streams.
package archive

import (
	"archive/tar"
	"bufio"
	"bytes"
	"compress/bzip2"
	"compress/gzip"
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"time"

	"golang.org/x/sys/unix"
)

// Write archives a directory with only the facts Git records: sorted
// paths, file contents, executable bits, and symlink targets.
func Write(root, output string) error {
	file, err := os.Create(output)
	if err != nil {
		return err
	}
	writer := tar.NewWriter(file)
	walkErr := filepath.WalkDir(root, func(path string, entry fs.DirEntry, err error) error {
		if err != nil || path == root {
			return err
		}
		relative, err := filepath.Rel(root, path)
		if err != nil {
			return err
		}
		info, err := entry.Info()
		if err != nil {
			return err
		}
		header := &tar.Header{Name: filepath.ToSlash(relative), ModTime: time.Unix(0, 0), Format: tar.FormatPAX}
		switch {
		case info.Mode()&fs.ModeSymlink != 0:
			header.Typeflag, header.Mode = tar.TypeSymlink, 0777
			if header.Linkname, err = os.Readlink(path); err != nil {
				return err
			}
		case info.IsDir():
			header.Typeflag, header.Mode, header.Name = tar.TypeDir, 0755, header.Name+"/"
		case info.Mode().IsRegular():
			header.Typeflag, header.Mode, header.Size = tar.TypeReg, 0644, info.Size()
			if info.Mode()&0100 != 0 {
				header.Mode = 0755
			}
		default:
			return fmt.Errorf("unsupported tree entry %s (%s)", relative, info.Mode())
		}
		if err := writer.WriteHeader(header); err != nil {
			return err
		}
		if header.Typeflag != tar.TypeReg {
			return nil
		}
		input, err := os.Open(path)
		if err != nil {
			return err
		}
		_, err = io.Copy(writer, input)
		return errors.Join(err, input.Close())
	})
	return errors.Join(walkErr, writer.Close(), file.Close())
}

// Extract restores a tar, or a gzip- or bzip2-compressed tar, into a new
// directory. Every
// entry and symlink target stays inside the destination.
//
// Every entry takes one modification time, which the archive's bytes
// choose, so a tool that copies a file's time into what it writes copies a
// fact of its input and never the clock. The time changes with the
// archive: a compiler that validates a cached module by the time and size
// of the headers it read sees a new time whenever a new product is
// extracted where another was, and the same time when the same one is.
// The destination itself keeps the time of its extraction.
func Extract(archive, destination string) error {
	file, err := os.Open(archive)
	if err != nil {
		return err
	}
	defer file.Close()
	digest := sha256.New()
	buffered := bufio.NewReader(io.TeeReader(file, digest))
	var input io.Reader = buffered
	magic, _ := buffered.Peek(3)
	switch {
	case bytes.HasPrefix(magic, []byte{0x1f, 0x8b}):
		decompressed, err := gzip.NewReader(buffered)
		if err != nil {
			return err
		}
		defer decompressed.Close()
		input = decompressed
	case bytes.Equal(magic, []byte("BZh")):
		input = bzip2.NewReader(buffered)
	}
	if err := os.Mkdir(destination, 0755); err != nil {
		return err
	}
	if err := restore(tar.NewReader(input), destination); err != nil {
		return err
	}
	// The time covers every byte, including any the tar reader left unread.
	if _, err := io.Copy(io.Discard, buffered); err != nil {
		return err
	}
	return stamp(destination, modified(digest.Sum(nil)))
}

// modified is the modification time of the entries of an archive with this
// SHA-256 digest: a whole second in the 34 years from 1990 that the
// digest's first 30 bits choose. Every such time is in the past, where no
// tool takes a file for one written after its outputs, and late enough for
// formats that count from 1980. It is never zero, which Clang records as a
// time it does not check.
func modified(digest []byte) time.Time {
	const start, span = 631152000, 1 << 30
	return time.Unix(start+int64(binary.BigEndian.Uint32(digest)%span), 0)
}

// stamp gives every entry below root the modification time at, links
// included and root not.
func stamp(root string, at time.Time) error {
	times := []unix.Timespec{unix.NsecToTimespec(at.UnixNano()), unix.NsecToTimespec(at.UnixNano())}
	return filepath.WalkDir(root, func(path string, _ fs.DirEntry, err error) error {
		if err != nil || path == root {
			return err
		}
		if err := unix.UtimesNanoAt(unix.AT_FDCWD, path, times, unix.AT_SYMLINK_NOFOLLOW); err != nil {
			return &fs.PathError{Op: "utimensat", Path: path, Err: err}
		}
		return nil
	})
}

// restore writes the entries of a tar stream below destination.
func restore(reader *tar.Reader, destination string) error {
	for {
		header, err := reader.Next()
		if errors.Is(err, io.EOF) {
			return nil
		}
		if err != nil {
			return err
		}
		name := strings.TrimSuffix(strings.TrimPrefix(header.Name, "./"), "/")
		if name == "" || name == "." {
			continue
		}
		if !filepath.IsLocal(name) || filepath.ToSlash(filepath.Clean(name)) != name {
			return fmt.Errorf("invalid archive path %q", header.Name)
		}
		path := filepath.Join(destination, name)
		switch header.Typeflag {
		case tar.TypeDir:
			err = os.MkdirAll(path, 0755)
		case tar.TypeSymlink:
			target := filepath.Join(filepath.Dir(name), header.Linkname)
			if filepath.IsAbs(header.Linkname) || !filepath.IsLocal(target) {
				return fmt.Errorf("archive symlink %q leaves the tree", header.Name)
			}
			err = os.Symlink(header.Linkname, path)
		case tar.TypeReg:
			if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
				return err
			}
			var output *os.File
			output, err = os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, fs.FileMode(header.Mode)&0755)
			if err == nil {
				_, err = io.Copy(output, reader)
				err = errors.Join(err, output.Close())
			}
		default:
			return fmt.Errorf("unsupported archive entry %q", header.Name)
		}
		if err != nil {
			return err
		}
	}
}
