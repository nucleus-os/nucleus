package check

import (
	"slices"
	"strings"
	"testing"
)

func TestCommandContract(t *testing.T) {
	const header = "\x00asm\x01\x00\x00\x00"
	const memory = "\x05\x04\x01\x01\x14\x40"
	function := func(module, name string) string {
		body := "\x01" + string(byte(len(module))) + module + string(byte(len(name))) + name + "\x00\x00"
		return "\x02" + string(byte(len(body))) + body
	}
	const wasi = "wasi_snapshot_preview1"
	input := header + function(wasi, "fd_write") + memory
	got, err := inspect([]byte(input), false)
	if err != nil || got.InitialPages != 20 || got.MaximumPages == nil || *got.MaximumPages != 64 ||
		!slices.Equal(got.Imports, []string{wasi + ".fd_write"}) {
		t.Fatalf("contract %+v, error %v", got, err)
	}
	for _, name := range []string{"clock_res_get", "clock_time_get", "poll_oneoff", "path_unlink_file"} {
		data := []byte(header + function(wasi, name) + memory)
		if _, err := inspect(data, false); err == nil {
			t.Errorf("command accepted %s", name)
		}
		if _, err := inspect(data, true); (err == nil) != (name != "path_unlink_file") {
			t.Errorf("application import %s: %v", name, err)
		}
	}
	for i := range len(input) {
		if _, err := inspect([]byte(input[:i]), false); err == nil {
			t.Errorf("accepted command truncated at %d", i)
		}
	}
	for name, sections := range map[string]string{
		"browser":          function("env", "fd_write") + memory,
		"socket":           function(wasi, "sock_send") + memory,
		"imported memory":  strings.TrimSuffix(function(wasi, "fd_write"), "\x00\x00") + "\x02\x00" + memory,
		"shared":           "\x05\x04\x01\x03\x14\x40",
		"wasm64":           "\x05\x03\x01\x04\x14",
		"oversize":         "\x02\xff\xff\xff\xff\x10" + memory,
		"truncated import": "\x02\x02\x01\x80" + memory,
	} {
		if _, err := inspect([]byte(header+sections), false); err == nil {
			t.Errorf("accepted %s", name)
		}
	}
}
