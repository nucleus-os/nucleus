package graph

import (
	"context"
	"errors"
	"reflect"
	"testing"
)

func TestRunCompletesIndependentWorkAfterFailures(t *testing.T) {
	graph, err := New([]Task{
		{Name: "compile"},
		{Name: "link", Dependencies: []string{"compile"}},
		{Name: "lint"},
		{Name: "docs"},
	})
	if err != nil {
		t.Fatal(err)
	}

	compileFailure := errors.New("compile failed")
	lintFailure := errors.New("lint failed")
	results := make(map[string]Result)
	err = graph.Run(context.Background(), 2, func(_ context.Context, task Task) error {
		switch task.Name {
		case "compile":
			return compileFailure
		case "lint":
			return lintFailure
		case "docs":
			return nil
		default:
			t.Errorf("ran blocked task %q", task.Name)
			return nil
		}
	}, func(result Result) {
		results[result.Name] = result
	})
	if !errors.Is(err, compileFailure) || !errors.Is(err, lintFailure) {
		t.Fatalf("expected both failures, got %v", err)
	}
	if !reflect.DeepEqual(results["link"].BlockedBy, []string{"compile"}) {
		t.Fatalf("link result: %+v", results["link"])
	}
	if result, ok := results["docs"]; !ok || result.Err != nil || result.Cancelled {
		t.Fatalf("docs result: %+v (present: %v)", result, ok)
	}
}

func TestNewRejectsDependencyCycle(t *testing.T) {
	_, err := New([]Task{
		{Name: "a", Dependencies: []string{"b"}},
		{Name: "b", Dependencies: []string{"a"}},
	})
	if err == nil {
		t.Fatal("accepted a dependency cycle")
	}
}
