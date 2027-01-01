package explain

import (
	"bytes"
	"encoding/json"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/trace"
)

func record(t *testing.T, task, key string, inputs identity.Inputs, reads ...trace.Read) Record {
	t.Helper()
	inputs.Task = task
	data, err := json.Marshal(inputs)
	if err != nil {
		t.Fatal(err)
	}
	return Record{Task: task, Key: key, Inputs: data, Reads: reads}
}

// A changed key is followed through every producer whose output it
// consumed to the inputs that changed first: one producer reached twice is
// explained once, and each kind of input is named for what it is.
func TestAChangeIsFollowedToItsFirstInputs(t *testing.T) {
	source := func(object string) []identity.Source {
		return []identity.Source{
			{Path: "collider/internal/recipe/recipe.go", Mode: "100644", Object: "r" + object},
			{Path: "collider/toolchain/pkgconfig/sys.pc", Mode: "100644", Object: "p" + object},
			{Path: "src/a.swift", Mode: "100644", Object: object},
		}
	}
	set := func(suffix, flags string) Set {
		read := trace.Read{Producer: "base", Slot: "out", Digest: "d" + suffix}
		return NewSet([]Record{
			record(t, "base", "base"+suffix, identity.Inputs{
				Sources: source(suffix), Tools: map[string]string{"swift": "6.4" + suffix},
				Arguments: []string{`{"flags":"` + flags + `","name":"Base"}`, "plain" + suffix},
			}),
			record(t, "left", "left"+suffix, identity.Inputs{Consumed: map[string]string{"base.out": "d" + suffix}}, read),
			record(t, "right", "right"+suffix, identity.Inputs{Consumed: map[string]string{"base.out": "d" + suffix}}, read),
			record(t, "top", "top"+suffix, identity.Inputs{
				Consumed: map[string]string{"left": "l" + suffix, "right": "r" + suffix},
			}, trace.Read{Producer: "left", Slot: "out", Digest: "l" + suffix}, trace.Read{Producer: "right", Slot: "out", Digest: "r" + suffix}),
		})
	}
	before, after := set("1", "-O"), set("2", "-Onone")

	explanation := Compare("top", before, after)
	if explanation.Verdict != "changed" || len(explanation.Changes) != 2 {
		t.Fatalf("explanation %+v", explanation)
	}
	left, right := explanation.Changes[0], explanation.Changes[1]
	if left.Producer != "left" || len(left.Causes) != 1 || left.Causes[0].Producer != "base" || left.Causes[0].Repeated {
		t.Fatalf("the first path: %+v", left)
	}
	if right.Producer != "right" || len(right.Causes) != 1 || !right.Causes[0].Repeated || len(right.Causes[0].Causes) != 0 {
		t.Fatalf("the second path repeats the producer: %+v", right)
	}
	var kinds []string
	for _, leaf := range Leaves(explanation.Changes) {
		kinds = append(kinds, leaf.Kind+" "+leaf.Name)
	}
	want := []string{
		"argument arguments[0].flags", "argument arguments[1]", "recipe collider/internal/recipe/recipe.go",
		"source collider/toolchain/pkgconfig/sys.pc", "source src/a.swift", "tool swift",
	}
	for _, name := range want {
		found := false
		for _, kind := range kinds {
			found = found || kind == name
		}
		if !found {
			t.Errorf("the first changed inputs %v lack %q", kinds, name)
		}
	}
	if len(kinds) != len(want) {
		t.Errorf("the first changed inputs are %v, want %v", kinds, want)
	}
	var text bytes.Buffer
	if err := explanation.Write(&text); err != nil {
		t.Fatal(err)
	}
	for _, line := range []string{"      tool swift: 6.41 → 6.42\n", "      argument arguments[0].flags: \"-O\" → \"-Onone\"\n", "explained above"} {
		if !strings.Contains(text.String(), line) {
			t.Errorf("the explanation lacks %q:\n%s", line, text.String())
		}
	}

	if added := Compare("top", Set{}, after); added.Verdict != "added" {
		t.Errorf("a task without an earlier description is %q", added.Verdict)
	}
	if removed := Compare("top", before, Set{}); removed.Verdict != "removed" {
		t.Errorf("a task without a later description is %q", removed.Verdict)
	}
}

// A plan is a large argument, so an explanation names the innermost values
// that differ, and of a list only the part that does.
func TestAChangedArgumentIsNamedByWhatDiffers(t *testing.T) {
	for _, test := range []struct{ before, after, want string }{
		{`{"commands":[{"name":"module","args":["-c","-O","-g"]},{"name":"compile"}]}`,
			`{"commands":[{"name":"module","args":["-c","-Osize","-wmo","-g"]},{"name":"compile"}]}`,
			`arguments[0].commands.module.args: "-O" → "-Osize" "-wmo"`},
		{`{"paths":["a","b","c"]}`, `{"paths":["a","c"]}`, `arguments[0].paths: "b" → nothing`},
		{`{"task":"t"}`, `{"task":"t","contract":true}`, `arguments[0].contract: nothing → true`},
		{`[{"name":"a"},{"name":"b"}]`, `[{"name":"c"},{"name":"b"}]`, `arguments[0]: {"name":"a"} → {"name":"c"}`},
		{`plain`, `{"name":"c"}`, `arguments[0]: plain → {"name":"c"}`},
		{`1`, `2`, `arguments[0]: 1 → 2`},
	} {
		var got []string
		for _, change := range arguments(0, test.before, test.after) {
			got = append(got, strings.TrimPrefix(change.Describe(), "argument "))
		}
		if len(got) != 1 || got[0] != test.want {
			t.Errorf("%s to %s is %q, want %q", test.before, test.after, got, test.want)
		}
	}
}

// A checkout remembers the last identity each task was satisfied under, and
// replaces it with the next.
func TestACheckoutRemembersEachTasksIdentity(t *testing.T) {
	workspace := t.TempDir()
	if _, ok := Recall(workspace, "framework.Base.release"); ok {
		t.Fatal("recalled a task never remembered")
	}
	first := record(t, "framework.Base.release", "one", identity.Inputs{})
	second := record(t, "framework.Base.release", "two", identity.Inputs{})
	for _, remembered := range []Record{first, second} {
		if err := Remember(workspace, remembered); err != nil {
			t.Fatal(err)
		}
	}
	if recalled, ok := Recall(workspace, "framework.Base.release"); !ok || recalled.Key != "two" {
		t.Fatalf("recalled %+v, %v", recalled, ok)
	}
	if all, err := Remembered(workspace); err != nil || len(all) != 1 || all["framework.Base.release"].Key != "two" {
		t.Fatalf("remembered %+v, %v", all, err)
	}
	// A task the checkout no longer declares is forgotten.
	if err := Forget(workspace, func(task string) bool { return task == "framework.Base.release" }); err != nil {
		t.Fatal(err)
	}
	if _, ok := Recall(workspace, "framework.Base.release"); ok {
		t.Fatal("recalled a forgotten task")
	}
}
