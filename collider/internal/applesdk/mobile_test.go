package applesdk

import (
	"os"
	"path/filepath"
	"testing"
)

func TestMobileResources(t *testing.T) {
	root, app := t.TempDir(), t.TempDir()
	bundle := filepath.Join(app, "BitmeadowSDK_BitmeadowLink.bundle")
	write := func(dir, file, data string) {
		t.Helper()
		if err := os.MkdirAll(dir, 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, file), []byte(data), 0644); err != nil {
			t.Fatal(err)
		}
	}
	reject := func(reason string) {
		t.Helper()
		if _, err := VerifyMobileResources(root, app); err == nil {
			t.Fatal(reason)
		}
	}
	for _, file := range mobileResources {
		write(filepath.Join(root, "Sources", linkTarget), file, file)
	}
	reject("accepted an app without SDK resources")
	for _, file := range mobileResources {
		reject("accepted missing " + file)
		write(bundle, file, file)
	}
	if path, err := VerifyMobileResources(root, app); err != nil || path != filepath.Join(bundle, "PrivacyInfo.xcprivacy") {
		t.Fatalf("manifest %q: %v", path, err)
	}
	write(bundle, "PrivacyInfo.xcprivacy", "changed")
	reject("accepted an altered manifest")
	write(bundle, "PrivacyInfo.xcprivacy", "PrivacyInfo.xcprivacy")
	write(filepath.Join(app, "Other_BitmeadowLink.bundle"), "NOTICE", "NOTICE")
	reject("accepted ambiguous bundles")
}
