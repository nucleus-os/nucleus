package webtrial

import (
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/websdk"
)

func prepareControls(t *testing.T, d, stage string, run runner) {
	ctx := t.Context()
	must := check(t)

	unpack := func(url, digest string) {
		a, e := acquire.Fetch(ctx, url, digest)
		must(e)
		defer a.Release()
		if strings.HasSuffix(url, "zip") {
			run(d, "unzip", "-qo", a.Path)
		} else {
			run(d, "tar", "-xf", a.Path)
		}
	}
	if stage == "sdk" {
		unpack("https://download.swift.org/swift-6.4.3-release/wasm-sdk/swift-6.4.3-RELEASE/swift-6.4.3-RELEASE_wasm.artifactbundle.tar.gz", "5f24408dc9737ce4cb23b7e3ed4306cabfa02cc02f22ab260b14579b955d4b12")
		return
	}
	unpack(websdk.Emscripten.URL, websdk.Emscripten.SHA256)
	unpack("https://storage.googleapis.com/chrome-for-testing-public/159.0.8154.59/linux64/chrome-headless-shell-linux64.zip", "175781202ddace36fc99c5f7ea3d610bb43a6e0bebe318ac61fd4480b0d3f693")

}
