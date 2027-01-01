// Package selftest says which of Collider's own tests a hosted system still
// has to run. Linux runs all of them on every push. Windows and the Mac run
// the packages whose code or tests differ by system, and of those only the
// ones that something they are built from or read has changed since they last
// passed there: each package has a key, as a task does, and protected main
// signs a record of the keys that passed.
//
// The jobs that run them check out Checkout and nothing else of the
// repository, so a test that reads what no key covers finds no such file.
package selftest

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"go/ast"
	"go/build"
	"go/parser"
	"go/token"
	"path"
	"path/filepath"
	"slices"
	"strconv"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
)

// module is Collider's directory in the repository.
const module = "collider"

// Checkout is what the jobs that run a selection hold of the repository, as
// repository paths. Preparing a role initializes submodules.
var Checkout = []string{module, "tools", ".agents/skills/collider", ".github/actions", ".gitmodules"}

// harness is what every package's tests run with: the Go toolchain and
// modules, what starts them, and the declarations of the roles and their
// toolchains, which tests read through the packages they test. It holds the
// rules of the selection and the workflow that follows them too, so a change
// to either runs everything they decide about.
var harness = []string{
	"collider/go.mod", "collider/go.sum", "collider/roles.json", "collider/toolchain",
	"tools/collider", "tools/install-go.sh", ".github/actions/collider-check", ".github/actions/windows-role",
	"collider/internal/selftest", ".github/workflows/ci.yml",
}

// reads are the repository paths, beyond the harness and the packages a
// test is built from, that a package's tests open or run.
var reads = map[string][]string{
	"cmd/collider":         {".agents/skills/collider"},
	"cmd/bitmeadowpackage": {"tools/publish-bitmeadow-cli.py"},
	// Its fixture is a checkout that holds every recipe.
	"internal/framework": {module},
	"internal/release":   {"tools/publish-bitmeadow-sdk.py"},
}

// builds are the packages a package's tests compile and run as programs,
// which no import shows.
var builds = map[string][]string{
	"internal/bitmeadowinstall": {"cmd/bitmeadow"},
}

// portable are the tests, of packages that also have tests of the system,
// that judge only what every host derives alike: the keys of the frameworks,
// the commands that build them, and a module map against the declarations.
// They read the repository, and those of the frameworks take most of their
// package's time, so Linux alone runs them on a push. Each hosted job holds
// the keys it derives against the planner's as well.
var portable = map[string][]string{
	"internal/fixture": {"TestWindowsModuleMapNamesDeclaredOwners"},
	"internal/framework": {
		"TestEveryModuleHasALowering", "TestFrameworkSandboxDoesNotInvalidateSkia", "TestIncludedCheckoutIsKeyed",
		"TestInvalidationMatrix", "TestResolutionsAgree",
	},
}

// systems are the systems a selection is made for, by role.
var systems = map[string]identity.System{
	role.Windows: {OS: "windows", Arch: "amd64"},
	role.MacOS:   {OS: "darwin", Arch: "arm64"},
}

// Roles are the roles whose tests are selected, in name order.
func Roles() []string { return []string{role.MacOS, role.Windows} }

// Skipped is the pattern of the tests a selection leaves to Linux, as
// go test -skip takes it.
func Skipped() string {
	var names []string
	for _, tests := range portable {
		names = append(names, tests...)
	}
	slices.Sort(names)
	return "^(" + strings.Join(names, "|") + ")$"
}

// Outstanding are the packages of keys, by name and in name order, that
// passed does not hold under their keys.
func Outstanding(keys, passed map[string]string) []string {
	names := []string{}
	for name, key := range keys {
		if passed[name] != key {
			names = append(names, name)
		}
	}
	slices.Sort(names)
	return names
}

// goPackage is one directory of Go files, with the files beneath it that
// belong to no other package.
type goPackage struct {
	code, tests, data []identity.Source
}

// tree is Collider's packages by their directories in the module.
type tree struct {
	root     string
	packages map[string]*goPackage
	shared   []identity.Source
	extra    map[string][]identity.Source
}

// Keys returns the key of every package whose tests host runs, by the
// package's directory in Collider's module. root is the checkout.
func Keys(ctx context.Context, root, host string) (map[string]string, error) {
	system, ok := systems[host]
	if !ok {
		return nil, fmt.Errorf("no selection of Collider's tests is made for %s", host)
	}
	read, err := readTree(ctx, root)
	if err != nil {
		return nil, err
	}
	keys := map[string]string{}
	for name, tested := range read.packages {
		// Go has nothing to run where it builds none of a package's tests.
		runs := false
		for _, source := range tested.tests {
			built, err := read.built(source, system)
			if err != nil {
				return nil, err
			}
			runs = runs || built
		}
		if !runs {
			continue
		}
		differs, err := read.differs(tested)
		if err != nil {
			return nil, err
		}
		if !differs {
			continue
		}
		sources, err := read.sources(name, system)
		if err != nil {
			return nil, err
		}
		data, err := json.Marshal(struct {
			Package string            `json:"package"`
			System  identity.System   `json:"system"`
			Sources []identity.Source `json:"sources"`
		}{name, system, sources})
		if err != nil {
			return nil, err
		}
		digest := sha256.Sum256(data)
		keys[name] = hex.EncodeToString(digest[:])
	}
	return keys, nil
}

func readTree(ctx context.Context, root string) (*tree, error) {
	ctx = identity.WithSnapshot(ctx)
	sources, err := identity.GitSources(ctx, root, []string{module})
	if err != nil {
		return nil, err
	}
	read := &tree{root: root, packages: map[string]*goPackage{}, extra: map[string][]identity.Source{}}
	inside := func(source identity.Source) string { return strings.TrimPrefix(source.Path, module+"/") }
	for _, source := range sources {
		name := inside(source)
		if directory := path.Dir(name); path.Ext(name) == ".go" && !strings.Contains(name, "testdata/") && read.packages[directory] == nil {
			read.packages[directory] = &goPackage{}
		}
	}
	for _, source := range sources {
		name := inside(source)
		owner := path.Dir(name)
		for read.packages[owner] == nil && owner != "." {
			owner = path.Dir(owner)
		}
		into := read.packages[owner]
		switch {
		case into == nil:
		case path.Dir(name) != owner || path.Ext(name) != ".go":
			into.data = append(into.data, source)
		case strings.HasSuffix(name, "_test.go"):
			into.tests = append(into.tests, source)
		default:
			into.code = append(into.code, source)
		}
	}
	if read.shared, err = identity.GitSources(ctx, root, harness); err != nil {
		return nil, err
	}
	for name, paths := range reads {
		if read.packages[name] == nil {
			return nil, fmt.Errorf("collider has no package %s", name)
		}
		if read.extra[name], err = identity.GitSources(ctx, root, paths); err != nil {
			return nil, err
		}
		if len(read.extra[name]) == 0 {
			return nil, fmt.Errorf("the tests of %s read %s, which the checkout does not hold", name, strings.Join(paths, " and "))
		}
	}
	return read, nil
}

// differs reports whether any of a package's own code or tests is built for
// some systems and not others, or asks which system it runs on.
func (read *tree) differs(tested *goPackage) (bool, error) {
	for _, source := range slices.Concat(tested.code, tested.tests) {
		windows, err := read.built(source, systems[role.Windows])
		if err != nil {
			return false, err
		}
		mac, err := read.built(source, systems[role.MacOS])
		if err != nil {
			return false, err
		}
		linux, err := read.built(source, identity.System{OS: "linux", Arch: "amd64"})
		if err != nil {
			return false, err
		}
		if windows != linux || mac != linux {
			return true, nil
		}
		parsed, err := parser.ParseFile(token.NewFileSet(), read.path(source), nil, 0)
		if err != nil {
			return false, err
		}
		asks := false
		ast.Inspect(parsed, func(node ast.Node) bool {
			if selector, ok := node.(*ast.SelectorExpr); ok && (selector.Sel.Name == "GOOS" || selector.Sel.Name == "GOARCH") {
				if from, ok := selector.X.(*ast.Ident); ok && from.Name == "runtime" {
					asks = true
				}
			}
			return !asks
		})
		if asks {
			return true, nil
		}
	}
	return false, nil
}

func (read *tree) path(source identity.Source) string {
	return filepath.Join(read.root, filepath.FromSlash(source.Path))
}

// built reports whether Go compiles a file for system.
func (read *tree) built(source identity.Source, system identity.System) (bool, error) {
	target := build.Default
	target.GOOS, target.GOARCH, target.CgoEnabled, target.BuildTags, target.ToolTags = system.OS, system.Arch, false, nil, nil
	file := read.path(source)
	return target.MatchFile(filepath.Dir(file), filepath.Base(file))
}

// sources are what the tests of the package at name are built from and read
// on system: its files, the code of each package they import, directly or
// not, or run as a program, and what is declared for it.
func (read *tree) sources(name string, system identity.System) ([]identity.Source, error) {
	found := map[string]identity.Source{}
	keep := func(sources []identity.Source) {
		for _, source := range sources {
			found[source.Path] = source
		}
	}
	keep(read.shared)
	keep(read.extra[name])
	keep(read.packages[name].data)
	seen := map[string]bool{}
	pending := append([]string{name}, builds[name]...)
	compiled := func(sources []identity.Source) error {
		for _, source := range sources {
			built, err := read.built(source, system)
			if err != nil {
				return err
			}
			if !built {
				continue
			}
			keep([]identity.Source{source})
			parsed, err := parser.ParseFile(token.NewFileSet(), read.path(source), nil, parser.ImportsOnly)
			if err != nil {
				return err
			}
			for _, spec := range parsed.Imports {
				imported, err := strconv.Unquote(spec.Path.Value)
				if err != nil {
					return err
				}
				if own, ok := strings.CutPrefix(imported, identity.Module+"/"); ok {
					pending = append(pending, own)
				}
			}
		}
		return nil
	}
	if err := compiled(read.packages[name].tests); err != nil {
		return nil, err
	}
	for len(pending) > 0 {
		current := pending[len(pending)-1]
		pending = pending[:len(pending)-1]
		if seen[current] {
			continue
		}
		seen[current] = true
		imported := read.packages[current]
		if imported == nil {
			return nil, fmt.Errorf("%s reads package %s, which collider does not hold", name, current)
		}
		if err := compiled(imported.code); err != nil {
			return nil, err
		}
		// A package embeds files beside its code. Its own tests alone read
		// its testdata.
		for _, source := range imported.data {
			if !strings.Contains(source.Path, "/testdata/") {
				keep([]identity.Source{source})
			}
		}
	}
	sources := make([]identity.Source, 0, len(found))
	for _, source := range found {
		sources = append(sources, source)
	}
	slices.SortFunc(sources, func(a, b identity.Source) int { return strings.Compare(a.Path, b.Path) })
	return sources, nil
}
