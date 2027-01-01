package plan

import (
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/filelock"
)

// claimOutputs returns a directory for what one resolution of workspace
// keeps until it closes, and what gives the directory up: the outputs it
// fetched, the outputs of each task it executed, and what it exchanges with
// the run's other jobs.
//
// A tool is never given a path inside it. A task copies or extracts what it
// reads into its own directory, so nothing the resolution keeps here names
// where it was kept. The directory's name is therefore new each time: a
// path that did reach an output would change its bytes on every run, and
// fail the first reproduction, instead of hiding in a name every resolution
// shares.
//
// Resolutions that overlap in one checkout each hold the lowest numbered
// slot no other holds, by a lock the kernel drops with the process, and
// whatever an interrupted resolution left in a slot goes when the next one
// claims it.
func claimOutputs(workspace string) (string, func(), error) {
	root := filepath.Join(workspace, ".bitmeadow", "outputs")
	if err := os.MkdirAll(root, 0700); err != nil {
		return "", nil, err
	}
	for number := 0; ; number++ {
		slot := filepath.Join(root, strconv.Itoa(number))
		lock, err := filelock.Open(slot + ".lock")
		if err != nil {
			return "", nil, err
		}
		err = filelock.Try(lock, filelock.Exclusive)
		if errors.Is(err, filelock.ErrHeld) {
			lock.Close()
			continue
		}
		var directory string
		if err == nil {
			if err = os.RemoveAll(slot); err == nil {
				err = os.Mkdir(slot, 0700)
			}
		}
		if err == nil {
			directory, err = os.MkdirTemp(slot, "")
		}
		if err != nil {
			lock.Close()
			return "", nil, fmt.Errorf("claim %s: %w", slot, err)
		}
		return directory, func() {
			os.RemoveAll(slot)
			lock.Close()
		}, nil
	}
}

// StagedImports is the entry of a task's directory under which a compile
// extracts the modules it imports.
const StagedImports = "imports"

// reclaim empties the directory a task executed in of all but its staged
// imports, once the resolution keeps the task's outputs. What goes is what
// the outputs were made from: extracted objects, the trees an archive was
// written from, and the names of the outputs themselves, whose files the
// resolution links. A sweep executes thousands of tasks in one command,
// and would otherwise hold several copies of everything it built.
//
// The imports stay because a compiler's shared module cache names the
// module maps a compile read there, and a later compile of the command
// that finds one named opens it. Most tasks import the same modules, so
// each file staged before becomes a link to that copy.
func (s *stagedFiles) reclaim(directory string) error {
	entries, err := os.ReadDir(directory)
	if err != nil {
		return err
	}
	for _, entry := range entries {
		if entry.Name() != StagedImports {
			err = errors.Join(err, os.RemoveAll(filepath.Join(directory, entry.Name())))
		} else if entry.IsDir() {
			err = errors.Join(err, s.share(filepath.Join(directory, StagedImports)))
		}
	}
	return err
}

// stagedFiles finds the copy of a staged file that an earlier task of the
// command left. Two files are one when they have the same path below their
// tasks' imports, size, mode and time: extraction gives a file the time its
// archive's digest chooses, so the same path of another build of a module
// has another time. Sharing one therefore changes nothing a compiler
// checks a cached module against.
type stagedFiles struct {
	mu    sync.Mutex
	files map[stagedFile]string
}

type stagedFile struct {
	name     string
	size     int64
	mode     fs.FileMode
	modified time.Time
}

func (s *stagedFiles) share(imports string) error {
	return filepath.WalkDir(imports, func(path string, entry fs.DirEntry, err error) error {
		if err != nil || !entry.Type().IsRegular() {
			return err
		}
		info, err := entry.Info()
		if err != nil {
			return err
		}
		name, err := filepath.Rel(imports, path)
		if err != nil {
			return err
		}
		file := stagedFile{name, info.Size(), info.Mode(), info.ModTime().UTC()}
		s.mu.Lock()
		first, found := s.files[file]
		if !found {
			if s.files == nil {
				s.files = map[stagedFile]string{}
			}
			s.files[file] = path
		}
		s.mu.Unlock()
		if !found {
			return nil
		}
		// The rename leaves no moment without the file, which a running
		// compile may be opening.
		link := path + ".link"
		if os.Link(first, link) != nil {
			// The first copy went when its task executed again, or has as
			// many links as the file system allows. This one replaces it.
			s.mu.Lock()
			s.files[file] = path
			s.mu.Unlock()
			return nil
		}
		if err := os.Rename(link, path); err != nil {
			return errors.Join(err, os.Remove(link))
		}
		return nil
	})
}

// take puts the file at source at destination, where it outlives directory,
// which a task filled and nothing writes again. A file of the directory is
// linked: a task may return one file as several outputs. Any other is
// copied, which a task returned from somewhere it does not own, such as an
// output it fetched.
func take(directory, source, destination string) error {
	if err := os.MkdirAll(filepath.Dir(destination), 0700); err != nil {
		return err
	}
	if err := os.Remove(destination); err != nil && !os.IsNotExist(err) {
		return err
	}
	if inside, err := filepath.Rel(directory, source); err == nil && filepath.IsLocal(inside) {
		if info, err := os.Lstat(source); err == nil && info.Mode().IsRegular() && os.Link(source, destination) == nil {
			return nil
		}
	}
	from, err := os.Open(source)
	if err != nil {
		return err
	}
	defer from.Close()
	info, err := from.Stat()
	if err != nil {
		return err
	}
	to, err := os.OpenFile(destination, os.O_CREATE|os.O_WRONLY|os.O_EXCL, info.Mode().Perm())
	if err != nil {
		return err
	}
	if _, err := io.Copy(to, from); err != nil {
		to.Close()
		return err
	}
	return to.Close()
}
