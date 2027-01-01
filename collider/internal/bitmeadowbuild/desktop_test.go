package bitmeadowbuild

import "testing"

func TestDesktopProduct(t *testing.T) {
	const first = `{"name":"First","type":{"executable":null}}`
	const second = `{"name":"Second","type":{"executable":null}}`
	const library = `{"name":"Library","type":{"library":["automatic"]}}`
	for _, tc := range []struct{ products, selection, want string }{
		{library, "", ""},
		{library + "," + first, "", "First"},
		{first + "," + second, "", ""},
		{first + "," + second, "Second", "Second"},
		{first, "Missing", ""},
		{`{"name":"../escape","type":{"executable":null}}`, "", ""},
	} {
		got, err := executableProduct([]byte(`{"products":[`+tc.products+`]}`), tc.selection)
		if got != tc.want || (err == nil) != (tc.want != "") {
			t.Errorf("%s selecting %q: %q %v", tc.products, tc.selection, got, err)
		}
	}
}
