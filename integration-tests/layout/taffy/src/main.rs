use std::env;
use std::fs::{self, File};
use std::io::{BufWriter, Write};
use std::time::{Duration, Instant};
use taffy::prelude::*;

const COLUMN: usize = 2;
const MEASURED: usize = 3;
const FLEXIBLE: usize = 4;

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
            let node = if spec.kind == MEASURED {
                tree.new_leaf_with_context(style, spec.size).unwrap()
            } else {
                style.size.height = length(spec.size.height);
                style.size.width = if index == 0 {
                    percent(1.0)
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

    fn solve(&mut self, specs: &[Spec], edit: &Edit) {
        for &(index, size) in &edit.changes {
            let node = self.nodes[index];
            if specs[index].kind == MEASURED {
                self.tree.set_node_context(node, Some(size)).unwrap();
            } else {
                let mut style = self.tree.style(node).unwrap().clone();
                style.size.width = length(size.width);
                style.size.height = length(size.height);
                self.tree.set_style(node, style).unwrap();
            }
        }
        let space = Size {
            width: AvailableSpace::Definite(edit.viewport),
            height: AvailableSpace::Definite(specs[0].size.height),
        };
        self.tree
            .compute_layout_with_measure(self.nodes[0], space, |inputs, _, context, style| {
                let intrinsic = context.copied().unwrap_or(Size::ZERO);
                taffy::compute_leaf_layout(inputs, style, |_, _| 0.0, |_, _| intrinsic)
            })
            .unwrap();
    }

    fn apply(&mut self) {
        // TaffyTree exposes layout by node. Charge the full readback to
        // delivery, separately from the solver's own dirty tracking.
        for (&node, frame) in self.nodes.iter().zip(&mut self.frames) {
            let f = self.tree.layout(node).unwrap();
            *frame = [f.location.x, f.location.y, f.size.width, f.size.height];
        }
        std::hint::black_box(&self.frames);
    }
}

fn main() {
    let args: Vec<_> = env::args().collect();
    let verify = args[3] == "verify";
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
    for edit in &edits {
        let start = Instant::now();
        if edit.action == 2 {
            drop(current.take().unwrap());
            times.push((Duration::ZERO, start.elapsed(), Duration::ZERO));
        } else {
            let mut ready = start;
            if edit.action == 1 {
                current = Some(Tree::mount(&specs, wrap, unrounded));
                ready = Instant::now();
            }
            let tree = current.as_mut().unwrap();
            tree.solve(&specs, edit);
            let solved = Instant::now();
            tree.apply();
            times.push((ready - start, solved - ready, solved.elapsed()));
        }
        if verify {
            let frames = current
                .as_ref()
                .map(|tree| tree.frames.as_slice())
                .unwrap_or_default();
            writeln!(output, "{}", frames.len()).unwrap();
            for [x, y, w, h] in frames {
                writeln!(output, "{x} {y} {w} {h}").unwrap();
            }
        }
    }
    assert!(current.is_none());
    if !verify {
        for (build, layout, apply) in times {
            writeln!(
                output,
                "{} {} {}",
                build.as_nanos(),
                layout.as_nanos(),
                apply.as_nanos()
            )
            .unwrap();
        }
    }
    output.flush().unwrap();
}
