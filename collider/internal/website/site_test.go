package website

import (
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"regexp"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/webkitbindings"
	"github.com/nucleus-os/nucleus/collider/internal/webruntime"
)

// Exercise the real allowlist and archive, with small stand-ins for the
// compiled products. The grouped Chromium run exercises the actual Wasm.
func TestStaticDelivery(t *testing.T) {
	for _, app := range Names {
		t.Run(app, func(t *testing.T) {
			root, err := filepath.Abs("../../..")
			if err != nil {
				t.Fatal(err)
			}
			inputs := t.TempDir()
			write := func(file, data string) {
				if err := os.WriteFile(filepath.Join(inputs, file), []byte(data), 0644); err != nil {
					t.Fatal(err)
				}
			}
			write(app+".wasm", "first")
			write(app+".mjs", "loader")
			write("runtime.mjs", "bindings")
			write("private.o", "must never ship")
			env := &task.Env{Workspace: root, Tree: func(_ context.Context, producer string) (string, error) {
				switch producer {
				case webruntime.Name:
					return filepath.Join(root, "platforms/web/Runtime"), nil
				case webkitbindings.Name, "web.app." + app:
					return inputs, nil
				default:
					t.Fatalf("unexpected dependency %s", producer)
					return "", nil
				}
			}}
			build := func() http.Handler {
				outputs, err := Task(app).Run(t.Context(), env, t.TempDir())
				if err != nil {
					t.Fatal(err)
				}
				dir := filepath.Join(t.TempDir(), app)
				if err = archive.Extract(outputs["tree"], dir); err != nil {
					t.Fatal(err)
				}
				return http.StripPrefix("/nested/"+app, http.FileServer(http.Dir(dir)))
			}
			get := func(handler http.Handler, path string, status int) string {
				response := httptest.NewRecorder()
				handler.ServeHTTP(response, httptest.NewRequest("GET", "/nested/"+app+"/"+path, nil))
				if response.Code != status {
					t.Fatalf("%s returned %d, want %d", path, response.Code, status)
				}
				return response.Body.String()
			}
			entry := func(handler http.Handler) string {
				match := regexp.MustCompile(`src="\./(assets-[0-9a-f]+/)([^"]+)"`).FindStringSubmatch(get(handler, "", 200))
				if match == nil || get(handler, match[1]+match[2], 200) == "" {
					t.Fatal("missing entry module")
				}
				return match[1]
			}
			first := build()
			prefix := entry(first)
			if get(first, prefix+app+".wasm", 200) != "first" {
				t.Fatal("wrong binary")
			}
			get(first, prefix+app+".mjs", 200)
			get(first, prefix+"private.o", 404)
			get(first, "../trial", 404)
			for _, shared := range []string{"gpu.js", "canvas.js", "graphite.js"} {
				get(first, prefix+shared, 200)
			}
			hosted := 404
			if app != "land" && app != "showcase" {
				hosted = 200
			}
			get(first, prefix+"runtime.mjs", hosted)
			get(first, prefix+"application.js", hosted)
			notebook := 404
			if app == "notes" {
				notebook = 200
			}
			get(first, "survey.txt", notebook)
			for _, file := range []string{"notebook.js", "services.js", "document.js"} {
				get(first, prefix+file, notebook)
			}
			if app != "notes" {
				return
			}
			same := build()
			if entry(same) != prefix {
				t.Fatal("identical assets changed URLs")
			}
			write(app+".wasm", "second")
			next := build()
			current := entry(next)
			if current == prefix || get(next, current+app+".wasm", 200) != "second" {
				t.Fatal("stale binary")
			}
			get(next, prefix+app+".wasm", 404)
			get(first, current+app+".mjs", 404)
		})
	}
}
