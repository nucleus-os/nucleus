package handed

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"os"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// The stand-in keeps the task's name, reads nothing the task was made from,
// and yields only the bytes its digest names.
func TestAProductStandsInForItsTask(t *testing.T) {
	made := task.Task{Name: "package", Needs: []string{"slice"}, Outputs: []string{"release"}}
	sum := sha256.Sum256([]byte("finished"))
	digest := "sha256:" + hex.EncodeToString(sum[:])
	run := func(contents string, failure error) (map[string]string, error) {
		stand := Product(made, "release", digest, func(_ context.Context, path string) error {
			if failure != nil {
				return failure
			}
			return os.WriteFile(path, []byte(contents), 0644)
		})
		if stand.Name != "package" || len(stand.Needs) != 0 {
			t.Fatalf("the stand-in is %q and needs %v", stand.Name, stand.Needs)
		}
		return stand.Run(t.Context(), nil, t.TempDir())
	}
	outputs, err := run("finished", nil)
	if err != nil {
		t.Fatal(err)
	}
	if data, err := os.ReadFile(outputs["release"]); err != nil || string(data) != "finished" {
		t.Errorf("the output holds %q: %v", data, err)
	}
	if _, err := run("altered", nil); err == nil || !strings.Contains(err.Error(), digest) {
		t.Errorf("other bytes stand in: %v", err)
	}
	missing := errors.New("missing")
	if _, err := run("", missing); !errors.Is(err, missing) {
		t.Errorf("a missing product stands in: %v", err)
	}
}
