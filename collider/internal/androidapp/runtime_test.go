package androidapp

import (
	"reflect"
	"strings"
	"testing"
)

func TestRuntimeResolution(t *testing.T) {
	const core = "libswiftCore.so"
	const dispatch = "libdispatch.so"
	inputs := map[string][]provider{
		HostSO: {{source: "app"}}, BridgeSO: {{source: "SwiftJava"}}, core: {{source: "SDK"}},
		dispatch: {{source: "SDK"}}, "libTesting.so": {{source: "SDK"}},
	}
	needs := map[string][]string{
		HostSO:   {BridgeSO, core, "libandroid.so"},
		BridgeSO: {core, dispatch},
		core:     {"libc.so"},
		dispatch: {core, "liblog.so"},
	}
	inspected := map[string]int{}
	inspect := func(name string, _ provider) ([]string, error) {
		inspected[name]++
		return needs[name], nil
	}
	got, err := resolveRuntime(inputs, inspect)
	if err != nil || !reflect.DeepEqual(got, needs) {
		t.Fatalf("closure %v: %v", got, err)
	}
	for name := range needs {
		if inspected[name] != 1 {
			t.Fatalf("%s visited %d times", name, inspected[name])
		}
	}
	delete(inputs, dispatch)
	if _, err := resolveRuntime(inputs, inspect); err == nil || !strings.Contains(err.Error(), HostSO+" -> "+BridgeSO+" -> missing runtime "+dispatch) {
		t.Fatalf("missing dependency chain: %v", err)
	}
	inputs[dispatch] = []provider{{source: "SDK"}, {source: "other"}}
	if _, err := resolveRuntime(inputs, inspect); err == nil || !strings.Contains(err.Error(), BridgeSO+" -> conflicting providers for "+dispatch+": SDK and other") {
		t.Fatalf("conflict: %v", err)
	}
}
