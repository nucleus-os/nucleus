use std::env;
use std::fs::{self, File};
use std::io::{BufWriter, Write};
use std::time::{Duration, Instant};
use taffy::prelude::*;

const COLUMN: usize = 2;
const MEASURED: usize = 3;
const FLEXIBLE: usize = 4;
const GRID: usize = 5;
const CELL: usize = 6;
const LIMITS: usize = 7;
const PERCENTAGE: usize = 8;
const SPAN: usize = 9;
const SHAPED: usize = 10;

type Checkpoint = extern "C" fn(i64);
type Shape = extern "C" fn(i64) -> i64;

fn symbol(name: &std::ffi::CStr) -> *mut std::ffi::c_void {
    use std::ffi::{c_char, c_void};
    unsafe extern "C" {
        fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
    }
    #[cfg(target_os = "macos")]
    let default = -2isize as *mut c_void;
    #[cfg(target_os = "linux")]
    let default = std::ptr::null_mut();
    // Both libraries stay loaded throughout the process. The name is
    // NUL-terminated and RTLD_DEFAULT is specific to each platform.
    unsafe {
        let address = dlsym(default, name.as_ptr());
        assert!(!address.is_null());
        address
    }
}

struct Spec {
    parent: usize,
    size: Size<f32>,
    kind: usize,
}

struct Edit {
    action: usize,
    viewport: f32,
    changes: Vec<(usize, Size<f32>)>,
}

struct Tree {
    tree: TaffyTree<Size<f32>>,
    nodes: Vec<NodeId>,
    frames: Vec<[f32; 4]>,
}

impl Tree {
    fn mount(specs: &[Spec], wrap: bool, unrounded: bool) -> Self {
        let mut tree = TaffyTree::with_capacity(specs.len());
        if unrounded {
            tree.disable_rounding();
        }
        let mut nodes = Vec::with_capacity(specs.len());
        for (index, spec) in specs.iter().enumerate() {
            let mut style = Style {
                flex_direction: if spec.kind == COLUMN {
                    FlexDirection::Column
                } else {
                    FlexDirection::Row
                },
                flex_shrink: 0.0,
                flex_wrap: if wrap {
                    FlexWrap::Wrap
                } else {
                    FlexWrap::NoWrap
                },
                align_content: AlignContent::FLEX_START,
                align_items: AlignItems::FLEX_START,
                ..Default::default()
            };
            if spec.kind == GRID {
                style.display = Display::Grid;
                style.grid_template_columns = vec![max_content(), fr(1.0), fr(1.0)];
                style.gap.width = length(8.0);
                style.justify_items = AlignItems::STRETCH;
            }
            if spec.kind == LIMITS {
                style.gap.width = length(8.0);
            }
            if index > 0 && specs[spec.parent].kind == LIMITS {
                style.flex_grow = 1.0;
                style.flex_shrink = 1.0;
                style.min_size.width = length(0.0);
                if index == 1 {
                    style.min_size.width = length(90.0);
                    style.max_size.width = length(110.0);
                }
            }
            if spec.kind == SPAN {
                style.grid_column.end = span(2);
            }
            let node = if matches!(spec.kind, MEASURED | SHAPED) {
                tree.new_leaf_with_context(style, spec.size).unwrap()
            } else {
                style.size.height = length(spec.size.height);
                style.size.width = if index == 0 {
                    percent(1.0)
                } else if spec.kind == PERCENTAGE {
                    percent(spec.size.width / 100.0)
                } else if matches!(spec.kind, CELL | SPAN) {
                    auto()
                } else if spec.kind == FLEXIBLE {
                    style.flex_grow = 1.0;
                    length(0.0)
                } else {
                    length(spec.size.width)
                };
                tree.new_leaf(style).unwrap()
            };
            if index != 0 {
                tree.add_child(nodes[spec.parent], node).unwrap();
            }
            nodes.push(node);
        }
        Self {
            tree,
            nodes,
            frames: vec![[0.0; 4]; specs.len()],
        }
    }

    fn mutate(&mut self, specs: &[Spec], edit: &Edit) {
        let root = self.nodes[0];
        let last = *self.nodes.last().unwrap();
        if matches!(edit.action, 3 | 4 | 6) {
            self.tree.remove_child(root, last).unwrap();
        }
        match edit.action {
            3 => self.tree.insert_child_at_index(root, 0, last).unwrap(),
            5 | 6 => self.tree.add_child(root, last).unwrap(),
            _ => (),
        }
        for &(index, size) in &edit.changes {
            let node = self.nodes[index];
            if matches!(specs[index].kind, MEASURED | SHAPED) {
                self.tree.set_node_context(node, Some(size)).unwrap();
            } else {
                let mut style = self.tree.style(node).unwrap().clone();
                style.size.width = length(size.width);
                style.size.height = length(size.height);
                self.tree.set_style(node, style).unwrap();
            }
        }
    }

    fn solve<const DIAGNOSTIC: bool>(
        &mut self,
        specs: &[Spec],
        edit: &Edit,
        measurements: &mut i64,
        shape: Option<Shape>,
    ) {
        let space = Size {
            width: AvailableSpace::Definite(edit.viewport),
            height: AvailableSpace::Definite(specs[0].size.height),
        };
        self.tree
            .compute_layout_with_measure(self.nodes[0], space, |inputs, _, context, style| {
                taffy::compute_leaf_layout(
                    inputs,
                    style,
                    |_, _| 0.0,
                    |_, _| {
                        if let Some(value) = context.as_ref() {
                            if DIAGNOSTIC {
                                *measurements += 1;
                            }
                            let mut size = **value;
                            if let Some(advance) = shape {
                                size.width = advance(size.width as i64) as f32;
                            }
                            size
                        } else {
                            Size::ZERO
                        }
                    },
                )
            })
            .unwrap();
    }

    fn apply(&mut self, attached: usize) {
        // TaffyTree exposes layout by node. Charge the full readback to
        // delivery, separately from the solver's own dirty tracking.
        for (&node, frame) in self.nodes.iter().zip(&mut self.frames[..attached]) {
            let f = self.tree.layout(node).unwrap();
            *frame = [f.location.x, f.location.y, f.size.width, f.size.height];
        }
        std::hint::black_box(&self.frames);
    }
}

fn main() {
    let args: Vec<_> = env::args().collect();
    let verify = args[3] == "verify";
    // The signatures match layout_checkpoint in AllocationProbe.c and layout_shape in shape.cpp.
    let checkpoint = (args[3] == "memory").then(|| unsafe {
        std::mem::transmute::<*mut std::ffi::c_void, Checkpoint>(symbol(c"layout_checkpoint"))
    });
    let unrounded = args.get(4).is_some_and(|arg| arg == "--unrounded");
    let input = fs::read_to_string(&args[1]).unwrap();
    let mut fields = input
        .split_whitespace()
        .map(|s| s.parse::<usize>().unwrap());
    let mut read = || fields.next().unwrap();
    let (count, wrap, steps) = (read(), read() != 0, read());
    let specs: Vec<_> = (0..count)
        .map(|_| Spec {
            parent: read(),
            size: Size {
                width: read() as f32,
                height: read() as f32,
            },
            kind: read(),
        })
        .collect();
    let shape = specs
        .iter()
        .any(|spec| spec.kind == SHAPED)
        .then(|| unsafe {
            let advance =
                std::mem::transmute::<*mut std::ffi::c_void, Shape>(symbol(c"layout_shape"));
            advance(-1);
            advance
        });
    let edits: Vec<_> = (0..steps)
        .map(|_| Edit {
            action: read(),
            viewport: read() as f32,
            changes: (0..read())
                .map(|_| {
                    (
                        read(),
                        Size {
                            width: read() as f32,
                            height: read() as f32,
                        },
                    )
                })
                .collect(),
        })
        .collect();
    let mut output = BufWriter::new(File::create(&args[2]).unwrap());
    let mut current = None;
    let mut times = Vec::with_capacity(steps);
    if let Some(report) = checkpoint {
        report(-1);
    }
    for edit in &edits {
        let mut measurements = 0;
        let attached = count - usize::from(edit.action == 4);
        let start = Instant::now();
        if edit.action == 2 {
            drop(current.take().unwrap());
            times.push((
                Duration::ZERO,
                Duration::ZERO,
                start.elapsed(),
                Duration::ZERO,
            ));
        } else {
            let mut ready = start;
            if edit.action == 1 {
                current = Some(Tree::mount(&specs, wrap, unrounded));
                ready = Instant::now();
            }
            let tree = current.as_mut().unwrap();
            tree.mutate(&specs, edit);
            let mutated = Instant::now();
            if checkpoint.is_some() {
                tree.solve::<true>(&specs, edit, &mut measurements, shape);
            } else {
                tree.solve::<false>(&specs, edit, &mut measurements, shape);
            }
            let solved = Instant::now();
            tree.apply(attached);
            times.push((
                ready - start,
                mutated - ready,
                solved - mutated,
                solved.elapsed(),
            ));
        }
        if let Some(report) = checkpoint {
            report(measurements);
        }
        if verify {
            let frames = current
                .as_ref()
                .map(|tree| &tree.frames[..attached])
                .unwrap_or_default();
            writeln!(output, "{}", frames.len()).unwrap();
            for [x, y, w, h] in frames {
                writeln!(output, "{x} {y} {w} {h}").unwrap();
            }
        }
    }
    assert!(current.is_none());
    if let Some(report) = checkpoint {
        report(-2);
    } else if !verify {
        for (build, mutation, layout, apply) in times {
            writeln!(
                output,
                "{} {} {} {}",
                build.as_nanos(),
                mutation.as_nanos(),
                layout.as_nanos(),
                apply.as_nanos()
            )
            .unwrap();
        }
    }
    output.flush().unwrap();
}
