// Use the standalone driver's style conversion, mutation and readback
// verbatim. Only this validation library calls into live Swift views.
#![allow(dead_code)]
include!("main.rs");

struct Adapter {
    tree: Tree,
    specs: Vec<Spec>,
    measured: std::collections::HashMap<NodeId, usize>,
    measure: extern "C" fn(*mut std::ffi::c_void, usize, *mut f32),
    context: *mut std::ffi::c_void,
}

// All calls are synchronous on the UI thread. The driver keeps the
// context alive and pairs each mount with exactly one destroy.
#[no_mangle]
unsafe extern "C" fn layout_mount(
    count: usize,
    data: *const i32,
    wrap: i32,
    unrounded: i32,
    measure: extern "C" fn(*mut std::ffi::c_void, usize, *mut f32),
    context: *mut std::ffi::c_void,
) -> *mut Adapter {
    // Four words per fixture node, borrowed just for this call.
    let specs: Vec<_> = unsafe { std::slice::from_raw_parts(data, count * 4) }
        .chunks_exact(4)
        .map(|s| Spec {
            parent: s[0] as usize,
            size: Size {
                width: s[1] as f32,
                height: s[2] as f32,
            },
            kind: s[3] as usize,
        })
        .collect();
    let tree = Tree::mount(&specs, wrap != 0, unrounded != 0);
    let measured = specs
        .iter()
        .enumerate()
        .filter(|(_, s)| matches!(s.kind, MEASURED | SHAPED))
        .map(|(i, _)| (tree.nodes[i], i))
        .collect();
    Box::into_raw(Box::new(Adapter {
        tree,
        specs,
        measured,
        measure,
        context,
    }))
}

#[no_mangle]
unsafe extern "C" fn layout_mutate(p: *mut Adapter, action: i32, count: usize, data: *const i32) {
    let a = unsafe { &mut *p };
    let mut edit = Edit {
        action: action as usize,
        viewport: 0.0,
        changes: Vec::new(),
    };
    if count > 0 {
        // Three words per changed node. A zero count permits a null pointer.
        edit.changes = unsafe { std::slice::from_raw_parts(data, count * 3) }
            .chunks_exact(3)
            .map(|s| {
                (
                    s[0] as usize,
                    Size {
                        width: s[1] as f32,
                        height: s[2] as f32,
                    },
                )
            })
            .collect();
    }
    a.tree.mutate(&a.specs, &edit);
}

#[no_mangle]
unsafe extern "C" fn layout_solve(p: *mut Adapter, width: f32) -> *const f32 {
    let a = unsafe { &mut *p };
    let space = Size {
        width: AvailableSpace::Definite(width),
        height: AvailableSpace::Definite(a.specs[0].size.height),
    };
    a.tree
        .tree
        .compute_layout_with_measure(a.tree.nodes[0], space, |inputs, node, context, style| {
            taffy::compute_leaf_layout(
                inputs,
                style,
                |_, _| 0.0,
                |_, _| {
                    if context.is_none() {
                        return Size::ZERO;
                    }
                    let mut size = [0.0; 2];
                    (a.measure)(a.context, a.measured[&node], size.as_mut_ptr());
                    Size {
                        width: size[0],
                        height: size[1],
                    }
                },
            )
        })
        .unwrap();
    a.tree.apply(a.specs.len());
    // The driver reads these records before the next mutation.
    a.tree.frames.as_ptr().cast()
}

#[no_mangle]
unsafe extern "C" fn layout_destroy(p: *mut Adapter) {
    drop(unsafe { Box::from_raw(p) });
}
