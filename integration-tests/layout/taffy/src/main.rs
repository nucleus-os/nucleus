use std::env;
use std::fs::{self, File};
use std::io::{BufWriter, Write};
use std::time::Instant;
use taffy::prelude::*;

fn main() {
    let args: Vec<_> = env::args().collect();
    let input = fs::read_to_string(&args[1]).unwrap();
    let mut fields = input
        .split_whitespace()
        .map(|s| s.parse::<usize>().unwrap());
    let mut read = || fields.next().unwrap();
    let (count, wrap, steps) = (read(), read() != 0, read());
    let specs: Vec<_> = (0..count).map(|_| (read(), read(), read())).collect();
    let edits: Vec<_> = (0..steps).map(|_| (read(), read(), read())).collect();
    let mut output = BufWriter::new(File::create(&args[2]).unwrap());
    let mut tree = TaffyTree::<()>::with_capacity(count);
    // The provider controls use a one-pixel-per-point grid. Also measure
    // Taffy's logical layout alone for comparison with the Swift solver.
    if args.get(4).is_some_and(|arg| arg == "--unrounded") {
        tree.disable_rounding();
    }
    let mut nodes = Vec::with_capacity(count);
    for (index, &(parent, width, height)) in specs.iter().enumerate() {
        let node = tree
            .new_leaf(Style {
                size: Size {
                    width: if index == 0 {
                        percent(1.0)
                    } else {
                        length(width as f32)
                    },
                    height: length(height as f32),
                },
                flex_shrink: 0.0,
                flex_wrap: if wrap {
                    FlexWrap::Wrap
                } else {
                    FlexWrap::NoWrap
                },
                align_content: AlignContent::FLEX_START,
                ..Default::default()
            })
            .unwrap();
        if index != 0 {
            tree.add_child(nodes[parent], node).unwrap();
        }
        nodes.push(node);
    }
    let mut times = Vec::with_capacity(steps);
    for (viewport, index, width) in edits {
        let space = Size {
            width: AvailableSpace::Definite(viewport as f32),
            height: AvailableSpace::Definite(specs[0].2 as f32),
        };
        let start = Instant::now();
        if index != 0 {
            let mut style = tree.style(nodes[index]).unwrap().clone();
            style.size.width = length(width as f32);
            tree.set_style(nodes[index], style).unwrap();
        }
        tree.compute_layout(nodes[0], space).unwrap();
        times.push(start.elapsed().as_nanos());
        if args[3] == "verify" {
            for &node in &nodes {
                let f = tree.layout(node).unwrap();
                writeln!(
                    output,
                    "{} {} {} {}",
                    f.location.x, f.location.y, f.size.width, f.size.height
                )
                .unwrap();
            }
        }
    }
    if args[3] == "measure" {
        for ns in times {
            writeln!(output, "{ns}").unwrap();
        }
    }
    output.flush().unwrap();
}
