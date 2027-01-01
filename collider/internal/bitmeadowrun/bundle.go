package bitmeadowrun

import (
	"context"
	"crypto/sha256"
	"encoding/xml"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowbuild"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/swiftpmstage"
)

// prepareDesktop keeps Windows and Linux beside their SwiftPM resources.
// A private staging directory allows concurrent macOS launches and keeps
// signing away from SwiftPM's executable.
func prepareDesktop(ctx context.Context, app bitmeadowbuild.Desktop) (string, func(), error) {
	if app.Platform != "macos" {
		return app.Executable, func() {}, nil
	}
	bin := filepath.Dir(app.Executable)
	stage, err := os.MkdirTemp(bin, ".bitmeadow-")
	if err != nil {
		return "", nil, err
	}
	cleanup := func() { os.RemoveAll(stage) }
	bundle := filepath.Join(stage, app.Product+".app")
	exe, err := stageBundle(app, bundle)
	if err != nil {
		cleanup()
		return "", nil, err
	}
	sign := exec.CommandContext(ctx, "/usr/bin/codesign", "--force", "--sign", "-", bundle)
	if message, err := sign.CombinedOutput(); err != nil {
		cleanup()
		return "", nil, fmt.Errorf("sign %s: %w: %s", app.Product, err, message)
	}
	return exe, cleanup, nil
}

func stageBundle(app bitmeadowbuild.Desktop, bundle string) (string, error) {
	contents := filepath.Join(bundle, "Contents")
	exe := filepath.Join(contents, "MacOS", app.Product)
	if err := swiftpmstage.CopyFile(app.Executable, exe, 0755); err != nil {
		return "", err
	}
	var name strings.Builder
	if err := xml.EscapeText(&name, []byte(app.Product)); err != nil {
		return "", err
	}
	digest := sha256.Sum256([]byte(app.Product))
	info := fmt.Sprintf(`<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>%[1]s</string>
<key>CFBundleName</key><string>%[1]s</string>
<key>CFBundleIdentifier</key><string>cloud.bitmeadow.local.app-%[2]x</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>27.0</string>
</dict></plist>
`, name.String(), digest[:12])
	if err := os.WriteFile(filepath.Join(contents, "Info.plist"), []byte(info), 0644); err != nil {
		return "", err
	}
	bin := filepath.Dir(app.Executable)
	entries, err := os.ReadDir(bin)
	if err != nil {
		return "", err
	}
	for _, entry := range entries {
		if entry.IsDir() && strings.HasSuffix(entry.Name(), ".bundle") {
			dest := filepath.Join(contents, "Resources", entry.Name())
			if err := swiftpmstage.CopyTree(filepath.Join(bin, entry.Name()), dest); err != nil {
				return "", err
			}
		}
	}
	return exe, nil
}
