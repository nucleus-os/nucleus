package testlane

import (
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

func TestRenderDocCaptureIsPrivateAndRequiresOutput(t *testing.T) {
	root := t.TempDir()
	write := func(name, contents string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(name), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(name, []byte(contents), 0600); err != nil {
			t.Fatal(err)
		}
	}
	write(filepath.Join(root, "lib", "librenderdoc.so"), "fixture")
	write(filepath.Join(root, "etc/vulkan/implicit_layer.d/renderdoc_capture.json"),
		`{"file_format_version":"1.1.2","layer":{"name":"VK_LAYER_RENDERDOC_Capture","library_path":"/build/lib.so","enable_environment":{"CAPTURE":"1"}}}`)
	lane := Lane{Name: "test.gpu-headless.linux-x86_64"}
	request := task.TestSelection{Filters: []string{"backdrop"}}
	for _, patterns := range [][]string{nil, {"test.*"}, {"test.gpu-drm.linux-x86_64", lane.Name}} {
		if _, err := NewRenderDocCapture(root, root, patterns, request); err == nil {
			t.Fatalf("accepted %v", patterns)
		}
	}
	ordinary := lane.selection(&task.Env{Test: request})
	capture, err := NewRenderDocCapture(root, root, []string{lane.Name}, request)
	if err != nil {
		t.Fatal(err)
	}
	request.RenderDoc = capture
	selected := lane.selection(&task.Env{Test: request})
	if ordinary.RenderDoc != nil || selected.RenderDoc != capture || !slices.Equal(ordinary.Filters, selected.Filters) {
		t.Fatalf("ordinary %+v, capture %+v", ordinary, selected)
	}
	env, err := renderDocEnvironment(capture)
	if err != nil || !slices.Contains(env, "VK_ADD_LAYER_PATH="+capture.Directory) {
		t.Fatalf("layer search path %v: %v", env, err)
	}
	data, err := os.ReadFile(filepath.Join(capture.Directory, "renderdoc.json"))
	if err != nil {
		t.Fatal(err)
	}
	var manifest struct{ Layer map[string]any }
	if err := json.Unmarshal(data, &manifest); err != nil || manifest.Layer["library_path"] != capture.Library || manifest.Layer["enable_environment"] != nil {
		t.Fatalf("manifest %s: %v", data, err)
	}
	file := filepath.Join(capture.Directory, "backdrop.rdc")
	write(file, "")
	if err := checkCaptures(capture.Directory); err == nil {
		t.Fatal("an empty capture passed")
	}
	write(file, "recording")
	if err := checkCaptures(capture.Directory); err != nil {
		t.Fatal(err)
	}
	if _, err := renderDocEnvironment(capture); err == nil {
		t.Fatal("reused a previous capture directory")
	}
}
