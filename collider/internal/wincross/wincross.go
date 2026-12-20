// Package wincross is what a Linux host builds for Windows with: the Swift
// SDK for Windows, Microsoft's C++ toolset and the Windows SDK, which the
// checkout's TestWindowsProvision unpacks under the Microsoft license the
// user accepted. The trees stay on the host that holds them: no hosted Linux
// runner, product store or artifact receives them, so the tasks that read
// them run only on that host.
package wincross

import (
	"crypto/sha256"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/winroot"
)

const (
	// Directory is where the checkout holds the trees.
	Directory = ".nucleus/windows-cross"
	// Mount is where an action sees them, so that what a compile writes
	// names no checkout.
	Mount = "/windows"
)

// Layout is the trees as an action sees them, laid out as their installers
// lay them out on Windows, under the versions the Windows role declares.
func Layout(baseline role.Baseline) winroot.Layout {
	return winroot.Layout{
		SDK: Mount + "/sdk", Resources: Mount + "/sdk/usr/lib/swift",
		Toolset: Mount + "/toolset", ToolsetVersion: baseline.Windows.Toolset.Version,
		Kit: Mount + "/kit", KitVersion: baseline.Windows.SDK.Version,
	}
}

// Bind shows the checkout's trees to an action at Mount, read-only.
func Bind(workspace string) process.Bind {
	return process.Bind{Source: filepath.Join(workspace, Directory), Target: Mount}
}

// Read are the directories of the trees that an action reads, relative to
// Directory.
func Read(baseline role.Baseline) []string {
	layout := Layout(baseline)
	var read []string
	for _, dir := range append(append([]string{layout.SDK}, layout.Headers()...), layout.Libraries()...) {
		read = append(read, strings.TrimPrefix(filepath.ToSlash(dir), Mount+"/"))
	}
	return read
}

// file is a file's hash as of the size and time it had when read.
type file struct {
	size   int64
	time   time.Time
	digest [sha256.Size]byte
}

var files sync.Map

// Digest hashes what an action reads of the trees, the contents behind
// case aliases included: a repair of the local trees changes the key even
// where their versions stay fixed. A file is read again only once its size
// or time changed.
func Digest(workspace string, baseline role.Baseline) (string, error) {
	root := filepath.Join(workspace, Directory)
	trees, err := os.OpenRoot(root)
	if err != nil {
		return "", fmt.Errorf("provision the Windows trees with TestWindowsProvision: %w", err)
	}
	defer trees.Close()
	hash := sha256.New()
	for _, dir := range Read(baseline) {
		err = fs.WalkDir(trees.FS(), dir, func(name string, entry fs.DirEntry, err error) error {
			if err != nil || entry.IsDir() {
				return err
			}
			info, err := trees.Stat(name)
			if err != nil {
				return err
			}
			key := filepath.Join(root, name)
			if known, ok := files.Load(key); ok && known.(file).size == info.Size() && known.(file).time.Equal(info.ModTime()) {
				fmt.Fprintf(hash, "%q %x\n", name, known.(file).digest)
				return nil
			}
			data, err := trees.ReadFile(name)
			if err != nil {
				return err
			}
			read := file{size: info.Size(), time: info.ModTime(), digest: sha256.Sum256(data)}
			files.Store(key, read)
			fmt.Fprintf(hash, "%q %x\n", name, read.digest)
			return nil
		})
		if err != nil {
			return "", fmt.Errorf("provision the Windows trees with TestWindowsProvision: %w", err)
		}
	}
	return fmt.Sprintf("%x", hash.Sum(nil)), nil
}
