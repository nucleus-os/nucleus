package environment

import (
	"archive/tar"
	"bufio"
	"bytes"
	"compress/gzip"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/klauspost/compress/zstd"
)

// merged are the top-level directories Ubuntu keeps under /usr and reaches
// through links. A package that still names one of them names the same file.
var merged = []string{"bin", "sbin", "lib", "lib32", "lib64", "libx32"}

// unpack adds the files a Debian package installs beneath /usr and /etc to
// the tree at root, as usr/ and etc/. Nothing else of a package belongs to
// a build environment: its other directories are the installed system's
// own, and its maintainer scripts never run.
//
// A file two packages install must be the same file in both. A link to an
// absolute path becomes relative, so the tree holds no path outside itself
// and reads the same wherever it is mounted as the root's usr and etc.
//
// Every entry is written through the tree's own root, so a link one package
// installs cannot lead another's file out of the tree.
func unpack(deb, tree string) error {
	root, err := os.OpenRoot(tree)
	if err != nil {
		return err
	}
	defer root.Close()
	file, err := os.Open(deb)
	if err != nil {
		return err
	}
	defer file.Close()
	data, err := dataArchive(bufio.NewReader(file))
	if err != nil {
		return fmt.Errorf("%s: %w", filepath.Base(deb), err)
	}
	defer data.Close()
	reader := tar.NewReader(data)
	for {
		header, err := reader.Next()
		if errors.Is(err, io.EOF) {
			return nil
		}
		if err != nil {
			return fmt.Errorf("%s: %w", filepath.Base(deb), err)
		}
		name, ok := treePath(header.Name)
		if !ok {
			continue
		}
		if err := place(reader, header, name, root); err != nil {
			return fmt.Errorf("%s: %s: %w", filepath.Base(deb), header.Name, err)
		}
	}
}

// treePath maps a package's path to its place in a tree, or reports that
// the tree does not hold it.
func treePath(name string) (string, bool) {
	name = path.Clean("/" + name)[1:]
	first, _, below := strings.Cut(name, "/")
	for _, directory := range merged {
		if first == directory {
			if !below {
				// The link itself is the root's, which the mount supplies.
				return "", false
			}
			name, first = "usr/"+name, "usr"
		}
	}
	if (first != "usr" && first != "etc") || name == first {
		return "", false
	}
	return name, true
}

func place(content io.Reader, header *tar.Header, name string, root *os.Root) error {
	target := filepath.FromSlash(name)
	if err := root.MkdirAll(filepath.Dir(target), 0755); err != nil {
		return err
	}
	switch header.Typeflag {
	case tar.TypeDir:
		if info, err := root.Lstat(target); err == nil && !info.IsDir() {
			return fmt.Errorf("another package installs a file there")
		}
		return root.MkdirAll(target, 0755)
	case tar.TypeSymlink:
		link := header.Linkname
		if path.IsAbs(link) {
			inside, ok := treePath(link)
			if !ok {
				// The link leads outside usr and etc, where a tree holds
				// nothing: it stays dangling, at a path the tree owns.
				inside = path.Clean(link)[1:]
			}
			relative, err := filepath.Rel(path.Dir(name), inside)
			if err != nil {
				return err
			}
			link = filepath.ToSlash(relative)
		}
		if held, err := root.Readlink(target); err == nil {
			if held != link {
				return fmt.Errorf("another package links it to %s", held)
			}
			return nil
		}
		return root.Symlink(link, target)
	case tar.TypeLink:
		source, ok := treePath(header.Linkname)
		if !ok {
			return fmt.Errorf("it is a hard link to %s, outside the tree", header.Linkname)
		}
		// A tree holds files, directories and links, as Collider's
		// archives do, so a second name of a file is a link to the first.
		// A program installed under many names, which reads the one it
		// was started by, costs the tree one copy.
		relative, err := filepath.Rel(path.Dir(name), source)
		if err != nil {
			return err
		}
		if held, err := root.Readlink(target); err == nil && held == filepath.ToSlash(relative) {
			return nil
		}
		return root.Symlink(filepath.ToSlash(relative), target)
	case tar.TypeReg:
		// A tree records what Collider's archives do: whether a file is
		// executable, and no other permission.
		mode := fs.FileMode(0644)
		if header.Mode&0111 != 0 {
			mode = 0755
		}
		return write(content, root, target, mode)
	}
	return fmt.Errorf("unsupported entry type %q", string(header.Typeflag))
}

// write creates the file, or confirms that the file another package wrote
// there is the same one.
func write(content io.Reader, root *os.Root, target string, mode fs.FileMode) error {
	held, err := root.Lstat(target)
	if errors.Is(err, fs.ErrNotExist) {
		output, err := root.OpenFile(target, os.O_CREATE|os.O_EXCL|os.O_WRONLY, mode)
		if err != nil {
			return err
		}
		_, err = io.Copy(output, content)
		return errors.Join(err, output.Close())
	}
	if err != nil {
		return err
	}
	if !held.Mode().IsRegular() {
		return fmt.Errorf("another package installs a directory or a link there")
	}
	existing, err := root.ReadFile(target)
	if err != nil {
		return err
	}
	offered, err := io.ReadAll(content)
	if err != nil {
		return err
	}
	if !bytes.Equal(existing, offered) || held.Mode().Perm() != mode {
		return fmt.Errorf("another package installs a different file there")
	}
	return nil
}

// dataArchive returns the decompressed data archive of a Debian package: the
// member of its ar archive that holds the files it installs.
func dataArchive(deb *bufio.Reader) (io.ReadCloser, error) {
	magic := make([]byte, 8)
	if _, err := io.ReadFull(deb, magic); err != nil || string(magic) != "!<arch>\n" {
		return nil, fmt.Errorf("not a Debian package")
	}
	for {
		header := make([]byte, 60)
		if _, err := io.ReadFull(deb, header); err != nil {
			return nil, fmt.Errorf("the package holds no data archive")
		}
		name := strings.TrimRight(string(header[:16]), " /")
		size, err := strconv.ParseInt(strings.TrimSpace(string(header[48:58])), 10, 64)
		if err != nil || string(header[58:]) != "`\n" {
			return nil, fmt.Errorf("malformed package member %q", name)
		}
		member := io.LimitReader(deb, size)
		switch name {
		case "data.tar":
			return io.NopCloser(member), nil
		case "data.tar.gz":
			return gzip.NewReader(member)
		case "data.tar.zst":
			decoder, err := zstd.NewReader(member)
			if err != nil {
				return nil, err
			}
			return decoder.IOReadCloser(), nil
		}
		if strings.HasPrefix(name, "data.tar") {
			return nil, fmt.Errorf("unsupported data archive %s", name)
		}
		// Members are padded to an even length.
		if _, err := io.CopyN(io.Discard, deb, size+size%2); err != nil {
			return nil, err
		}
	}
}
