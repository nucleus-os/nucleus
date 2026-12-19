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
	"encoding/hex"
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
	return errors.Join(write(root, file, nil), file.Close())
}

// Seal makes a tree in place what Extract leaves of its archive and returns
// that archive's SHA-256 digest: every directory and file takes the mode
// the archive records and every entry the time the digest chooses. A host
// that assembles a tree keeps it under that digest and never writes the
// archive.
func Seal(root string) (string, error) {
	digest := sha256.New()
	err := write(root, digest, func(path string, held fs.FileMode, recorded int64) error {
		if held.Perm() == fs.FileMode(recorded) {
			return nil
		}
		return os.Chmod(path, fs.FileMode(recorded))
	})
	// Extract makes the directory it restores into.
	if err := errors.Join(err, os.Chmod(root, 0755)); err != nil {
		return "", err
	}
	sum := digest.Sum(nil)
	return "sha256:" + hex.EncodeToString(sum), stamp(root, modified(sum))
}

// Digest returns the SHA-256 digest of a tree's archive and changes
// nothing: what Seal returned of the tree, while it holds what Seal left.
func Digest(root string) (string, error) {
	digest := sha256.New()
	if err := write(root, digest, nil); err != nil {
		return "", err
	}
	return "sha256:" + hex.EncodeToString(digest.Sum(nil)), nil
}

// write streams root's archive to output. recorded, when given, receives
// each directory and file with the mode it holds and the mode the archive
// records for it.
func write(root string, output io.Writer, recorded func(path string, held fs.FileMode, mode int64) error) error {
	writer := tar.NewWriter(output)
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
		if header.Typeflag != tar.TypeSymlink && recorded != nil {
			if err := recorded(path, info.Mode(), header.Mode); err != nil {
				return err
			}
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
	return errors.Join(walkErr, writer.Close())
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

// restore writes the entries of a tar stream below destination. It opens
// each through the destination's root, which follows the links already
// restored and refuses a path that leaves: the text of a path does not say
// where a link on the way leads.
func restore(reader *tar.Reader, destination string) error {
	root, err := os.OpenRoot(destination)
	if err != nil {
		return err
	}
	defer root.Close()
	var links []string
	for {
		header, err := reader.Next()
		if errors.Is(err, io.EOF) {
			return contained(root, links)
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
		switch header.Typeflag {
		case tar.TypeDir:
			err = root.MkdirAll(name, 0755)
		case tar.TypeSymlink:
			links = append(links, name)
			err = root.Symlink(header.Linkname, name)
		case tar.TypeReg:
			if err := root.MkdirAll(filepath.Dir(name), 0755); err != nil {
				return err
			}
			var output *os.File
			output, err = root.OpenFile(name, os.O_CREATE|os.O_EXCL|os.O_WRONLY, fs.FileMode(header.Mode)&0755)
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

// contained requires every link to lead to a place inside root, or to
// nothing. It reads them once the tree is whole, since an entry restored
// after a link can change where the link leads.
func contained(root *os.Root, links []string) error {
	for _, link := range links {
		if _, err := root.Stat(link); err != nil && !errors.Is(err, fs.ErrNotExist) {
			return fmt.Errorf("archive symlink %q does not resolve within the tree: %w", link, err)
		}
	}
	return nil
}
