package framework

import (
	"slices"
	"testing"
)

func TestSuiteOptimization(t *testing.T) {
	ordinary := Module{Name: "Ordinary", Kind: TestSuite}
	measured := Module{Name: "Measured", Kind: TestSuite, RetainOptimization: true}
	graph, err := NewGraph(Declarations{Modules: []Module{ordinary, measured}})
	if err != nil {
		t.Fatal(err)
	}
	for _, test := range []struct {
		module Module
		config Configuration
		want   string
	}{
		{ordinary, Release, "-Onone"},
		{measured, Release, "-O"},
		{measured, Debug, "-Onone"},
	} {
		build := Build{Graph: graph, Configuration: test.config}
		flags := build.compilation(test.module).Swift
		if !slices.Contains(flags, test.want) || slices.Contains(flags, "-DDEBUG") != (test.config.Name == Debug.Name) {
			t.Errorf("%s %s got %v, want %s with configuration defines", test.module.Name, test.config.Name, flags, test.want)
		}
	}
}
