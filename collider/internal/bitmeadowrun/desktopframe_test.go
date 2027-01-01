package bitmeadowrun

import (
	"errors"
	"image/color"
	"image/png"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestDesktopFrame(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "frame.png")
	if err := os.WriteFile(filepath.Join(dir, "bgra"), []byte("1 1\n\x03\x02\x01\xff"), 0600); err != nil {
		t.Fatal(err)
	}
	if ok, err := desktopFrame(dir, path); ok || err != nil {
		t.Fatalf("a copy without feedback completed the check: %v %v", ok, err)
	}
	report := filepath.Join(dir, "result")
	if err := os.WriteFile(report, []byte("presented"), 0600); err != nil {
		t.Fatal(err)
	}
	if ok, err := desktopFrame(dir, path); !ok || err != nil {
		t.Fatal(ok, err)
	}
	f, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	frame, err := png.Decode(f)
	if err != nil {
		t.Fatal(err)
	}
	if got := frame.At(0, 0); got != (color.RGBA{R: 1, G: 2, B: 3, A: 255}) {
		t.Fatal(got)
	}
	if ok, err := desktopFrame(dir, path); ok || !errors.Is(err, os.ErrExist) {
		t.Fatal("overwrote capture", ok, err)
	}
	if err := os.WriteFile(report, []byte("error discarded"), 0600); err != nil {
		t.Fatal(err)
	}
	if ok, err := desktopFrame(dir, ""); ok || err == nil || !strings.Contains(err.Error(), "discarded") {
		t.Fatalf("discard lost: %v %v", ok, err)
	}
}

func TestInvalidDesktopFrame(t *testing.T) {
	for _, data := range []string{"", "0 1\n", "4294967295 4294967295\n", "1 1\nabc", "1 1\nabcde"} {
		if _, err := readFrame(strings.NewReader(data)); err == nil {
			t.Errorf("accepted %q", data)
		}
	}
}
