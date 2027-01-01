package product

import (
	"context"
	"os"
	"path/filepath"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
)

// leftovers are the files under the directories, lock files included.
func leftovers(t *testing.T, directories ...string) []string {
	t.Helper()
	var files []string
	for _, directory := range directories {
		entries, err := os.ReadDir(directory)
		if err != nil && !os.IsNotExist(err) {
			t.Fatal(err)
		}
		for _, entry := range entries {
			files = append(files, filepath.Join(filepath.Base(directory), entry.Name()))
		}
	}
	return files
}

// A result the account loads keeps its payload through reclamation until
// its holder releases it, and then goes whole: index, payload and their
// lock files.
func TestALoadedLocalResultHoldsItsPayloadUntilReleased(t *testing.T) {
	ctx := context.Background()
	root, work := t.TempDir(), t.TempDir()
	payloads, results := filepath.Join(root, "products"), filepath.Join(root, "results")
	stores := []cache.Store{cache.At(payloads), cache.At(results)}
	output := filepath.Join(work, "tree")
	if err := os.WriteFile(output, []byte("tree bytes"), 0644); err != nil {
		t.Fatal(err)
	}
	if _, found, err := loadLocal(ctx, payloads, results, "key"); err != nil || found != Absent {
		t.Fatalf("an unsaved key loaded: %v, %v", found, err)
	}
	if left := leftovers(t, payloads, results); len(left) != 0 {
		t.Fatalf("looking for an unsaved key left %v", left)
	}
	saved, err := saveLocal(ctx, payloads, results, "key", map[string]string{"tree": output})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(output); err != nil {
		t.Fatalf("saving consumed the output: %v", err)
	}
	if left, _ := os.ReadDir(work); len(left) != 1 {
		t.Fatalf("saving left %d files beside the output", len(left)-1)
	}
	loaded, found, err := loadLocal(ctx, payloads, results, "key")
	if err != nil || found != Present || loaded.Outputs["tree"].Digest != saved["tree"].Digest {
		t.Fatalf("loaded %v, %v, %v; want %v", loaded.Outputs, found, err, saved)
	}
	// Another command reclaims everything idle between this one's decision
	// to reuse the result and its reading the payload.
	if _, err := cache.Prune(0, stores...); err != nil {
		t.Fatal(err)
	}
	staged := filepath.Join(work, "staged")
	if err := loaded.Materialize(ctx, "tree", staged); err != nil {
		t.Fatalf("stage the held payload after a prune: %v", err)
	}
	if data, _ := os.ReadFile(staged); string(data) != "tree bytes" {
		t.Fatalf("materialized %q", data)
	}
	if err := loaded.Materialize(ctx, "module", filepath.Join(work, "module")); err == nil {
		t.Fatal("an output the result does not name was staged")
	}
	loaded.Release()
	if total, err := cache.Prune(0, stores...); err != nil || total != 0 {
		t.Fatalf("after the release: %d bytes, %v", total, err)
	}
	if left := leftovers(t, payloads, results); len(left) != 0 {
		t.Fatalf("the reclaimed result left %v", left)
	}
	if _, found, err := loadLocal(ctx, payloads, results, "key"); err != nil || found != Absent {
		t.Fatalf("a reclaimed result loaded: %v, %v", found, err)
	}
}

// A result whose payload alone was reclaimed is told apart from one the
// account never held, holds nothing, and is whole again once saved.
func TestALocalResultMissingAPayloadIsEvictedUntilSavedAgain(t *testing.T) {
	ctx := context.Background()
	root, work := t.TempDir(), t.TempDir()
	payloads, results := filepath.Join(root, "products"), filepath.Join(root, "results")
	tree, module := filepath.Join(work, "tree"), filepath.Join(work, "module")
	for path, body := range map[string]string{tree: "tree bytes", module: "module bytes"} {
		if err := os.WriteFile(path, []byte(body), 0644); err != nil {
			t.Fatal(err)
		}
	}
	outputs := map[string]string{"tree": tree, "module": module}
	saved, err := saveLocal(ctx, payloads, results, "key", outputs)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(filepath.Join(payloads, saved["module"].Digest.Encoded())); err != nil {
		t.Fatal(err)
	}
	if _, found, err := loadLocal(ctx, payloads, results, "key"); err != nil || found != Evicted {
		t.Fatalf("a result whose payload was reclaimed is not evicted: %v, %v", found, err)
	}
	// The evicted result holds none of what remains.
	if total, err := cache.Prune(0, cache.At(payloads)); err != nil || total != 0 {
		t.Fatalf("the remaining payload is still held: %d bytes, %v", total, err)
	}
	if _, err := saveLocal(ctx, payloads, results, "key", outputs); err != nil {
		t.Fatal(err)
	}
	again, found, err := loadLocal(ctx, payloads, results, "key")
	if err != nil || found != Present {
		t.Fatalf("a result saved again: %v, %v", found, err)
	}
	defer again.Release()
	staged := filepath.Join(work, "staged")
	if err := again.Materialize(ctx, "module", staged); err != nil {
		t.Fatal(err)
	}
	if data, _ := os.ReadFile(staged); string(data) != "module bytes" {
		t.Fatalf("materialized %q", data)
	}
}

// An index that does not read as one is no result, and the next execution
// replaces it. So does a second execution of the key that wrote other
// bytes, as a measurement does.
func TestSavingALocalResultReplacesTheKeysIndex(t *testing.T) {
	ctx := context.Background()
	root, work := t.TempDir(), t.TempDir()
	payloads, results := filepath.Join(root, "products"), filepath.Join(root, "results")
	if err := os.MkdirAll(results, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(results, indexName("key")), []byte(`{"tree":{"digest":"sha256:short"`), 0600); err != nil {
		t.Fatal(err)
	}
	if _, found, err := loadLocal(ctx, payloads, results, "key"); err != nil || found != Absent {
		t.Fatalf("a truncated index loaded: %v, %v", found, err)
	}
	output := filepath.Join(work, "tree")
	for _, body := range []string{"first run", "second run"} {
		if err := os.WriteFile(output, []byte(body), 0644); err != nil {
			t.Fatal(err)
		}
		if _, err := saveLocal(ctx, payloads, results, "key", map[string]string{"tree": output}); err != nil {
			t.Fatal(err)
		}
		loaded, found, err := loadLocal(ctx, payloads, results, "key")
		if err != nil || found != Present {
			t.Fatalf("after %q: %v, %v", body, found, err)
		}
		staged := filepath.Join(work, "staged")
		if err := loaded.Materialize(ctx, "tree", staged); err != nil {
			t.Fatal(err)
		}
		loaded.Release()
		if data, _ := os.ReadFile(staged); string(data) != body {
			t.Fatalf("the key's result reads %q, want %q", data, body)
		}
	}
}
