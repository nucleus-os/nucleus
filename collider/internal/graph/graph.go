// Package graph validates Collider task dependencies before execution.
package graph

import (
	"fmt"
	"slices"
)

type Task struct {
	Name         string
	Dependencies []string
	Scratch      string
	Exclusive    bool
}

type Graph struct {
	tasks map[string]Task
	order []string
}

func New(tasks []Task) (*Graph, error) {
	graph := &Graph{tasks: make(map[string]Task, len(tasks))}
	for _, task := range tasks {
		if task.Name == "" {
			return nil, fmt.Errorf("task name is empty")
		}
		if _, exists := graph.tasks[task.Name]; exists {
			return nil, fmt.Errorf("duplicate task %q", task.Name)
		}
		task.Dependencies = slices.Clone(task.Dependencies)
		graph.tasks[task.Name] = task
	}

	visiting := make(map[string]bool)
	visited := make(map[string]bool)
	var visit func(string) error
	visit = func(name string) error {
		if visiting[name] {
			return fmt.Errorf("dependency cycle at task %q", name)
		}
		if visited[name] {
			return nil
		}
		task, exists := graph.tasks[name]
		if !exists {
			return fmt.Errorf("unknown task %q", name)
		}
		visiting[name] = true
		for _, dependency := range task.Dependencies {
			if err := visit(dependency); err != nil {
				return fmt.Errorf("task %q: %w", name, err)
			}
		}
		delete(visiting, name)
		visited[name] = true
		graph.order = append(graph.order, name)
		return nil
	}
	for _, task := range tasks {
		if err := visit(task.Name); err != nil {
			return nil, err
		}
	}
	return graph, nil
}
