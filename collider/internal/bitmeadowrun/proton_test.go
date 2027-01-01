package bitmeadowrun

import "testing"

func TestDisplayNode(t *testing.T) {
	nodes := []string{"first", "second"}
	for _, tc := range []struct {
		nodes                  []string
		override, active, want string
	}{
		{nil, "", "", ""},
		{nodes[:1], "", "", "first"},
		{nodes, "", "second", "second"},
		{nodes, "", "all", ""},
		{nodes, "", "", ""},
		{nodes, "second", "first", "second"},
		{nodes, "invalid", "first", "invalid"},
	} {
		got, err := displayNode(tc.override, tc.nodes, func(node string) bool { return tc.active == "all" || node == tc.active })
		if got != tc.want || (err != nil) != (tc.want == "") {
			t.Errorf("%+v: got %q, %v", tc, got, err)
		}
	}
}
