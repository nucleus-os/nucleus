package layoutbench

import (
	"bufio"
	"fmt"
	"io"
	"slices"
)

// The drivers consume the same parent-first nodes and batched changes.
// A flexible row shares its parent's width equally with three peers.
const (
	item = iota
	row
	column
	measured
	flexible
)

type box struct{ parent, width, height, kind int }
type change struct{ index, width, height int }
type edit struct {
	label    string
	viewport int
	changes  []change
	warmup   bool
}

type fixture struct {
	name  string
	wrap  bool
	nodes []box
	cycle []edit
	// Nonempty initial steps mount a retained tree once per process.
	// Other fixtures include mount and removal in each cycle.
	initial []edit
}

func workloads() []fixture {
	// One point of spare space isolates the final leaf from its siblings.
	large := fixture{name: "tree", nodes: tree(8192, 6, false)}
	last := len(large.nodes) - 1
	large.initial = []edit{
		{label: "mount", viewport: 8192},
		{label: "first-leaf", viewport: 8192, changes: []change{{last, 2, 16}}},
	}
	large.cycle = []edit{
		{label: "clean", viewport: 8192},
		{label: "leaf", viewport: 8192, changes: []change{{last, 1, 16}}},
		{label: "leaf", viewport: 8192, changes: []change{{last, 2, 16}}},
	}

	small := fixture{name: "tree341", nodes: tree(1024, 4, true)}
	small.cycle = []edit{
		{label: "mount", viewport: 1024},
		{label: "leaf", viewport: 1024, changes: []change{{len(small.nodes) - 1, 2, 16}}},
		{label: "resize", viewport: 768},
		{label: "remove"},
	}

	// Changing the first item moves all later items across wrap boundaries.
	wrap := fixture{name: "wrap", wrap: true, nodes: []box{{0, 256, 320, row}},
		initial: []edit{{label: "mount", viewport: 256}}}
	for range 256 {
		wrap.nodes = append(wrap.nodes, box{0, 16, 16, item})
	}
	wrap.cycle = []edit{
		{label: "clean", viewport: 256},
		{label: "leaf", viewport: 256, changes: []change{{1, 32, 16}}},
		{label: "leaf", viewport: 256, changes: []change{{1, 16, 16}}},
		{label: "resize", viewport: 240}, {label: "resize", viewport: 256},
	}
	return []fixture{feed(), small, large, wrap}
}

func tree(width, depth int, grow bool) []box {
	nodes := []box{{0, width, 16, row}}
	start := 0
	for level := range depth {
		end := len(nodes)
		width /= 4
		kind := row
		if level == depth-1 {
			kind = item
			if grow {
				// Four fixed leaves still fit after the viewport shrinks.
				width = 2
			}
		} else if grow {
			kind = flexible
		}
		for parent := start; parent < end; parent++ {
			for range 4 {
				nodes = append(nodes, box{parent, width, 16, kind})
			}
		}
		start = end
	}
	nodes[len(nodes)-1].width = 1
	return nodes
}

// Each row contains an avatar, a stack of two measured labels and a
// trailing accessory. Changing the subtitle moves subsequent rows.
func feed() fixture {
	f := fixture{name: "feed32", nodes: []box{{0, 320, 2048, column}}}
	one := edit{label: "row", viewport: 320}
	all := edit{label: "all", viewport: 320}
	for i := range 32 {
		r := len(f.nodes)
		f.nodes = append(f.nodes,
			box{0, 320, 48, row}, box{r, 48, 48, item}, box{r, 224, 48, column},
			box{r + 2, 224, 24, measured}, box{r + 2, 120 + i, 24, measured}, box{r, 48, 48, item})
		if i == 16 {
			one.changes = []change{{r, 320, 64}, {r + 2, 224, 64}, {r + 4, 192, 40}}
		}
		// The previously edited row also changes in the batch.
		all.changes = append(all.changes, change{r, 320, 56}, change{r + 2, 224, 56}, change{r + 4, 160 + i, 32})
	}
	f.cycle = []edit{{label: "mount", viewport: 320}, one, all, {label: "remove"}}
	return f
}

func (f fixture) trace(skip, repeat int) []edit {
	edits := slices.Clone(f.initial)
	for i := range skip + repeat {
		for _, e := range f.cycle {
			e.warmup = i < skip
			edits = append(edits, e)
		}
	}
	if len(f.initial) > 0 {
		edits = append(edits, edit{label: "remove"})
	}
	return edits
}

func (f fixture) write(w io.Writer, edits []edit) error {
	out := bufio.NewWriter(w)
	wrap := 0
	if f.wrap {
		wrap = 1
	}
	fmt.Fprintln(out, len(f.nodes), wrap, len(edits))
	for _, n := range f.nodes {
		fmt.Fprintln(out, n.parent, n.width, n.height, n.kind)
	}
	for _, e := range edits {
		action := 0
		switch e.label {
		case "mount":
			action = 1
		case "remove":
			action = 2
		}
		fmt.Fprintln(out, action, e.viewport, len(e.changes))
		for _, c := range e.changes {
			fmt.Fprintln(out, c.index, c.width, c.height)
		}
	}
	return out.Flush()
}

// Check the delivered frames, including those retained without a callback.
// All dimensions and equal shares are integral on these fixtures.
func (f fixture) verify(r io.Reader, edits []edit) error {
	in := bufio.NewReader(r)
	var nodes []box
	for step, e := range edits {
		switch e.label {
		case "mount":
			nodes = slices.Clone(f.nodes)
		case "remove":
			nodes = nil
		}
		var count int
		if _, err := fmt.Fscan(in, &count); err != nil || count != len(nodes) {
			return fmt.Errorf("step %d (%s): expected %d frames, read %d (%v)", step, e.label, len(nodes), count, err)
		}
		if count == 0 {
			continue
		}
		nodes[0].width = e.viewport
		for _, c := range e.changes {
			nodes[c.index].width, nodes[c.index].height = c.width, c.height
		}
		type cursor struct{ x, y int }
		positions := make([]cursor, len(nodes))
		for id, n := range nodes {
			parent := nodes[n.parent]
			pos := &positions[n.parent]
			if n.kind == flexible {
				n.width = parent.width / 4
				nodes[id].width = n.width
			}
			if f.wrap && pos.x+n.width > parent.width {
				pos.x = 0
				pos.y += n.height
			}
			want := [4]float64{float64(pos.x), float64(pos.y), float64(n.width), float64(n.height)}
			var got [4]float64
			_, err := fmt.Fscan(in, &got[0], &got[1], &got[2], &got[3])
			if err != nil {
				return fmt.Errorf("step %d (%s) node %d: %w", step, e.label, id, err)
			}
			if got != want {
				return fmt.Errorf("step %d (%s) node %d: frame %v, want %v", step, e.label, id, got, want)
			}
			if id != 0 {
				if parent.kind == column {
					pos.y += n.height
				} else {
					pos.x += n.width
				}
			}
		}
	}
	var extra string
	if _, err := fmt.Fscan(in, &extra); err != io.EOF {
		return fmt.Errorf("unexpected frame data after %d steps", len(edits))
	}
	return nil
}
