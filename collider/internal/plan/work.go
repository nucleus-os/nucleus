package plan

import (
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"syscall"
)

// workRoot holds the directories the tasks of workspace execute in. The
// checkout admits one executing command at a time, and the root is that
// command's: it empties the root when it is admitted, so what a killed
// command left goes with the next one, and removes it when its execution
// ends. No directory goes sooner. A compiler's shared module cache names
// the module maps an earlier compile of the command read in its task's
// directory, and a later compile that finds one named opens it.
func workRoot(workspace string) string {
	return filepath.Join(workspace, ".nucleus", "work")
}

// workDirectory is the directory a task of workspace executes in. A compiler
// writes the paths it was given into what it produces, so the directory is
// the task's and nothing else's: every execution of a task in a checkout
// names the same paths, whatever else the checkout resolves or keeps open.
func workDirectory(workspace, task string) string {
	return filepath.Join(workRoot(workspace), task)
}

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
	root := filepath.Join(workspace, ".nucleus", "outputs")
	if err := os.MkdirAll(root, 0700); err != nil {
		return "", nil, err
	}
	for number := 0; ; number++ {
		slot := filepath.Join(root, strconv.Itoa(number))
		lock, err := os.OpenFile(slot+".lock", os.O_CREATE|os.O_RDWR, 0600)
		if err != nil {
			return "", nil, err
		}
		err = syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if errors.Is(err, syscall.EWOULDBLOCK) {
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
