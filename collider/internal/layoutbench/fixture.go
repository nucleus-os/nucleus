package layoutbench

import (
	"bufio"
	"fmt"
	"io"
	"slices"
)

type box struct{ parent, width, height int }
type edit struct {
	label                 string
	viewport, node, width int
}

type fixture struct {
	name  string
	wrap  bool
	nodes []box
	cycle []edit
}

func workloads() []fixture {
	// Four children per row for six levels. Leave a point of spare space
	// for the final leaf so an edit cannot change any sibling's position.
	tree := fixture{name: "tree", nodes: []box{{0, 8192, 16}}}
	for parent := 0; parent < 1365; parent++ {
		for range 4 {
			tree.nodes = append(tree.nodes, box{parent, tree.nodes[parent].width / 4, 16})
		}
	}
	last := len(tree.nodes) - 1
	tree.nodes[last].width = 1
	tree.cycle = []edit{{"clean", 8192, 0, 0}, {"leaf", 8192, last, 2}, {"leaf", 8192, last, 1}}

	// Changing the first item moves all later items across wrap boundaries.
	wrap := fixture{name: "wrap", wrap: true, nodes: []box{{0, 256, 320}}}
	for range 256 {
		wrap.nodes = append(wrap.nodes, box{0, 16, 16})
	}
	wrap.cycle = []edit{{"clean", 256, 0, 0}, {"leaf", 256, 1, 32}, {"leaf", 256, 1, 16}, {"resize", 240, 0, 0}, {"resize", 256, 0, 0}}
	return []fixture{tree, wrap}
}

func (f fixture) trace(repeat int) []edit {
	edits := []edit{{"first", f.nodes[0].width, 0, 0}}
	for range repeat {
		edits = append(edits, f.cycle...)
	}
	return edits
}

// All drivers read the same parent-first boxes followed by edits.
// A zero node leaves styles unchanged and supplies just the viewport.
func (f fixture) write(w io.Writer, edits []edit) error {
	out := bufio.NewWriter(w)
	wrap := 0
	if f.wrap {
		wrap = 1
	}
	fmt.Fprintln(out, len(f.nodes), wrap, len(edits))
	for _, n := range f.nodes {
		fmt.Fprintln(out, n.parent, n.width, n.height)
	}
	for _, e := range edits {
		fmt.Fprintln(out, e.viewport, e.node, e.width)
	}
	return out.Flush()
}

// These fixtures have fixed integer dimensions and equal line heights.
// Check every parent-local rectangle exactly, independently of all engines.
func (f fixture) verify(r io.Reader, edits []edit) error {
	in := bufio.NewReader(r)
	nodes := slices.Clone(f.nodes)
	for step, e := range edits {
		nodes[0].width = e.viewport
		if e.node != 0 {
			nodes[e.node].width = e.width
		}
		type cursor struct{ x, y int }
		positions := make([]cursor, len(nodes))
		for id, n := range nodes {
			pos := &positions[n.parent]
			if f.wrap && pos.x+n.width > nodes[n.parent].width {
				pos.x = 0
				pos.y += n.height
			}
			want := [4]float64{float64(pos.x), float64(pos.y), float64(n.width), float64(n.height)}
			var got [4]float64
			_, err := fmt.Fscan(in, &got[0], &got[1], &got[2], &got[3])
			if err != nil {
				return fmt.Errorf("step %d node %d: %w", step, id, err)
			}
			if got != want {
				return fmt.Errorf("step %d (%s) node %d: frame %v, want %v", step, e.label, id, got, want)
			}
			if id != 0 {
				pos.x += n.width
			}
		}
	}
	var extra string
	if _, err := fmt.Fscan(in, &extra); err != io.EOF {
		return fmt.Errorf("unexpected frame data after %d steps", len(edits))
	}
	return nil
}
