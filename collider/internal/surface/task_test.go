package surface

import (
	"strings"
	"testing"
)

func TestMissingFacadeFailsEvenWithItsDependencies(t *testing.T) {
	data := []byte(`{"ABIRoot":{"children":[{"kind":"TypeDecl","moduleName":"Shapes"},{"kind":"TypeDecl","moduleName":"Swift"}]}}`)
	if err := verify(data, []string{"Shapes"}); err != nil {
		t.Fatal(err)
	}
	if err := verify(data, []string{"Shapes", "Drawing"}); err == nil || !strings.Contains(err.Error(), "Drawing") {
		t.Fatalf("want the missing facade named, got %v", err)
	}
}

func TestReexportOnlyFacadeIsPresent(t *testing.T) {
	data := []byte(`{"ABIRoot":{"children":[{"kind":"Import","name":"Shapes","moduleName":"Drawing"}]}}`)
	if err := verify(data, []string{"Drawing"}); err != nil {
		t.Fatal(err)
	}
}
