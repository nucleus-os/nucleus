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
	grid
	cell
	limits
	percentage
	span
	shaped
	// Reserved for the native view traces. Never pass them to a reference driver.
	wrapped
	resolvedGrid
	contentGrid
	basis
	limited
	spanGrid
	area
	paragraph
	fixedRow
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
	// Keep fresh launches separate from the long-lived tree. A short
	// replay includes construction, the first dirty pass and destruction.
	cold := fixture{name: "cold", nodes: large.nodes, initial: large.initial}
	return []fixture{feed(), small, large, wrap, bar(), words(), list(), tracks(), siblings(4), siblings(256),
		cold,
		bounded(), percentages(), spans(), shapedWords()}
}

// Freeze the first child at a limit and redistribute to two peers.
func bounded() fixture {
	return fixture{name: "limits", nodes: []box{{0, 316, 16, limits}, {0, 100, 16, item}, {0, 100, 16, item}, {0, 100, 16, item}},
		initial: []edit{{label: "mount", viewport: 316}},
		cycle:   []edit{{label: "shrink", viewport: 256}, {label: "grow", viewport: 376}, {label: "restore", viewport: 316}}}
}

func percentages() fixture {
	return fixture{name: "percentages", nodes: []box{{0, 320, 16, row}, {0, 50, 16, percentage}, {0, 50, 16, percentage},
		{1, 25, 16, percentage}, {1, 75, 16, percentage}},
		initial: []edit{{label: "mount", viewport: 320}},
		cycle:   []edit{{label: "resize", viewport: 448}, {label: "resize", viewport: 320}}}
}

// Each second cell spans the fractional columns and is itself a flex row.
func spans() fixture {
	f := tracks()
	f.name = "spans"
	f.nodes = f.nodes[:1]
	for i := range 32 {
		parent := len(f.nodes) + 1
		f.nodes = append(f.nodes, box{0, 64 + i%4*8, 16, measured}, box{0, 0, 16, span},
			box{parent, 16, 16, item}, box{parent, 32, 16, item})
	}
	return f
}

// A shaped leaf's width field is the index of its text. All drivers
// resolve it at measurement time using the same font and shaping library.
var labels = []string{"Office", "AVATAR", "Coffee", "fiancé", "Typography", "Efficient", "Toffee", "Display settings"}

// Nearest integral advances from the pinned font at 16 logical points.
var advances = []int{42, 58, 47, 43, 83, 58, 46, 113}

func shapedWords() fixture {
	f := words()
	f.name = "shaped"
	for i := 1; i < len(f.nodes); i++ {
		f.nodes[i].kind = shaped
		f.nodes[i].width = (i - 1) % (len(labels) - 1)
	}
	f.cycle[0].changes[0].width = len(labels) - 1
	f.cycle[2].changes[0].width = 0
	return f
}

// Vary fanout at constant depth. The first edit moves every subsequent
// sibling, while the same edit at the end changes one delivered frame.
func siblings(count int) fixture {
	const viewport = 8192
	f := fixture{name: fmt.Sprintf("siblings%d", count), nodes: []box{{0, viewport, 16, row}},
		initial: []edit{{label: "mount", viewport: viewport}}}
	for range count {
		f.nodes = append(f.nodes, box{0, 16, 16, item})
	}
	for _, target := range []struct {
		label string
		id    int
	}{{"first", 1}, {"last", count}} {
		for _, width := range []int{24, 16} {
			f.cycle = append(f.cycle, edit{label: target.label, viewport: viewport, changes: []change{{target.id, width, 16}}})
		}
	}
	return f
}

// A compact shell bar. The last status item keeps its identity while
// moving to the front, leaving the hierarchy and returning at the end.
func bar() fixture {
	f := fixture{name: "bar", nodes: []box{{0, 1280, 24, row}},
		initial: []edit{{label: "mount", viewport: 1280}}}
	for i := range 48 {
		f.nodes = append(f.nodes, box{0, 16 + i%8, 24, item})
	}
	f.cycle = []edit{
		{label: "reorder", viewport: 1280}, {label: "detach", viewport: 1280},
		{label: "insert", viewport: 1280}, {label: "clean", viewport: 1280},
	}
	return f
}

// Deterministic word advances isolate intrinsic invalidation and line
// breaks from font selection and shaping.
func words() fixture {
	f := fixture{name: "words", wrap: true, nodes: []box{{0, 320, 512, row}},
		initial: []edit{{label: "mount", viewport: 320}}}
	for i := range 96 {
		f.nodes = append(f.nodes, box{0, 24 + i%7*8, 16, measured})
	}
	f.cycle = []edit{
		{label: "text", viewport: 320, changes: []change{{1, 96, 16}}},
		{label: "resize", viewport: 224},
		{label: "text", viewport: 224, changes: []change{{1, 24, 16}}},
		{label: "resize", viewport: 320}, {label: "clean", viewport: 320},
	}
	return f
}

// A fixed working set for scrolling. Reuse the trailing row at the front
// with new metrics, then restore the original window.
func list() fixture {
	f := fixture{name: "window", nodes: []box{{0, 320, 1024, column}},
		initial: []edit{{label: "mount", viewport: 320}}}
	for i := range 24 {
		f.nodes = append(f.nodes, box{0, 320, 32 + i%4, measured})
	}
	f.cycle = []edit{
		{label: "recycle-front", viewport: 320, changes: []change{{24, 320, 48}}},
		{label: "recycle-back", viewport: 320, changes: []change{{24, 320, 35}}},
	}
	return f
}

// One max-content track, two equal fractional tracks and 8-point gutters.
func tracks() fixture {
	f := fixture{name: "tracks", nodes: []box{{0, 400, 512, grid}},
		initial: []edit{{label: "mount", viewport: 400}}}
	for i := range 32 {
		f.nodes = append(f.nodes, box{0, 64 + i%4*8, 16, measured}, box{0, 0, 16, cell}, box{0, 0, 16, cell})
	}
	f.cycle = []edit{
		{label: "intrinsic", viewport: 400, changes: []change{{1, 128, 16}}},
		{label: "resize", viewport: 480},
		{label: "intrinsic", viewport: 480, changes: []change{{1, 64, 16}}},
		{label: "resize", viewport: 400}, {label: "clean", viewport: 400},
	}
	return f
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
		case "reorder", "recycle-front":
			action = 3
		case "detach":
			action = 4
		case "insert":
			action = 5
		case "recycle-back":
			action = 6
		case "size-only", "size-repeat":
			action = 7
		case "root-check":
			action = 8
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
	front, detached := false, false
	for step, e := range edits {
		switch e.label {
		case "mount":
			nodes = slices.Clone(f.nodes)
			front, detached = false, false
		case "remove":
			nodes = nil
		case "reorder", "recycle-front":
			front = true
		case "detach":
			front, detached = false, true
		case "insert", "recycle-back":
			front, detached = false, false
		}
		attached := nodes
		if detached {
			attached = nodes[:len(nodes)-1]
		}
		var count int
		if _, err := fmt.Fscan(in, &count); err != nil || count != len(attached) {
			return fmt.Errorf("step %d (%s): expected %d frames, read %d (%v)", step, e.label, len(attached), count, err)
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
		first := 0
		if nodes[0].kind == grid {
			for _, n := range nodes[1:] {
				if n.parent == 0 && n.kind == measured {
					first = max(first, n.width)
				}
			}
		}
		gridRow := -1
		for id, n := range attached {
			parent := nodes[n.parent]
			pos := &positions[n.parent]
			if front && id == 1 {
				last := nodes[len(nodes)-1]
				if parent.kind == column {
					pos.y = last.height
				} else {
					pos.x = last.width
				}
			}
			if front && id == len(nodes)-1 {
				*pos = cursor{}
			}
			if id > 0 && parent.kind == grid {
				share := (parent.width - first - 16) / 2
				switch n.kind {
				case measured:
					gridRow++
					pos.x, n.width = 0, first
				case span:
					pos.x, n.width = first+8, share*2+8
				case cell:
					pos.x += 8
					n.width = share
				}
				pos.y = gridRow * n.height
			}
			if id > 0 && parent.kind == limits {
				available := parent.width - 16
				bounded := max(90, min(110, available/3))
				if id == 1 {
					n.width = bounded
				} else {
					pos.x += 8
					n.width = (available - bounded) / 2
				}
			}
			if n.kind == shaped {
				n.width = advances[n.width]
			}
			if n.kind == percentage {
				// Use the original percentage on every resize. Ancestors
				// have already resolved to points in this pass.
				n.width = parent.width * f.nodes[id].width / 100
				nodes[id].width = n.width
			}
			if n.kind == flexible {
				n.width = parent.width / 4
				nodes[id].width = n.width
			}
			if f.wrap && pos.x > 0 && pos.x+n.width > parent.width {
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
