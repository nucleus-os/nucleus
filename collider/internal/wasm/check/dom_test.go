package check

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/environmenttest"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/headless"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/wasm"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/wasm/bindings"
)

// Keep the upstream comparison out of the application and its product keys.
func TestDOMBindings(t *testing.T) {
	if os.Getenv("BITMEADOW_DOM_CHECK") != "1" {
		t.Skip("opt-in WebAPIKit comparison")
	}
	ctx := t.Context()
	must := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	root, err := filepath.Abs("../../../..")
	must(err)
	dir, err := os.MkdirTemp(root+"/.bitmeadow", "dom-")
	must(err)
	defer os.RemoveAll(dir)
	cmd := exec.CommandContext(ctx, "collider", "build", wasm.Bindings, "--output", wasm.Bindings+":tree="+dir+"/kit.tar", "--output", wasm.Bindings+":runtime="+dir+"/runtime.mjs")
	cmd.Dir = root
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	must(cmd.Run())
	tree := dir + "/kit"
	must(archive.Extract(dir+"/kit.tar", tree))
	env := &task.Env{Workspace: root, Environment: environmenttest.Trees(t, slices.Concat(linuxroot.Cross.Trees(), linuxroot.BrowserRun.Trees())...)}
	env.Execute = func(ctx context.Context, actions []task.Action) error {
		for _, a := range actions {
			if err := capture(a.Command, &bytes.Buffer{})(ctx, io.Discard); err != nil {
				return err
			}
		}
		return nil
	}
	sdk, err := wasm.OpenSDK(ctx, env, dir, "WebAPIKit")
	must(err)
	defer sdk.Release()
	run := func(command process.Command) {
		t.Helper()
		var log bytes.Buffer
		if err := capture(command, &log)(ctx, io.Discard); err != nil {
			t.Fatalf("%v: %.4000s", err, log.String())
		}
	}
	unpack := func(path string, paths ...string) { run(sdk.Unpack(path, paths...)) }
	const revision = "2832a10fdfd8b4990591d2b72d35cfacf7c647f3"
	api, err := acquire.Fetch(ctx, "https://codeload.github.com/swiftwasm/WebAPIKit/tar.gz/"+revision, "8e30e5a18a1e5fd3ba2721dd1b401aa12e5310f80370859df11d89333f27bef3")
	must(err)
	defer api.Release()
	kit, err := acquire.Fetch(ctx, "https://codeload.github.com/swiftwasm/JavaScriptKit/tar.gz/"+bindings.KitRevision, bindings.KitDigest)
	must(err)
	defer kit.Release()
	sdk.Tools.Read(api.Path, kit.Path)
	unpack(api.Path, "--strip-components=1", "WebAPIKit-"+revision+"/Sources")
	const prefix = "JavaScriptKit-" + bindings.KitRevision + "/Sources/"
	unpack(kit.Path, "--strip-components=1", prefix+"JavaScriptBigIntSupport", prefix+"_CJavaScriptBigIntSupport")
	includes := []string{"-I", tree, "-I", tree + "/_CJavaScriptKit", "-I", tree + "/_CJavaScriptEventLoop", "-I", dir, "-I", dir + "/Sources/_CJavaScriptBigIntSupport/include"}
	var objects []string
	for _, name := range []string{"JavaScriptKit", "JavaScriptEventLoop", "_CJavaScriptKit", "_CJavaScriptEventLoop"} {
		objects = append(objects, tree+"/"+name+".o")
	}
	fixture := root + "/platforms/web/qualification/fixtures/dom"
	read := func(path string) []byte { data, err := os.ReadFile(path); must(err); return data }
	probe := func(label string, flags ...string) {
		dest := dir + "/" + label + ".wasm"
		args := []string{"-parse-as-library", fixture + "/Probe.swift", "-o", dest, "-Xlinker", "--gc-sections", "-Xclang-linker", "-mexec-model=reactor", "-Xclang-linker", "-resource-dir=" + sdk.Root + "/swift.xctoolchain/usr/lib/clang"}
		start := time.Now()
		run(sdk.Swift(slices.Concat(includes, args, flags, objects)...))
		data := read(dest)
		t.Log(label, len(data), "bytes", time.Since(start))
		browser, err := prepareBrowser(ctx, env, t.TempDir(), data, read(dir+"/runtime.mjs"), "platforms/web/qualification/fixtures/dom/probe.js")
		must(err)
		var log bytes.Buffer
		must(capture(browser, &log)(ctx, io.Discard))
		result, err := headless.Result(log.Bytes())
		if err != nil {
			t.Fatalf("%s: %s", err, log.Bytes()[max(0, log.Len()-700):])
		}
		var record struct {
			Hits, PerBatch int
			Extras         []string
		}
		must(json.Unmarshal(result, &record))
		t.Log(label, record.Hits, "calls", record.PerBatch, "imports", record.Extras)
		if record.PerBatch == 0 || record.Hits != 1 && (label == "dynamic" || record.Hits != 2) {
			t.Fatal("invalid DOM result")
		}
	}
	probe("dynamic")
	for _, name := range []string{"JavaScriptBigIntSupport", "ECMAScript", "WebAPIBase", "DOM"} {
		files, err := filepath.Glob(dir + "/Sources/" + name + "/*.swift")
		must(err)
		args := []string{"-parse-as-library", "-module-name", name, "-whole-module-optimization", "-avoid-emit-module-source-info", "-emit-module", "-emit-module-path", dir + "/" + name + ".swiftmodule", "-emit-object", "-o", dir + "/" + name + ".o"}
		compiler := sdk.Swift(slices.Concat(includes, args, files)...)
		if name != "JavaScriptBigIntSupport" {
			compiler.Args[slices.Index(compiler.Args, "-swift-version")+1] = "5"
		}
		start := time.Now()
		run(compiler)
		t.Log(name, time.Since(start))
		objects = append(objects, dir+"/"+name+".o")
	}
	probe("typed", "-D", "TYPED_DOM")
}

// Run installed Chrome with a temporary profile in a sandbox of the host's
// own system, which is what an installed Chrome loads. Only the private
// loopback interface can reach the two navigation pages.
func TestHistory(t *testing.T) {
	if os.Getenv("BITMEADOW_HISTORY_CHECK") != "1" {
		t.Skip("opt-in installed Chrome navigation")
	}
	root, err := filepath.Abs("../../../..")
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	ctx := t.Context()
	cmd := exec.CommandContext(ctx, "collider", "build", "wasm.app", "--output", "wasm.app:wasm="+dir+"/app.wasm", "--output", "wasm.app:runtime="+dir+"/runtime.mjs")
	cmd.Dir = root
	if data, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("%v: %s", err, data)
	}
	read := func(name string) []byte {
		data, err := os.ReadFile(dir + "/" + name)
		if err != nil {
			t.Fatal(err)
		}
		return data
	}
	// The comparison's own browser stays unused: its preparation writes
	// the page the installed one loads.
	env := &task.Env{Workspace: root, Environment: environmenttest.Trees(t, linuxroot.BrowserRun.Trees()...)}
	if _, err := prepareBrowser(ctx, env, dir, read("app.wasm"), read("runtime.mjs"), appLoader); err != nil {
		t.Fatal(err)
	}
	node, err := exec.LookPath("node")
	if err != nil {
		t.Fatal(err)
	}
	browser := process.Command{
		Path: "/usr/bin/bwrap",
		Args: []string{"--unshare-all", "--die-with-parent", "--new-session",
			"--ro-bind", "/usr", "/usr", "--symlink", "usr/lib", "/lib", "--symlink", "usr/lib64", "/lib64",
			"--ro-bind", "/etc/fonts", "/etc/fonts", "--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp",
			"--ro-bind", dir + "/consumer.html", "/consumer.html", "--chdir", "/tmp",
			"--ro-bind", "/opt/google/chrome", "/chrome", "--ro-bind", node, "/node",
			"--ro-bind", root + "/platforms/web/qualification/browser/history.mjs", "/history.mjs", "--", "/node", "/history.mjs"},
		Env: []string{"HOME=/tmp", "PATH=/usr/bin:/bin", "LANG=C.UTF-8"}, Dir: dir,
	}
	var log bytes.Buffer
	if err := capture(browser, &log)(ctx, io.Discard); err != nil {
		t.Fatalf("%v: %s", err, log.Bytes()[max(0, log.Len()-1300):])
	}
	result := log.Bytes()
	if !bytes.Contains(result, []byte("restored focused true")) || !bytes.Contains(result, []byte("resumed newé")) {
		t.Fatalf("missing restored scene: %s", result)
	}
	t.Log("Chrome restored the original scene and completed paste")
}
