#include <NitroLayout/Layout.h>
#include <chrono>
#include <cstdint>
#include <dlfcn.h>
#include <fstream>
#include <limits>
#include <string_view>
#include <vector>

using Clock = std::chrono::steady_clock;
using NS = std::chrono::nanoseconds;

enum Kind { Item, Row, Column, Measured, Flexible, Limits = 7, Percentage, Shaped = 10 };
struct Spec {
    size_t parent;
    NLSize size;
    int kind;
};
struct Change {
    size_t index;
    NLSize size;
};
struct Edit {
    int action;
    float viewport;
    std::vector<Change> changes;
};

struct View {
    NLNodeRef node;
    NLSize size;
    NLFrame frame{};
};

static int64_t measurements;
using Shape = int64_t (*)(int64_t);
static Shape shape;
template<bool diagnostic>
static NLSize measure(void* context, float, NLConstraintMode, float, NLConstraintMode) {
    if constexpr (diagnostic) ++measurements;
    auto size = static_cast<View*>(context)->size;
    if (shape) size.width = static_cast<float>(shape(static_cast<int64_t>(size.width)));
    return size;
}

static void deliver(void* context, float x, float y, float width, float height) {
    static_cast<View*>(context)->frame = {x, y, width, height};
}

static std::vector<View> mount(const std::vector<Spec>& specs, bool wrap, bool diagnostic) {
    // The provider borrows each View's address until node destruction.
    std::vector<View> views(specs.size());
    for (size_t i = 0; i < views.size(); ++i) {
        auto& view = views[i];
        const auto& spec = specs[i];
        auto node = view.node = NLCreate(1);
        view.size = spec.size;
        NLSetFrameCallback(node, &view, deliver);
        NLSetFlexDirection(node, spec.kind == Column ? NLColumn : NLRow);
        NLSetAlignItems(node, NLAlignStart);
        NLSetFlexWrap(node, wrap ? NLWrap : NLNoWrap);
        NLSetFlexShrink(node, 0);
        if (spec.kind == Limits) NLSetColumnGap(node, 8, NLPoint);
        if (i && specs[spec.parent].kind == Limits) {
            NLSetFlexShrink(node, 1);
            NLSetFlexGrow(node, 1);
            if (i == 1) {
                NLSetMinWidth(node, 90, NLPoint);
                NLSetMaxWidth(node, 110, NLPoint);
            }
        }
        if (spec.kind == Measured || spec.kind == Shaped) {
            NLSetMeasureCallback(node, &view, diagnostic ? measure<true> : measure<false>);
        } else {
            NLSetHeight(node, spec.size.height, NLPoint);
            if (spec.kind == Flexible) {
                NLSetWidth(node, 0, NLPoint);
                NLSetFlexGrow(node, 1);
            } else if (i) {
                NLSetWidth(node, spec.size.width, spec.kind == Percentage ? NLPercent : NLPoint);
            }
        }
        if (i) NLAppendChild(views.at(spec.parent).node, node);
    }
    return views;
}

static void removeTree(std::vector<View>& views) {
    for (auto it = views.rbegin(); it != views.rend(); ++it) {
        if (auto parent = NLParent(it->node)) NLRemoveChild(parent, it->node);
        NLDestroy(it->node);
    }
    std::vector<View>().swap(views);
}

struct Sample {
    NS construct, mutation, layout, apply;
};

int main(int argc, char** argv) {
    if (argc != 4) return 1;
    std::ifstream input(argv[1]);
    std::ofstream output(argv[2]);
    output.precision(std::numeric_limits<float>::max_digits10);
    const bool verify = std::string_view(argv[3]) == "verify";
    using Checkpoint = void (*)(int64_t);
    Checkpoint checkpoint = nullptr;
    if (std::string_view(argv[3]) == "memory") {
        // Collider loads memory.c for the lifetime of the diagnostic process.
        checkpoint = reinterpret_cast<Checkpoint>(dlsym(RTLD_DEFAULT, "layout_checkpoint"));
        if (!checkpoint) return 1;
    }
    size_t count, steps;
    bool wrap;
    if (!(input >> count >> wrap >> steps)) return 1;
    std::vector<Spec> specs(count);
    for (auto& s : specs) {
        if (!(input >> s.parent >> s.size.width >> s.size.height >> s.kind)) return 1;
        if (s.kind == Shaped && !shape) {
            // The shaped trace loads shape.cpp for this process's lifetime.
            shape = reinterpret_cast<Shape>(dlsym(RTLD_DEFAULT, "layout_shape"));
            if (!shape) return 1;
            shape(-1);
        }
    }
    std::vector<Edit> edits(steps);
    for (auto& edit : edits) {
        size_t changes;
        if (!(input >> edit.action >> edit.viewport >> changes)) return 1;
        edit.changes.resize(changes);
        for (auto& c : edit.changes) {
            if (!(input >> c.index >> c.size.width >> c.size.height)) return 1;
        }
    }
    std::vector<View> views;
    std::vector<Sample> samples;
    samples.reserve(steps);
    if (checkpoint) checkpoint(-1);
    for (const auto& edit : edits) {
        measurements = 0;
        const auto start = Clock::now();
        if (edit.action == 2) {
            removeTree(views);
            samples.push_back({{}, {}, std::chrono::duration_cast<NS>(Clock::now() - start), {}});
        } else {
            auto ready = start;
            if (edit.action == 1) {
                views = mount(specs, wrap, checkpoint != nullptr);
                ready = Clock::now();
            }
            auto root = views.front().node;
            auto last = views.back().node;
            if (edit.action == 3 || edit.action == 4 || edit.action == 6) NLRemoveChild(root, last);
            if (edit.action == 3) NLInsertBefore(root, last, NLFirstChild(root));
            if (edit.action == 5 || edit.action == 6) NLAppendChild(root, last);
            for (const auto& c : edit.changes) {
                auto& view = views.at(c.index);
                if (specs[c.index].kind == Measured || specs[c.index].kind == Shaped) {
                    view.size = c.size;
                    NLMarkDirty(view.node);
                } else {
                    if (c.size.width != view.size.width) NLSetWidth(view.node, c.size.width, NLPoint);
                    if (c.size.height != view.size.height) NLSetHeight(view.node, c.size.height, NLPoint);
                    view.size = c.size;
                }
            }
            const auto mutated = Clock::now();
            NLSolve(views[0].node, edit.viewport, specs[0].size.height);
            const auto solved = Clock::now();
            NLApplyLayout(views[0].node);
            const auto done = Clock::now();
            samples.push_back({std::chrono::duration_cast<NS>(ready - start),
                               std::chrono::duration_cast<NS>(mutated - ready),
                               std::chrono::duration_cast<NS>(solved - mutated),
                               std::chrono::duration_cast<NS>(done - solved)});
        }
        if (checkpoint) checkpoint(measurements);
        if (verify) {
            const auto attached = views.size() - (edit.action == 4);
            if (edit.action >= 3 && NLChildCount(views.front().node) != attached - 1) return 1;
            output << attached << '\n';
            // Reading the provider directly would hide missed callbacks.
            for (size_t i = 0; i < attached; ++i) {
                const auto& f = views[i].frame;
                output << f.x << ' ' << f.y << ' ' << f.width << ' ' << f.height << '\n';
            }
        }
    }
    if (checkpoint) {
        checkpoint(-2);
    } else if (!verify) {
        for (const auto& s : samples) {
            output << s.construct.count() << ' ' << s.mutation.count() << ' '
                   << s.layout.count() << ' ' << s.apply.count() << '\n';
        }
    }
    return output.flush() && views.empty() ? 0 : 1;
}
