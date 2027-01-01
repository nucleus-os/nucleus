// Package layout names the directories of a checkout in which a task's run
// is given paths: the one it executes in, and the ones the trees it reads
// are extracted to. A compiler writes the paths it was given into what it
// produces, an imported module's path into debug information for one, so
// these names reach outputs. No recipe imports this package, since the
// planner hands each run its paths, and every recipe's identity includes it
// all the same: renaming a directory rekeys every task, because a product
// built under the old names is not what the task writes now.
package layout

import (
	"path/filepath"
	"strings"
)

// WorkRoot holds the directories the tasks of workspace execute in.
func WorkRoot(workspace string) string {
	return filepath.Join(workspace, ".bitmeadow", "work")
}

// Work is the directory a task of workspace executes in. It is the task's
// and nothing else's, so every execution of a task in a checkout names the
// same paths, whatever else the checkout resolves or keeps open.
func Work(workspace, task string) string {
	return filepath.Join(WorkRoot(workspace), task)
}

// Tree is where workspace extracts the tree with digest. Its bytes choose
// the path, so a build that reads it finds the same tree there every time.
func Tree(workspace, digest string) string {
	return filepath.Join(workspace, ".bitmeadow", "trees", strings.TrimPrefix(digest, "sha256:"))
}
