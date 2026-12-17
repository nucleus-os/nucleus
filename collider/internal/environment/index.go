// Package environment builds the Linux role's build environment from pinned
// archive packages: it reads a signed archive index, resolves the packages a
// tree needs, and assembles each tree from their verified bytes.
package environment

import (
	"bufio"
	"fmt"
	"io"
	"slices"
	"strconv"
	"strings"
)

// Package is one binary package an archive index offers.
type Package struct {
	Name         string
	Version      string
	Architecture string
	// Filename is the package's path beneath the archive root.
	Filename string
	SHA256   string
	Size     int64
	// Depends holds the package's Pre-Depends and Depends: every group
	// must be satisfied, by any one of its alternatives.
	Depends  [][]Relation
	Provides []Relation
}

// Relation names a package and, optionally, the versions of it that count.
type Relation struct {
	Name string
	// Operator is one of <<, <=, =, >= and >>, or empty for any version.
	Operator string
	Version  string
}

// Index is the packages of one architecture, the latest version of each
// across the suites read into it.
type Index struct {
	architecture string
	packages     map[string]Package
	providers    map[string][]string
}

// NewIndex returns an empty index of an architecture's packages.
func NewIndex(architecture string) *Index {
	return &Index{architecture: architecture, packages: map[string]Package{}, providers: map[string][]string{}}
}

// Read adds a Packages file to the index. A package the index already holds
// stays unless the file offers a later version, as an updates suite does.
func (index *Index) Read(packages io.Reader) error {
	lines := bufio.NewScanner(packages)
	lines.Buffer(make([]byte, 0, 1<<16), 1<<24)
	fields := map[string]string{}
	last := ""
	flush := func() error {
		defer clear(fields)
		if len(fields) == 0 {
			return nil
		}
		entry, err := parsePackage(fields)
		if err != nil {
			return err
		}
		if entry.Architecture != index.architecture && entry.Architecture != "all" {
			return nil
		}
		if held, ok := index.packages[entry.Name]; ok && compareVersions(held.Version, entry.Version) >= 0 {
			return nil
		}
		index.packages[entry.Name] = entry
		return nil
	}
	for lines.Scan() {
		line := lines.Text()
		switch {
		case line == "":
			if err := flush(); err != nil {
				return err
			}
			last = ""
		case line[0] == ' ' || line[0] == '\t':
			if last != "" {
				fields[last] += "\n" + strings.TrimSpace(line)
			}
		default:
			name, value, found := strings.Cut(line, ":")
			if !found {
				return fmt.Errorf("package index line %q has no field name", line)
			}
			last = name
			fields[name] = strings.TrimSpace(value)
		}
	}
	if err := lines.Err(); err != nil {
		return err
	}
	if err := flush(); err != nil {
		return err
	}
	index.providers = map[string][]string{}
	for name, entry := range index.packages {
		for _, provided := range entry.Provides {
			index.providers[provided.Name] = append(index.providers[provided.Name], name)
		}
	}
	for _, names := range index.providers {
		slices.Sort(names)
	}
	return nil
}

func parsePackage(fields map[string]string) (Package, error) {
	entry := Package{
		Name: fields["Package"], Version: fields["Version"], Architecture: fields["Architecture"],
		Filename: fields["Filename"], SHA256: fields["SHA256"],
	}
	if entry.Name == "" || entry.Version == "" || entry.Filename == "" || len(entry.SHA256) != 64 {
		return entry, fmt.Errorf("package index entry %q lacks a version, a filename or a SHA-256", entry.Name)
	}
	size, err := strconv.ParseInt(fields["Size"], 10, 64)
	if err != nil {
		return entry, fmt.Errorf("package %s: size %q: %w", entry.Name, fields["Size"], err)
	}
	entry.Size = size
	for _, field := range []string{"Pre-Depends", "Depends"} {
		groups, err := parseRelations(fields[field])
		if err != nil {
			return entry, fmt.Errorf("package %s: %s: %w", entry.Name, field, err)
		}
		entry.Depends = append(entry.Depends, groups...)
	}
	provides, err := parseRelations(fields["Provides"])
	if err != nil {
		return entry, fmt.Errorf("package %s: Provides: %w", entry.Name, err)
	}
	for _, group := range provides {
		entry.Provides = append(entry.Provides, group...)
	}
	return entry, nil
}

// parseRelations reads a dependency field: groups separated by commas, the
// alternatives of a group by bars. An architecture qualifier names the same
// package, since an index holds one architecture.
func parseRelations(field string) ([][]Relation, error) {
	var groups [][]Relation
	for group := range strings.SplitSeq(field, ",") {
		var alternatives []Relation
		for alternative := range strings.SplitSeq(group, "|") {
			alternative = strings.TrimSpace(alternative)
			if alternative == "" {
				continue
			}
			var relation Relation
			name, rest, constrained := strings.Cut(alternative, "(")
			relation.Name, _, _ = strings.Cut(strings.TrimSpace(name), ":")
			if constrained {
				constraint, _, closed := strings.Cut(rest, ")")
				if !closed {
					return nil, fmt.Errorf("relation %q is not closed", alternative)
				}
				constraint = strings.TrimSpace(constraint)
				at := strings.IndexFunc(constraint, func(r rune) bool { return r != '<' && r != '>' && r != '=' })
				if at <= 0 {
					return nil, fmt.Errorf("relation %q names no version", alternative)
				}
				relation.Operator, relation.Version = constraint[:at], strings.TrimSpace(constraint[at:])
			}
			if relation.Name == "" {
				return nil, fmt.Errorf("relation %q names no package", alternative)
			}
			alternatives = append(alternatives, relation)
		}
		if len(alternatives) > 0 {
			groups = append(groups, alternatives)
		}
	}
	return groups, nil
}

// Closure returns the named packages and everything they depend on, sorted
// by name. A dependency one of several packages can satisfy is satisfied by
// one already chosen, or by the first alternative the index holds under its
// own name. Where only providers of a virtual package remain and there are
// several, the closure fails and names them: the caller chooses by naming
// one of them itself.
func (index *Index) Closure(names []string) ([]Package, error) {
	chosen := map[string]Package{}
	pending := slices.Clone(names)
	slices.Sort(pending)
	for _, name := range pending {
		if _, ok := index.packages[name]; !ok {
			return nil, fmt.Errorf("the archive holds no package %s", name)
		}
	}
	for len(pending) > 0 {
		name := pending[0]
		pending = pending[1:]
		if _, ok := chosen[name]; ok {
			continue
		}
		entry := index.packages[name]
		chosen[name] = entry
		for _, group := range entry.Depends {
			if index.satisfied(group, chosen, pending) {
				continue
			}
			choice, err := index.choose(entry.Name, group)
			if err != nil {
				return nil, err
			}
			pending = append(pending, choice)
		}
	}
	closure := make([]Package, 0, len(chosen))
	for _, entry := range chosen {
		closure = append(closure, entry)
	}
	slices.SortFunc(closure, func(a, b Package) int { return strings.Compare(a.Name, b.Name) })
	return closure, nil
}

// satisfied reports whether a chosen or pending package meets the group.
func (index *Index) satisfied(group []Relation, chosen map[string]Package, pending []string) bool {
	held := func(name string) (Package, bool) {
		if entry, ok := chosen[name]; ok {
			return entry, true
		}
		if slices.Contains(pending, name) {
			return index.packages[name], true
		}
		return Package{}, false
	}
	for _, alternative := range group {
		if entry, ok := held(alternative.Name); ok && satisfies(entry.Version, alternative.Operator, alternative.Version) {
			return true
		}
		for _, provider := range index.providers[alternative.Name] {
			if entry, ok := held(provider); ok && provides(entry, alternative) {
				return true
			}
		}
	}
	return false
}

// choose picks the package that satisfies a group none yet does.
func (index *Index) choose(dependent string, group []Relation) (string, error) {
	for _, alternative := range group {
		if entry, ok := index.packages[alternative.Name]; ok && satisfies(entry.Version, alternative.Operator, alternative.Version) {
			return entry.Name, nil
		}
	}
	for _, alternative := range group {
		var providers []string
		for _, provider := range index.providers[alternative.Name] {
			if provides(index.packages[provider], alternative) {
				providers = append(providers, provider)
			}
		}
		switch len(providers) {
		case 0:
		case 1:
			return providers[0], nil
		default:
			return "", fmt.Errorf("%s depends on %s, which %s provide: name one of them", dependent, alternative.Name, strings.Join(providers, ", "))
		}
	}
	return "", fmt.Errorf("%s depends on %s, which the archive does not hold", dependent, describe(group))
}

// provides reports whether a package provides what the relation asks. A
// versioned relation is met only by a provision that states a version.
func provides(entry Package, wanted Relation) bool {
	for _, provided := range entry.Provides {
		if provided.Name != wanted.Name {
			continue
		}
		if wanted.Operator == "" {
			return true
		}
		if provided.Operator == "=" && satisfies(provided.Version, wanted.Operator, wanted.Version) {
			return true
		}
	}
	return false
}

func describe(group []Relation) string {
	var names []string
	for _, alternative := range group {
		name := alternative.Name
		if alternative.Operator != "" {
			name += " (" + alternative.Operator + " " + alternative.Version + ")"
		}
		names = append(names, name)
	}
	return strings.Join(names, " | ")
}
