// Package compile runs a compile that data describes.
//
// A Plan states everything a compile does: the filesystem its commands see,
// what it imports, each compiler command with its arguments, and what becomes
// an output. The task's key holds the plan, and the task's run is given the
// plan and nothing else, so this package and the package of the role that
// opens its host are the compile's whole recipe. The code that derives a plan
// is no part of the key. What that code changes, it changes in a plan.
//
// Hosts keep the same things at different paths, and a key must not depend on
// one, so a plan names each such path by a place, "@{checkout}/sys". An
// argument that stands for several, such as a module's sources, is a list,
// "@[sources]".
package compile

import (
	"path/filepath"
	"regexp"
	"slices"
	"strings"
)

// The places every host has. A role's own are named by the package that opens
// its host.
const (
	// Checkout is the checkout, where every compiler runs.
	Checkout = "@{checkout}"
	// Task is the directory the compile owns, and Out the same directory by
	// its path from the checkout.
	Task = "@{task}"
	Out  = "@{out}"
	// Modules is the module cache of the compiler.
	Modules = "@{modules}"
)

// Tree is the place of the tree that producer writes.
func Tree(producer string) string { return "@{tree:" + producer + "}" }

// Sources stands for the compile's sources, each by its path from the
// checkout.
const Sources = "@[sources]"

// List stands for the arguments of the plan's list of that name.
func List(name string) string { return "@[" + name + "]" }

// Plan is a compile. Paths in it are slash-separated on every host.
type Plan struct {
	// Task names the compile's task, which the name of each action begins
	// with.
	Task string `json:"task"`
	// Layers, Mounts and Binds are the root the commands run in on Linux:
	// environment trees that layer its usr and etc, trees at a path of
	// their own, and directories of the checkout at one. Another role's host
	// has one root for every compile.
	Layers []string `json:"layers,omitempty"`
	Mounts []Mount  `json:"mounts,omitempty"`
	Binds  []Bind   `json:"binds,omitempty"`
	// Variables are the commands' environment, before the host's own.
	Variables []string `json:"variables,omitempty"`

	// Imports are the modules the compile loads. Each is extracted where
	// Imported names it.
	Imports []Import `json:"imports,omitempty"`
	// Trees are the producers whose trees the plan names places in.
	Trees []string `json:"trees,omitempty"`
	// Directories are the ones of the task's that the compile starts with.
	Directories []string `json:"directories,omitempty"`
	// Files are the ones it starts with, and Fetched those that another
	// task's outputs are.
	Files   []File    `json:"files,omitempty"`
	Fetched []Fetched `json:"fetched,omitempty"`
	// Headers are the public ones of a C module.
	Headers *Headers `json:"headers,omitempty"`
	Sources Source   `json:"sources,omitzero"`
	// Lists are what only the host can expand, by the name an argument gives.
	Lists map[string]Expansion `json:"lists,omitempty"`

	// Commands compile Swift and Clang compiles C.
	Commands []Command `json:"commands,omitempty"`
	Clang    *Clang    `json:"clang,omitempty"`

	// Evidence has the compile report which of Imports its sources name, as
	// the output "imports".
	Evidence bool `json:"evidence,omitempty"`
	// Contract has the compile write what its interface tells a client, less
	// what only names the compiler, as the early output "contract".
	Contract bool `json:"contract,omitempty"`
	// Exposure is what the plan checks of an interface, when it checks one
	// instead of compiling a module.
	Exposure *Exposure `json:"exposure,omitempty"`
	// Discarded are files of the task's that a compiler writes and no output
	// holds.
	Discarded []string `json:"discarded,omitempty"`
	// Emits names the command after which the early archives are complete,
	// when one ends before the compile does.
	Emits    string    `json:"emits,omitempty"`
	Archives []Archive `json:"archives,omitempty"`
}

// caches reports whether a command of the plan reads the compiler's module
// cache.
func (plan Plan) caches() bool {
	return slices.ContainsFunc(plan.Commands, func(command Command) bool {
		return slices.ContainsFunc(command.Args, func(arg string) bool { return strings.Contains(arg, Modules) })
	})
}

// Mount places an environment tree, and Bind a directory, at a path of the
// root.
type (
	Mount struct {
		Tree   string `json:"tree"`
		Target string `json:"target"`
	}
	Bind struct {
		Source string `json:"source"`
		Target string `json:"target"`
	}
)

// Import is a module that the slot of producer holds.
type Import struct {
	Module   string `json:"module"`
	Producer string `json:"producer"`
	Slot     string `json:"slot"`
}

// staged is the entry of the task's directory that imports are extracted
// under. The planner keeps it after the compile.
const staged = "imports"

// Imported is the place the import from producer is extracted to.
func Imported(producer string) string { return Task + "/" + staged + "/" + producer }

// File is a file of the task's. Path is from the task's directory.
type File struct {
	Path     string `json:"path"`
	Contents string `json:"contents"`
}

// Fetched is a file of the task's that holds an output of producer.
type Fetched struct {
	Producer string `json:"producer"`
	Slot     string `json:"slot"`
	Path     string `json:"path"`
}

// Headers publishes the public headers of a C module, which Directory holds,
// to the task's directory To, under a module map.
type Headers struct {
	Module    string `json:"module"`
	Directory string `json:"directory"`
	To        string `json:"to"`
}

// Source are a compile's sources under Directory, in the order the compiler
// takes them, then those of the plan's files that are sources too. Paths names
// each. A third-party package's are not known until its tree is there, so its
// plan names instead the Extensions they have and what to Exclude.
type Source struct {
	Directory  string   `json:"directory"`
	Paths      []string `json:"paths,omitempty"`
	Extensions []string `json:"extensions,omitempty"`
	Exclude    []string `json:"exclude,omitempty"`
	Files      []string `json:"files,omitempty"`
}

// Expansion is a list of arguments that depends on what the compile reads:
// the directories that exist, or the compiler flags pkg-config has for each of
// Packages. Prefix comes before each argument.
type Expansion struct {
	Directories []string `json:"directories,omitempty"`
	// Option comes before each directory, after Prefix.
	Option   string   `json:"option,omitempty"`
	Packages []string `json:"packages,omitempty"`
	Prefix   string   `json:"prefix,omitempty"`
}

// Command is one compiler command, which runs in the checkout. Name follows
// the task's in the action's name, and After holds the names of the plan's
// commands it waits for.
type Command struct {
	Name  string   `json:"name"`
	After []string `json:"after,omitempty"`
	Path  string   `json:"path"`
	Args  []string `json:"args"`
}

// Scan names the command that writes ImportsFile.
const Scan = "imports"

// Clang compiles each source into an object of its own. Args are every
// source's, and Cxx come before them for C++.
type Clang struct {
	Path string   `json:"path"`
	Args []string `json:"args"`
	Cxx  []string `json:"cxx"`
	// NamesObject tells the compiler what the object's own record of its name
	// says, which otherwise holds where the task is.
	NamesObject bool `json:"namesObject,omitempty"`
}

// Archive makes the output slot from a directory. The early ones are handed
// on once the plan's Emits has ended.
type Archive struct {
	Slot      string `json:"slot"`
	Directory string `json:"directory"`
	Early     bool   `json:"early,omitempty"`
}

// ImportsFile is where in the task's directory a command that reports the
// modules its Swift sources import writes them.
const ImportsFile = "swift-imports"

// place matches a place and the path that follows it. A path ends where a
// prefix map, a list of paths or a quoted string goes on.
var place = regexp.MustCompile(`@\{([^}]*)\}([^=#;@"]*)`)

// Portable spells the paths that follow a place in value as a plan does, when
// the host's functions joined them.
func Portable(value string) string {
	return place.ReplaceAllStringFunc(value, func(match string) string {
		end := strings.IndexByte(match, '}') + 1
		return match[:end] + filepath.ToSlash(match[end:])
	})
}
