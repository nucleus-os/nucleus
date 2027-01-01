package bitmeadowrun

import (
	"crypto/sha256"
	"encoding/base64"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowbuild"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkfixture"
)

// Only the descriptor is committed to the disposable SwiftPM checkout.
// The real CLI builder must assemble the client from the sealed archive.
func TestThreadedDelivery(t *testing.T) {
	artifact := os.Getenv("BITMEADOW_WEB_ARCHIVE")
	if artifact == "" {
		t.Skip("set BITMEADOW_WEB_ARCHIVE to the staged browser download beside BitmeadowWeb.json")
	}
	project := t.TempDir()
	checkout := filepath.Join(project, ".build/checkouts/bitmeadow-sdk")
	write := func(name, value string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(name), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(name, []byte(value), 0644); err != nil {
			t.Fatal(err)
		}
	}
	spec, err := os.ReadFile(filepath.Join(filepath.Dir(artifact), "BitmeadowWeb.json"))
	if err != nil {
		t.Fatal(err)
	}
	write(filepath.Join(checkout, "BitmeadowWeb.json"), string(spec))
	git := func(args ...string) string {
		t.Helper()
		cmd := exec.CommandContext(t.Context(), "git", args...)
		cmd.Dir = checkout
		out, err := cmd.CombinedOutput()
		if err != nil {
			t.Fatalf("%v: %s", err, out)
		}
		return strings.TrimSpace(string(out))
	}
	git("init", "-q")
	git("add", "BitmeadowWeb.json")
	git("-c", "user.name=client", "-c", "user.email=client@example.org", "commit", "--no-gpg-sign", "-qm", "SDK")
	revision := git("rev-parse", "HEAD")
	if err := os.CopyFS(project, os.DirFS("../../../integration-tests/browser/Startup")); err != nil {
		t.Fatal(err)
	}
	if err := sdkfixture.Lock(project, sdkfixture.Version, revision); err != nil {
		t.Fatal(err)
	}
	result, err := bitmeadowbuild.BuildWeb(t.Context(), project, "site", artifact)
	if err != nil {
		t.Fatal(err)
	}
	if result.Revision != revision || result.SDK != sdkfixture.Version {
		t.Fatal("wrong SDK selection")
	}
	t.Setenv("BITMEADOW_WEB_CHECK_SITE", result.Site)
	t.Run("capture", TestHeadlessSite)
	for _, tc := range []struct{ name, remove, want string }{
		{"isolated", "", ""},
		{"background", "", ""},
		{"coop", "Cross-Origin-Opener-Policy", "isolation"},
		{"coep", "Cross-Origin-Embedder-Policy", "isolation"},
		{"integrity", "", "integrity"},
		{"worker", "", "blocked"},
		{"gpu", "", "WebGPU"},
		{"canvas", "", "canvas"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			root, err := os.OpenRoot(result.Site)
			if err != nil {
				t.Fatal(err)
			}
			defer root.Close()
			reports := make(chan browserReport, 1)
			var handler http.Handler
			server := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				handler.ServeHTTP(stripHeader{w, tc.remove}, r)
			}))
			script := fmt.Sprintf("const fault = %q, expected = %q;\n", tc.name, tc.want) + deliveryScript
			handler, err = siteHandler(root, server.Listener.Addr().String(), script, reports, false, nil)
			if err != nil {
				t.Fatal(err)
			}
			server.StartTLS()
			defer server.Close()
			// Trust only the local test server's key in the temporary profile.
			key := sha256.Sum256(server.Certificate().RawSubjectPublicKeyInfo)
			err = launchBrowser(t.Context(), server.URL+"/workspace/nested/", nil, reports, nil,
				func([]byte) error { return nil }, "--ignore-certificate-errors-spki-list="+base64.StdEncoding.EncodeToString(key[:]))
			if err != nil {
				t.Fatal(err)
			}
		})
	}
}

type stripHeader struct {
	http.ResponseWriter
	name string
}

func (w stripHeader) Write(b []byte) (int, error) {
	w.Header().Del(w.name)
	return w.ResponseWriter.Write(b)
}

const deliveryScript = `
const url = document.currentScript.dataset.report
const status = document.querySelector("aside"), root = document.querySelector("main")
const retry = document.querySelector("#retry"), initial = document.querySelector("canvas")
let retried = false, live = 0, transferred = 0, shared = false
const request = window.fetch
window.fetch = (url, options) => {
    if (!retried && fault === "integrity" && String(url).endsWith("/app.wasm") && options?.integrity)
        return request(url, { ...options, integrity: "sha256-" + btoa(String.fromCharCode(...new Uint8Array(32))) })
    return request(url, options)
}
const send = error => fetch(url, { method: "POST", headers: {
    "Content-Type": error ? "text/plain" : "application/octet-stream" }, body: error ?? "" })
// Simulate switching tabs while the worker starts. Observe the deadline
// without waiting for real time or throttling the test browser.
if (fault === "background") {
    const schedule = window.setTimeout, cancel = window.clearTimeout
    let deadline
    window.setTimeout = (fn, delay, ...args) => {
        const id = schedule(fn, delay, ...args)
        if (delay === 30000) deadline = id
        return id
    }
    window.clearTimeout = id => {
        if (id === deadline) deadline = undefined
        cancel(id)
    }
    window.switchTabs = () => {
        if (!deadline) return send("Missing startup deadline")
        Object.defineProperty(document, "hidden", { configurable: true, value: true })
        document.dispatchEvent(new Event("visibilitychange"))
        if (deadline) return send("Startup deadline active in a hidden tab")
        delete document.hidden
        document.dispatchEvent(new Event("visibilitychange"))
        if (!deadline) return send("Startup deadline missing after return")
        window.setTimeout = schedule
        window.clearTimeout = cancel
    }
}
const transfer = HTMLCanvasElement.prototype.transferControlToOffscreen
HTMLCanvasElement.prototype.transferControlToOffscreen = function () {
    transferred++
    return transfer.call(this)
}
const instantiate = WebAssembly.instantiate
WebAssembly.instantiate = async (...args) => {
    const instance = await instantiate(...args)
    shared = instance.exports.memory.buffer instanceof SharedArrayBuffer
    return instance
}
const Original = Worker
window.Worker = class extends Original {
    constructor(...args) {
        if (!retried && fault === "worker") throw Error("Worker construction blocked")
        super(...args)
        live++
        if (fault === "background") window.switchTabs()
    }
    terminate() { live--; super.terminate() }
}
const create = URL.createObjectURL
URL.createObjectURL = function (blob) {
    if (!retried && blob.type.includes("javascript")) {
        const prefix = fault === "gpu" ? "Object.defineProperty(navigator,'gpu',{value:null});" :
            fault === "canvas" ? "OffscreenCanvas.prototype.getContext=()=>null;" : ""
        blob = new Blob([prefix, blob], { type: blob.type })
    }
    return create.call(URL, blob)
}
new MutationObserver(() => {
    if (status.hidden && !root.hidden) {
        if (!shared || !crossOriginIsolated || live !== 1 || globalThis.starts !== 1 ||
            (expected && !retried) || (retried && document.querySelector("canvas") === initial))
            return send("Invalid success: " + JSON.stringify({shared, live, starts:globalThis.starts, retried}))
        return send()
    }
    if (!status.textContent.startsWith("Could not")) return
    if (!expected || retried || !status.textContent.includes(expected) || retry.hidden ||
        !root.hidden || globalThis.starts || live || transferred !== Number(fault === "canvas"))
        return send("Invalid rejection: " + status.textContent + " live=" + live + " transfers=" + transferred)
    if (fault === "coop" || fault === "coep") return send()
    retried = true
    retry.click()
}).observe(status, { attributes:true, childList:true, subtree:true })
`
