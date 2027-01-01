package affected

import (
	"context"
	"encoding/json"
	"errors"
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/explain"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/testlane"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/trace"
)

// A small product: views over a model no suite of its own covers, a shell
// that draws with views, and an application that only links them.
func product(t *testing.T) (framework.Graph, []testlane.Lane, framework.Build) {
	t.Helper()
	library := func(name, area string, imports ...string) framework.Module {
		return framework.Module{Name: name, Kind: framework.Library, Domain: "model", Path: area + "/Sources/" + name, Imports: framework.Imports(imports...)}
	}
	suite := func(name, area string, imports ...string) framework.Module {
		return framework.Module{Name: name, Kind: framework.TestSuite, Domain: "validation", Path: area + "/Tests/" + name, Imports: framework.Imports(imports...)}
	}
	graph, err := framework.NewGraph(framework.Declarations{Modules: []framework.Module{
		library("Model", "model"),
		library("Views", "views", "Model"),
		library("Shell", "shell", "Views"),
		library("App", "app", "Views"),
		suite("ViewTests", "views", "Views", "Model"),
		suite("ShellTests", "shell", "Shell", "Views"),
		suite("AppTests", "app", "App"),
	}})
	if err != nil {
		t.Fatal(err)
	}
	build := framework.Build{Graph: graph, Configuration: framework.Release, Role: role.Linux}
	lane := func(suite string) testlane.Lane {
		return testlane.Lane{Name: "test." + suite, Build: build, Suites: []string{suite}}
	}
	gpu := lane("ShellTests")
	gpu.Name, gpu.Hardware = "test.gpu", "a GPU"
	return graph, []testlane.Lane{lane("ViewTests"), lane("ShellTests"), lane("AppTests"), gpu}, build
}

// groups names each lane's group for a change to module with effects.
func groups(t *testing.T, changed string, effects map[string]Effect) (string, []string) {
	t.Helper()
	graph, lanes, build := product(t)
	modules := []framework.Module{graph.Module(changed)}
	var built []string
	reach, err := Follow(graph, lanes, build, modules, func(names []string) (map[string]Effect, error) {
		built = append(built, names...)
		found := map[string]Effect{}
		for _, name := range names {
			found[name] = Effect{Interface: Unchanged, Code: Unchanged}
			if effect, ok := effects[name]; ok {
				found[name] = effect
			}
		}
		return found, nil
	})
	if err != nil {
		t.Fatal(err)
	}
	reached := map[string]bool{}
	for _, lane := range lanes {
		reached[lane.Name] = true
	}
	_, found := Lanes(graph, lanes, role.Linux, modules, reach, reached)
	var described []string
	for _, lane := range found {
		described = append(described, strings.TrimPrefix(lane.Name, "test.")+"="+string(lane.Group))
	}
	slices.Sort(built)
	return strings.Join(described, " "), built
}

func TestLanesAreSortedByHowCloselyTheChangeTouchesThem(t *testing.T) {
	for _, test := range []struct {
		name, module string
		effects      map[string]Effect
		want         string
		built        []string
	}{
		{
			"behind its interface", "Views", map[string]Effect{"Views": {Unchanged, Changed}},
			"ViewTests=direct ShellTests=downstream AppTests=downstream gpu=downstream", []string{"Views"},
		}, {
			"an interface one importer uses", "Views",
			map[string]Effect{"Views": {Changed, Changed}, "Shell": {Unchanged, Changed}},
			"ViewTests=direct ShellTests=contract gpu=contract AppTests=downstream", []string{"App", "Shell", "ShellTests", "ViewTests", "Views"},
		}, {
			"an importer nothing records", "Views",
			map[string]Effect{"Views": {Changed, Changed}, "App": {Unknown, Unknown}},
			"ViewTests=direct AppTests=contract ShellTests=downstream gpu=downstream", []string{"App", "AppTests", "Shell", "ShellTests", "ViewTests", "Views"},
		}, {
			"a suite that itself compiles differently", "Views",
			map[string]Effect{"Views": {Changed, Changed}, "ShellTests": {Unchanged, Changed}},
			"ViewTests=direct ShellTests=contract gpu=contract AppTests=downstream", []string{"App", "Shell", "ShellTests", "ViewTests", "Views"},
		}, {
			"a module without a suite of its own", "Model", map[string]Effect{"Model": {Unchanged, Changed}},
			"ViewTests=direct ShellTests=downstream AppTests=downstream gpu=downstream", []string{"Model"},
		}, {
			"a suite", "ShellTests", nil,
			"ShellTests=direct gpu=direct ViewTests=downstream AppTests=downstream", nil,
		},
	} {
		got, built := groups(t, test.module, test.effects)
		if got != test.want {
			t.Errorf("%s:\n got %s\nwant %s", test.name, got, test.want)
		}
		if !slices.Equal(built, test.built) {
			t.Errorf("%s built %v, want %v", test.name, built, test.built)
		}
	}
}

func TestALaneThatNeedsHardwareSaysSo(t *testing.T) {
	graph, lanes, _ := product(t)
	modules := []framework.Module{graph.Module("Shell")}
	_, found := Lanes(graph, lanes, role.Linux, modules, Reach{}, nil)
	needs := map[string]string{}
	for _, lane := range found {
		needs[lane.Name] = lane.Needs
	}
	if want := map[string]string{"test.ShellTests": "", "test.gpu": "a GPU"}; !maps.Equal(needs, want) {
		t.Errorf("got %v, want %v", needs, want)
	}
}

// A benchmark is named for what it times, and covers nothing: a module only
// it uses has no lane that judges it.
func TestABenchmarkMeasuresAChangeAndCoversNothing(t *testing.T) {
	graph, err := framework.NewGraph(framework.Declarations{Modules: []framework.Module{
		{Name: "Views", Kind: framework.Library, Domain: "model", Path: "views/Sources/Views"},
		{Name: "Beneath", Kind: framework.Library, Domain: "model", Path: "views/Sources/Beneath"},
		{Name: "Timed", Kind: framework.Library, Domain: "model", Path: "views/Sources/Timed", Imports: framework.Imports("Beneath")},
		{Name: "ViewTests", Kind: framework.TestSuite, Domain: "validation", Path: "views/Tests/ViewTests", Imports: framework.Imports("Views")},
		{Name: "Clock", Kind: framework.Executable, Domain: "validation", Path: "views/Benchmarks/Clock", Imports: framework.Imports("Views", "Timed")},
	}})
	if err != nil {
		t.Fatal(err)
	}
	build := framework.Build{Graph: graph, Configuration: framework.Release, Role: role.Linux}
	lanes := []testlane.Lane{
		{Name: "benchmark.clock", Build: build, Executables: []string{"Clock"}, Measure: true, Hardware: "a quiet machine"},
		{Name: "test.ViewTests", Build: build, Suites: []string{"ViewTests"}},
	}
	for _, test := range []struct {
		module, want string
		covered      bool
	}{
		{"Views", "test.ViewTests=direct benchmark.clock=measures", true},
		{"Timed", "benchmark.clock=measures", false},
		{"Beneath", "", false},
		{"Clock", "benchmark.clock=measures", false},
	} {
		modules, found := Lanes(graph, lanes, role.Linux, []framework.Module{graph.Module(test.module)}, Reach{}, nil)
		var got []string
		for _, lane := range found {
			got = append(got, lane.Name+"="+string(lane.Group))
		}
		if strings.Join(got, " ") != test.want || modules[0].Covered != test.covered {
			t.Errorf("%s: got %v, covered %v", test.module, got, modules[0].Covered)
		}
	}
}

func canonical(t *testing.T, inputs identity.Inputs) (string, json.RawMessage) {
	t.Helper()
	key, encoded, err := inputs.Key()
	if err != nil {
		t.Fatal(err)
	}
	return key, encoded
}

// The key a task had at the base comes from its inputs now, with the base's
// sources and the outputs its producers wrote then.
func TestBeforeFindsWhatTheBaseBuilt(t *testing.T) {
	source := func(path, object string) identity.Source {
		return identity.Source{Path: path, Mode: "100644", Object: object}
	}
	// A compile's arguments name its sources, as its plan does. It has none
	// without a source.
	arguments := func(sources []identity.Source) ([]string, error) {
		if len(sources) == 0 {
			return nil, errors.New("nothing to compile")
		}
		var names []string
		for _, source := range sources {
			names = append(names, source.Path)
		}
		slices.Sort(names)
		return names, nil
	}
	inputs := func(name, consumed string, sources ...identity.Source) identity.Inputs {
		named, _ := arguments(sources)
		in := identity.Inputs{Task: name, Arguments: named, Sources: sources}
		if consumed != "" {
			in.Consumed = map[string]string{"views.interface": consumed}
		}
		return in
	}
	result := func(in identity.Inputs, outputs map[string]string, reads ...trace.Read) plan.Result {
		key, encoded := canonical(t, in)
		return plan.Result{Task: in.Task, Key: key, Inputs: encoded, Outputs: outputs, Reads: reads}
	}
	read := trace.Read{Producer: "views", Slot: "interface", Digest: "new"}
	results := []plan.Result{
		result(inputs("views", "", source("views/edited", "2"), source("views/added", "3"), source("views/kept", "4")), map[string]string{"interface": "new", "objects": "new"}),
		result(inputs("shell", "new", source("shell/kept", "5")), map[string]string{"interface": "same", "objects": "same"}, read),
		result(inputs("app", "new", source("app/kept", "6")), map[string]string{"objects": "now"}, read),
		result(inputs("other", "", source("other/kept", "7")), map[string]string{"objects": "untouched"}),
		result(inputs("created", "", source("created/added", "8")), map[string]string{"interface": "new", "objects": "new"}),
	}
	edits := []Edit{
		{Path: "created/added"},
		{Path: "views/edited", Before: source("views/edited", "1")},
		{Path: "views/added"},
		{Path: "views/removed", Before: source("views/removed", "0"), Removed: true},
	}
	viewsBase, _ := canonical(t, inputs("views", "", source("views/edited", "1"), source("views/kept", "4"), source("views/removed", "0")))
	shellBase, _ := canonical(t, inputs("shell", "old", source("shell/kept", "5")))
	stored := map[string]map[string]string{
		viewsBase: {"interface": "old", "objects": "old"},
		shellBase: {"interface": "same", "objects": "same"},
	}
	compiles := map[string]Compile{
		"views": {Directory: "views", Arguments: arguments}, "created": {Directory: "created", Arguments: arguments},
	}
	before, err := Before(t.Context(), results, edits, compiles,
		func(_ context.Context, key string) (map[string]string, error) { return stored[key], nil })
	if err != nil {
		t.Fatal(err)
	}
	want := map[string]Effect{
		"views": {Changed, Changed}, "shell": {Unchanged, Unchanged},
		"app": {Unknown, Unknown}, "other": {Unchanged, Unchanged},
		"created": {Unknown, Unknown},
	}
	for _, result := range results {
		if got := Compare(result, before); got != want[result.Task] {
			t.Errorf("%s: got %v, want %v", result.Task, got, want[result.Task])
		}
	}
}

func TestReachedFollowsEveryReaderOfAnEdit(t *testing.T) {
	graph, _, _ := product(t)
	record := func(source string, reads ...string) explain.Record {
		_, encoded := canonical(t, identity.Inputs{Sources: []identity.Source{{Path: source}}})
		found := explain.Record{Inputs: encoded}
		for _, producer := range reads {
			found.Reads = append(found.Reads, trace.Read{Producer: producer})
		}
		return found
	}
	order := []string{"views", "shell", "lane", "other"}
	keys := explain.Set{
		"views": record("views/Sources/Views/kept"), "shell": record("shell/Sources/Shell/kept", "views"),
		"lane": record("tools/lane", "shell"), "other": record("other"),
	}
	for _, test := range []struct {
		edit         Edit
		want, unread string
	}{
		{Edit{Path: "shell/Sources/Shell/kept"}, "lane shell", ""},
		{Edit{Path: "views/Sources/Views/gone", Removed: true}, "lane shell views", ""},
		{Edit{Path: "docs/notes"}, "", "docs/notes"},
		{Edit{Path: baseline}, "lane other shell views", ""},
	} {
		reached, unread, err := Reached(graph, order, keys, []Edit{test.edit})
		if err != nil {
			t.Fatal(err)
		}
		if got := strings.Join(slices.Sorted(maps.Keys(reached)), " "); got != test.want || strings.Join(unread, " ") != test.unread {
			t.Errorf("%s reached %q and left %v unread", test.edit.Path, got, unread)
		}
	}
}

func TestEditsCompareTheCheckoutWithWhereItsWorkBegan(t *testing.T) {
	root := t.TempDir()
	run := func(args ...string) {
		t.Helper()
		command := exec.Command("git", append([]string{"-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false"}, args...)...)
		command.Dir = root
		if output, err := command.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v: %s", args, err, output)
		}
	}
	write := func(path, text string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(root, path), []byte(text), 0644); err != nil {
			t.Fatal(err)
		}
	}
	run("init", "-q", "-b", "main")
	for _, name := range []string{"committed", "uncommitted", "removed", "kept"} {
		write(name, name)
	}
	run("add", ".")
	run("commit", "-qm", "base")
	run("checkout", "-qb", "work")
	write("committed", "edited")
	run("commit", "-qam", "work")
	run("checkout", "-q", "main")
	write("kept", "moved on main")
	run("commit", "-qam", "main moves on")
	run("checkout", "-q", "work")
	write("uncommitted", "edited")
	write("untracked", "new")
	if err := os.Remove(filepath.Join(root, "removed")); err != nil {
		t.Fatal(err)
	}
	_, edits, err := Edits(t.Context(), root, "main")
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, edit := range edits {
		state := "edited"
		switch {
		case edit.Removed:
			state = "removed"
		case edit.Before.Object == "":
			state = "added"
		}
		got = append(got, edit.Path+"="+state)
	}
	slices.Sort(got)
	if want := "committed=edited removed=removed uncommitted=edited untracked=added"; strings.Join(got, " ") != want {
		t.Errorf("got %v, want %s", got, want)
	}
	// Each file reads as it was where the work began.
	contents := Contents(t.Context(), root, edits)
	for _, name := range []string{"committed", "uncommitted", "removed", "kept"} {
		if data, err := contents(name); err != nil || string(data) != name {
			t.Errorf("%s held %q (%v)", name, data, err)
		}
	}
}
