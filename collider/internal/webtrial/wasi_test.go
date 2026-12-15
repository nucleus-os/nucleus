package webtrial

import (
	"os"
	"strings"
)

// The standalone WASI comparison uses the released SDK's headers.
func wasiHeaders(must func(error), d, lib, cpp string) {
	const platform = "wasi"
	for _, sub := range []string{"", "/" + platform, "/" + platform + "/wasm32"} {
		must(os.MkdirAll(d+"/resources"+sub, 0755))
		files, e := os.ReadDir(lib + sub)
		must(e)
		for _, file := range files {
			name := file.Name()
			if name == platform || name == "wasm32" {
				continue
			}
			dest := d + "/resources" + sub + "/" + name
			if name == platform+"-libc.modulemap" {
				data, e := os.ReadFile(lib + sub + "/" + name)
				must(e)
				must(os.WriteFile(dest, []byte(strings.ReplaceAll(string(data), "  header ", "  textual header ")), 0644))
				continue
			}
			target := lib + sub + "/" + name
			if prior, err := os.Readlink(dest); err == nil && prior != target {
				must(os.Remove(dest))
			}
			if err := os.Symlink(target, dest); !os.IsExist(err) {
				must(err)
			}
		}
	}
	must(os.MkdirAll(d+"/headers", 0755))
	entries, e := os.ReadDir(cpp)
	must(e)
	for _, entry := range entries {
		if entry.Name() == "module.modulemap" {
			continue
		}
		e := os.Symlink(cpp+"/"+entry.Name(), d+"/headers/"+entry.Name())
		if !os.IsExist(e) {
			must(e)
		}
	}
}
