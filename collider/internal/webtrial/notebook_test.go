package webtrial

import (
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/role"
)

// Linux includes the binary in the grouped manifest. macOS runs the
// same client and loopback server independently with the host Xcode.
func nativeNotebook(t *testing.T, root, d, src, stage string) {
	must := check(t)
	host, err := role.Host()
	must(err)
	if (stage == "macos-notebook") != (host == role.MacOS) {
		t.Fatalf("wrong host %s for %s", host, stage)
	}
	binary := filepath.Join(d, "linux", "notebook")
	run := func(name string, args ...string) {
		cmd := exec.CommandContext(t.Context(), name, args...)
		cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
		must(cmd.Run())
	}
	if stage != "linux-notebook-check" {
		swift := "/usr/bin/swiftc"
		if host == role.MacOS {
			binary = filepath.Join(t.TempDir(), "notebook")
		} else {
			chain, err := role.FindLinuxToolchain(t.Context())
			must(err)
			swift = filepath.Join(chain.Bin, "swiftc")
			must(os.MkdirAll(filepath.Dir(binary), 0755))
		}
		app := filepath.Join(root, resolveModules(t).graph.Module("FieldNotes").Path)
		run(swift, "-swift-version", "6", "-parse-as-library", app+"/NotebookServices.swift",
			app+"/NotebookProvider.swift", src+"/NotebookCheck.swift", "-o", binary)
		if stage == "linux-notebook" {
			return
		}
	}
	mux := http.NewServeMux()
	mux.HandleFunc("GET /survey.txt", asset(src+"/survey.txt"))
	mux.Handle("GET /redirect", http.RedirectHandler("/survey.txt", http.StatusFound))
	mux.HandleFunc("GET /oversized", func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write(make([]byte, 65537))
	})
	server := httptest.NewServer(mux)
	defer server.Close()
	survey, err := os.ReadFile(src + "/survey.txt")
	must(err)
	run(binary, t.TempDir(), server.URL, string(survey))
}
