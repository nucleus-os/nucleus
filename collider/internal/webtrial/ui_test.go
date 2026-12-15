package webtrial

import (
	"os"
	"testing"
)

func effectContext(t *testing.T, root, dir, file string) string {
	read := func(path string) []byte {
		data, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		return data
	}
	path := dir + "/GraphicsContext.swift"
	source := append(read(file), read(root+"/platforms/web/trial/EffectRecording.swift")...)
	if err := os.WriteFile(path, source, 0644); err != nil {
		t.Fatal(err)
	}
	return path
}
