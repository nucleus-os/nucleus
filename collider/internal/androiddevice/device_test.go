package androiddevice

import (
	"strings"
	"testing"
)

func TestSelectSerial(t *testing.T) {
	const one = "List of devices attached\nphone:1234\tdevice\n"
	const many = one + "emulator-5554\tdevice\n"
	for _, c := range []struct{ list, want, serial, problem string }{
		{"", "", "", "no Android device"},
		{one, "", "phone:1234", ""},
		{many, "", "", "multiple"},
		{many, "phone:1234", "phone:1234", ""},
		{one, "phone", "", "not found"},
		{one + "other\toffline\n", "other", "", "offline"},
		{one + "other\tunauthorized\n", "other", "", "unauthorized"},
	} {
		got, err := selectSerial(transports(c.list), c.want)
		if got != c.serial || (err == nil) != (c.problem == "") || err != nil && !strings.Contains(err.Error(), c.problem) {
			t.Errorf("%q with %q: got %q, %v", c.list, c.want, got, err)
		}
	}
}
